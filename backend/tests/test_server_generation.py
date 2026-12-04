import io
import json
import sys
import unittest
from pathlib import Path
from urllib.error import HTTPError
from unittest.mock import patch

BACKEND_DIR = Path(__file__).resolve().parents[1]
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

import server  # noqa: E402


class FakeResponse:
    def __init__(self, body):
        self.body = json.dumps(body).encode()

    def read(self):
        return self.body

    def __enter__(self):
        return self

    def __exit__(self, *args):
        pass


def make_gemini_reply(pack_body):
    return FakeResponse(
        {
            "candidates": [
                {
                    "finishReason": "STOP",
                    "content": {"parts": [{"text": json.dumps(pack_body)}]},
                }
            ]
        }
    )


def sample_output(source=1, summary_source=1):
    return {
        "summaries": [
            {"text": {"en": "Simple", "tl": "Simple"}, "sources": [1]},
            {"text": {"en": "Academic", "tl": "Academic"}, "sources": [summary_source]},
        ],
        "questions": [
            {
                "level": 1,
                "skill": "main",
                "prompt": {"en": "Q", "tl": "Q"},
                "options": [
                    {"en": "A", "tl": "A"},
                    {"en": "B", "tl": "B"},
                    {"en": "C", "tl": "C"},
                ],
                "key": 0,
                "hints": [{"en": "H1", "tl": "H1"}, {"en": "H2", "tl": "H2"}],
                "explanation": {"en": "E", "tl": "E"},
                "source": source,
            }
        ]
        * 4,
        "cards": [
            {
                "en": "Term",
                "tl": "Salita",
                "definition": {"en": "Def", "tl": "Kahulugan"},
            }
        ],
    }


class ServerGenerationTests(unittest.TestCase):
    def test_rejects_out_of_range_question_citation(self):
        with patch("server.urlopen", return_value=make_gemini_reply(sample_output(source=99))):
            with self.assertRaises(ValueError):
                server.generate_pack(
                    "Lesson", ["Paragraph one."], "fake-key", "gemini-3.5-flash-lite"
                )

    def test_rejects_out_of_range_summary_citation(self):
        with patch(
            "server.urlopen",
            return_value=make_gemini_reply(sample_output(source=1, summary_source=99)),
        ):
            with self.assertRaises(ValueError):
                server.generate_pack(
                    "Lesson", ["Paragraph one."], "fake-key", "gemini-3.5-flash-lite"
                )

    def test_accepts_valid_output_and_falls_back_on_503(self):
        busy = HTTPError("https://example.com", 503, "Busy", {}, io.BytesIO(b""))
        self.addCleanup(busy.close)
        with patch("server.time.sleep"):
            with patch(
                "server.urlopen",
                side_effect=[busy, busy, make_gemini_reply(sample_output(source=2, summary_source=2))],
            ):
                pack = server.generate_pack(
                    "Lesson",
                    ["P1", "P2"],
                    "fake-key",
                    "gemini-3-flash-preview,gemini-3.5-flash-lite",
                )
        self.assertEqual(pack["version"], 1)
        self.assertEqual(pack["paragraphs"], ["P1", "P2"])
        self.assertEqual(len(pack["summaries"]), 2)


if __name__ == "__main__":
    unittest.main()
