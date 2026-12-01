#!/usr/bin/env python3
import gc
import json
import os
import re
import select
import subprocess
import sys
import tempfile
import traceback

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
os.environ["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
os.environ["TOKENIZERS_PARALLELISM"] = "true"

PARAKEET_MODEL_ID = "mlx-community/parakeet-tdt-0.6b-v3"
IDLE_TIMEOUT_SECONDS = 60.0
MLX_CACHE_LIMIT_BYTES = 256 * 1024 * 1024  # 256 MB cap for 8GB Unified Memory Macs
SAMPLE_RATE = 16000


def preprocess_audio_to_wav(audio_path, remove_silence=True):
    """Gentle speech-focused cleanup: removes rumble/hiss, reduces background noise
    without over-amplifying distant student whispers (max gain 4x instead of 10x)."""
    fd, tmp_wav = tempfile.mkstemp(prefix="transcribe_prep_", suffix=".wav")
    os.close(fd)
    af_chain = "highpass=f=80,lowpass=f=7600,dynaudnorm=f=200:g=15:p=0.85:m=5"
    if remove_silence:
        af_chain += ",silenceremove=stop_periods=-1:stop_duration=0.8:stop_threshold=-40dB"
    try:
        res = subprocess.run(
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
            stderr=subprocess.DEVNULL,
            timeout=120,
        )
        if res.returncode == 0 and os.path.exists(tmp_wav) and os.path.getsize(tmp_wav) > 4096:
            return tmp_wav, True
    except Exception:
        pass

    try:
        os.remove(tmp_wav)
    except OSError:
        pass
    return audio_path, False


def filter_language_drift(text: str, language: str) -> str:
    """When RU is selected (or Auto detects predominantly Cyrillic speech), drops hallucinated
    non-Cyrillic sentences (e.g. Polish/English drift on unintelligible background chatter)."""
    if not text or language == "en":
        return text

    total_cyr = len(re.findall(r"[А-Яа-яЁё]", text))
    total_lat = len(re.findall(r"[A-Za-zÀ-ÖØ-öø-ÿĀ-ž]", text))
    if language == "auto" and total_cyr / max(1, total_cyr + total_lat) < 0.70:
        return text

    sentences = re.split(r"(?<=[.!?…])\s+", text.strip())
    kept = []
    for sent in sentences:
        cyr = len(re.findall(r"[А-Яа-яЁё]", sent))
        lat = len(re.findall(r"[A-Za-zÀ-ÖØ-öø-ÿĀ-ž]", sent))
        words = sent.split()
        # Drop multi-word sentences that drifted almost entirely into Latin/Polish
        if len(words) >= 3 and lat > 0 and cyr / max(1, cyr + lat) < 0.35:
            continue
        kept.append(sent)
    return " ".join(kept).strip()


def format_paragraphs(text: str, sentences_per_para: int = 5) -> str:
    text = re.sub(r"\s{2,}", " ", text).strip()
    if not text:
        return text
    sentences = re.split(r"(?<=[.!?…])\s+", text)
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
    try:
        import mlx.core as mx
        from mlx_audio.stt import load as stt_load
        from mlx_audio.stt.generate import generate_transcription

        mx.set_cache_limit(MLX_CACHE_LIMIT_BYTES)
        emit({"event": "loading"})
        model = stt_load(PARAKEET_MODEL_ID)
        try:
            model.set_dtype(mx.bfloat16)
        except Exception:
            pass
        mx.clear_cache()
        gc.collect()
        emit({"event": "ready"})
    except Exception as exc:
        emit({"event": "error", "error": f"Model load failed: {exc}"})
        sys.exit(1)

    while True:
        ready, _, _ = select.select([sys.stdin], [], [], IDLE_TIMEOUT_SECONDS)
        if not ready:
            break
        raw_line = sys.stdin.readline()
        if not raw_line:
            break
        line = raw_line.strip()
        if not line:
            continue

        tmp_wav = None
        should_delete = False
        try:
            req = json.loads(line)
            audio_path = req["audio"]
            output_path = req["output_path"]
            fmt = req.get("format", "txt")
            language = req.get("language", "auto")

            tmp_wav, should_delete = preprocess_audio_to_wav(
                audio_path, remove_silence=(fmt == "txt")
            )

            gc.disable()
            try:
                generate_transcription(
                    model=model,
                    audio=tmp_wav,
                    output_path=output_path,
                    format=fmt,
                    verbose=False,
                    chunk_duration=30.0,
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
                if should_delete and tmp_wav and os.path.exists(tmp_wav):
                    try:
                        os.remove(tmp_wav)
                    except OSError:
                        pass

            emit({"event": "done", "text": full_text})
        except Exception as exc:
            emit({"event": "error", "error": str(exc), "trace": traceback.format_exc()})


if __name__ == "__main__":
    main()
