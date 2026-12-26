import os
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "Resources"))

import stt_worker  # noqa: E402


class SttWorkerTests(unittest.TestCase):
    def test_compute_ffmpeg_timeout_bounds(self):
        self.assertEqual(stt_worker.compute_ffmpeg_timeout("/nonexistent/file.wav"), 300)
        with tempfile.NamedTemporaryFile(delete=False) as tf:
            tf.write(b"0" * 1024)
            small_path = tf.name
        try:
            self.assertGreaterEqual(stt_worker.compute_ffmpeg_timeout(small_path), 180)
            self.assertLessEqual(stt_worker.compute_ffmpeg_timeout(small_path), 1800)
        finally:
            os.remove(small_path)

    def test_language_drift_keeps_short_english_quotes(self):
        text = "Мы обсуждали систему Apple Pay. Затем перешли к тестам. Это было важно."
        result = stt_worker.filter_language_drift(text, "ru")
        self.assertIn("Apple Pay", result)
        self.assertIn("тестам", result)

    def test_language_drift_drops_long_hallucinated_latin_in_ru(self):
        text = (
            "Сегодня была лекция по физике. "
            "Completely hallucinated unrelated English sentence without any Cyrillic words. "
            "Перейдём к следующей теме."
        )
        result = stt_worker.filter_language_drift(text, "ru")
        self.assertNotIn("hallucinated", result)
        self.assertIn("лекция", result)
        self.assertIn("теме", result)

    def test_language_drift_noop_in_english_mode(self):
        text = "Hello world. This is an English sentence."
        self.assertEqual(stt_worker.filter_language_drift(text, "en"), text)

    def test_language_drift_auto_keeps_predominantly_english(self):
        text = "Today we discussed machine learning models and latency targets. Привет."
        self.assertEqual(stt_worker.filter_language_drift(text, "auto"), text)

    def test_format_paragraphs_respects_abbreviations(self):
        text = (
            "В г. Москва прошли переговоры. Сумма составила 5 млн. руб. "
            "Мы подписали договор. Все детали согласованы. Начинаем работу."
        )
        result = stt_worker.format_paragraphs(text, sentences_per_para=5)
        self.assertNotIn("г.\n\nМосква", result)
        self.assertNotIn("млн.\n\nруб.", result)

    def test_format_paragraphs_groups_long_text(self):
        sentences = [f"Предложение номер {i}." for i in range(1, 13)]
        result = stt_worker.format_paragraphs(" ".join(sentences), sentences_per_para=5)
        self.assertIn("\n\n", result)

    def test_format_paragraphs_empty(self):
        self.assertEqual(stt_worker.format_paragraphs("   "), "")

    def test_preprocess_missing_file_returns_warning(self):
        path, should_delete, warning = stt_worker.preprocess_audio_to_wav("/nonexistent/audio.m4a")
        self.assertEqual(path, "/nonexistent/audio.m4a")
        self.assertFalse(should_delete)
        self.assertIsNotNone(warning)


if __name__ == "__main__":
    unittest.main()
