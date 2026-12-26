#!/usr/bin/env python3
import gc
import json
import os
import re
import select
import signal
import subprocess
import sys
import tempfile
import traceback

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
os.environ["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
os.environ["TOKENIZERS_PARALLELISM"] = "true"

PARAKEET_MODEL_ID = "mlx-community/parakeet-tdt-0.6b-v3"
IDLE_TIMEOUT_SECONDS = 180.0  # Keep worker warm for 3 min; MemoryPressure evicts early on low RAM
MLX_CACHE_LIMIT_BYTES = 256 * 1024 * 1024  # 256 MB cap for 8GB Unified Memory Macs
SAMPLE_RATE = 16000
CHUNK_DURATION_SECONDS = 60.0
OVERLAP_DURATION_SECONDS = 5.0

_CYR_RE = re.compile(r"[А-Яа-яЁё]")
_LAT_RE = re.compile(r"[A-Za-zÀ-ÖØ-öø-ÿĀ-ž]")
_WS_RE = re.compile(r"\s{2,}")
_SENT_SPLIT_RE = re.compile(
    r"(?<!\bг)(?<!\bруб)(?<!\bмлн)(?<!\bтыс)(?<!\bт\.д)(?<!\bт\.п)(?<!\bт\.е)(?<!\bMr)(?<!\bMrs)(?<!\bDr)(?<!\be\.g)(?<!\bi\.e)(?<=[.!?…])\s+"
)
_DRIFT_SPLIT_RE = re.compile(r"(?<=[.!?…])\s+")

_active_tmp_files = set()
_active_child = None


def _cleanup_tmp_files():
    global _active_child
    if _active_child is not None:
        try:
            _active_child.terminate()
            _active_child.wait(timeout=2)
        except Exception:
            try:
                _active_child.kill()
            except Exception:
                pass
        finally:
            _active_child = None
    for path in list(_active_tmp_files):
        try:
            if os.path.exists(path):
                os.remove(path)
        except OSError:
            pass
        finally:
            _active_tmp_files.discard(path)


def _handle_terminate(signum, frame):
    _cleanup_tmp_files()
    sys.exit(0)


def log_stderr(msg: str):
    sys.stderr.write(f"[stt_worker] {msg}\n")
    sys.stderr.flush()


def compute_ffmpeg_timeout(audio_path: str) -> int:
    """Scale preprocessing timeout with file size (180s min, 1800s max)."""
    try:
        size_mb = os.path.getsize(audio_path) / (1024 * 1024)
        return int(min(1800, max(180, 120 + size_mb * 1.5)))
    except OSError:
        return 300


def preprocess_audio_to_wav(audio_path, remove_silence=True):
    """Gentle speech-focused cleanup: removes rumble/hiss, reduces background noise
    without over-amplifying distant speech (max gain 5x). Returns (path, should_delete, warning)."""
    global _active_child
    fd, tmp_wav = tempfile.mkstemp(prefix="transcribe_prep_", suffix=".wav")
    os.close(fd)
    _active_tmp_files.add(tmp_wav)

    af_chain = "highpass=f=80,lowpass=f=7600,dynaudnorm=f=200:g=15:p=0.85:m=5"
    if remove_silence:
        af_chain += ",silenceremove=stop_periods=-1:stop_duration=1.2:stop_threshold=-50dB"
    timeout_s = compute_ffmpeg_timeout(audio_path)
    warning = None

    try:
        proc = subprocess.Popen(
            [
                "ffmpeg",
                "-y",
                "-v",
                "error",
                "-i",
                audio_path,
                "-af",
                af_chain,
                "-ar",
                str(SAMPLE_RATE),
                "-ac",
                "1",
                "-c:a",
                "pcm_s16le",
                tmp_wav,
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
        _active_child = proc
        try:
            _, stderr_bytes = proc.communicate(timeout=timeout_s)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.communicate()
            raise
        finally:
            if _active_child is proc:
                _active_child = None

        if proc.returncode == 0 and os.path.exists(tmp_wav) and os.path.getsize(tmp_wav) > 44:
            return tmp_wav, True, None
        stderr_text = (stderr_bytes or b"").decode("utf-8", errors="replace").strip()
        if stderr_text:
            log_stderr(f"ffmpeg failed (rc={proc.returncode}): {stderr_text[:500]}")
            warning = f"ffmpeg preprocessing skipped (rc={proc.returncode})"
        else:
            log_stderr(f"ffmpeg produced empty output (rc={proc.returncode})")
            warning = "ffmpeg produced empty output; using original audio"
    except FileNotFoundError:
        log_stderr("ffmpeg not found in PATH; skipping preprocessing")
        warning = "ffmpeg_missing"
    except subprocess.TimeoutExpired:
        log_stderr(f"ffmpeg timed out after {timeout_s}s; using original audio")
        warning = f"ffmpeg timed out after {timeout_s}s"
    except Exception as exc:
        log_stderr(f"ffmpeg error: {exc}")
        warning = f"ffmpeg error: {exc}"

    try:
        if os.path.exists(tmp_wav):
            os.remove(tmp_wav)
    except OSError:
        pass
    _active_tmp_files.discard(tmp_wav)
    return audio_path, False, warning


def filter_language_drift(text: str, language: str) -> str:
    """When RU is selected (or Auto detects predominantly Cyrillic speech), drops hallucinated
    multi-word non-Cyrillic sentences while keeping short quotes, names, and terms."""
    if not text or language == "en":
        return text

    total_cyr = len(_CYR_RE.findall(text))
    total_lat = len(_LAT_RE.findall(text))
    if language == "auto" and total_cyr / max(1, total_cyr + total_lat) < 0.75:
        return text

    sentences = _DRIFT_SPLIT_RE.split(text.strip())
    kept = []
    for sent in sentences:
        cyr = len(_CYR_RE.findall(sent))
        lat = len(_LAT_RE.findall(sent))
        words = sent.split()
        # Conservative filter: only drop long sentences drifting almost entirely to Latin
        if len(words) >= 5 and lat > 0 and cyr / max(1, cyr + lat) < 0.25:
            continue
        kept.append(sent)
    return " ".join(kept).strip()


def format_paragraphs(text: str, sentences_per_para: int = 5) -> str:
    text = _WS_RE.sub(" ", text).strip()
    if not text:
        return text
    sentences = _SENT_SPLIT_RE.split(text)
    if len(sentences) <= sentences_per_para + 1:
        return text
    paragraphs = []
    for i in range(0, len(sentences), sentences_per_para):
        paragraphs.append(" ".join(sentences[i : i + sentences_per_para]))
    return "\n\n".join(paragraphs)


def emit(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def main():
    signal.signal(signal.SIGTERM, _handle_terminate)
    signal.signal(signal.SIGINT, _handle_terminate)

    try:
        import mlx.core as mx
        from mlx_audio.stt import load as stt_load
        from mlx_audio.stt.generate import generate_transcription

        mx.set_cache_limit(MLX_CACHE_LIMIT_BYTES)
        emit({"event": "loading"})
        model = stt_load(PARAKEET_MODEL_ID)
        try:
            model.set_dtype(mx.bfloat16)
        except Exception as exc:
            log_stderr(f"Failed to set bfloat16 dtype: {exc}")
        mx.clear_cache()
        gc.collect()
        emit({"event": "ready"})
    except Exception as exc:
        msg = str(exc)
        log_stderr(f"Model load failed: {traceback.format_exc()}")
        emit({"event": "error", "error": f"model_load_failed: {msg}"})
        sys.exit(1)

    # Use unbuffered fd reads with manual line buffering so select() never stalls
    # on a second line already buffered inside TextIOWrapper.
    stdin_fd = sys.stdin.fileno()
    in_buffer = b""
    eof = False

    while True:
        if b"\n" not in in_buffer:
            if eof:
                break
            ready, _, _ = select.select([stdin_fd], [], [], IDLE_TIMEOUT_SECONDS)
            if not ready:
                emit({"event": "bye"})
                break
            chunk = os.read(stdin_fd, 65536)
            if not chunk:
                eof = True
                if not in_buffer.strip():
                    break
            else:
                in_buffer += chunk
                continue

        if b"\n" in in_buffer:
            raw_line, in_buffer = in_buffer.split(b"\n", 1)
        else:
            raw_line, in_buffer = in_buffer, b""

        line = raw_line.decode("utf-8", errors="replace").strip()
        if not line:
            continue

        tmp_wav = None
        should_delete = False
        req_id = None
        try:
            req = json.loads(line)
            if not isinstance(req, dict):
                raise ValueError("Request must be a JSON object")
            req_id = req.get("id")
            audio_path = req["audio"]
            output_path = req["output_path"]
            fmt = req.get("format", "txt")
            language = req.get("language", "auto")

            if not os.path.exists(audio_path):
                raise FileNotFoundError(f"Audio file not found: {audio_path}")
            if os.path.getsize(audio_path) == 0:
                raise ValueError("empty_media_file")

            tmp_wav, should_delete, warning = preprocess_audio_to_wav(
                audio_path, remove_silence=(fmt == "txt")
            )
            if warning:
                emit({"event": "warning", "id": req_id, "warning": warning})

            gc.disable()
            try:
                if fmt == "txt":
                    # Avoid extra disk write/read for TXT output
                    result = model.generate(
                        tmp_wav,
                        verbose=False,
                        chunk_duration=CHUNK_DURATION_SECONDS,
                        overlap_duration=OVERLAP_DURATION_SECONDS,
                    )
                    full_text = (result.text if hasattr(result, "text") else str(result)).strip()
                else:
                    generate_transcription(
                        model=model,
                        audio=tmp_wav,
                        output_path=output_path,
                        format=fmt,
                        verbose=False,
                        chunk_duration=CHUNK_DURATION_SECONDS,
                        overlap_duration=OVERLAP_DURATION_SECONDS,
                    )
                    expected_file = f"{output_path}.{fmt}"
                    if not os.path.exists(expected_file):
                        raise FileNotFoundError(f"Output file not found: {expected_file}")
                    with open(expected_file, "r", encoding="utf-8") as f:
                        full_text = f.read().strip()

                if fmt == "txt" and full_text:
                    full_text = filter_language_drift(full_text, language)
                    full_text = format_paragraphs(full_text)
            finally:
                gc.enable()
                mx.clear_cache()
                gc.collect()
                if should_delete and tmp_wav:
                    try:
                        if os.path.exists(tmp_wav):
                            os.remove(tmp_wav)
                    except OSError:
                        pass
                    _active_tmp_files.discard(tmp_wav)

            emit({"event": "done", "id": req_id, "text": full_text})
        except Exception as exc:
            log_stderr(f"Request error (id={req_id}): {traceback.format_exc()}")
            emit({"event": "error", "id": req_id, "error": str(exc)})


if __name__ == "__main__":
    main()
