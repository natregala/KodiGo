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


def make_openrouter_reply(pack_body, *, reason="tool_calls", tool_name="submit_study_pack"):
    return FakeResponse(
        {
            "choices": [
                {
                    "finish_reason": reason,
                    "message": {
                        "tool_calls": [
                            {
                                "type": "function",
                                "function": {
                                    "name": tool_name,
                                    "arguments": json.dumps(pack_body),
                                },
                            }
                        ]
                    },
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
        with patch("server.urlopen", return_value=make_openrouter_reply(sample_output(source=99))):
            with self.assertRaisesRegex(ValueError, "Question citation out of range"):
                server.generate_pack("Lesson", ["Paragraph one."], "fake-key")

    def test_rejects_out_of_range_summary_citation(self):
        with patch(
            "server.urlopen",
            return_value=make_openrouter_reply(sample_output(summary_source=99)),
        ):
            with self.assertRaisesRegex(ValueError, "Summary citation out of range"):
                server.generate_pack("Lesson", ["Paragraph one."], "fake-key")

    def test_retries_a_busy_provider_and_sends_the_free_model_request(self):
        busy = HTTPError("https://example.com", 503, "Busy", {}, io.BytesIO(b""))
        self.addCleanup(busy.close)
        paragraphs = ["P1", "Ang pangalawang bahagi."]
        with patch("server.time.sleep"):
            with patch(
                "server.urlopen",
                side_effect=[
                    busy,
                    make_openrouter_reply(sample_output(source=2, summary_source=2)),
                ],
            ) as open_url:
                pack = server.generate_pack("Lesson", paragraphs, "fake-key")

        self.assertEqual(open_url.call_count, 2)
        request = open_url.call_args.args[0]
        payload = json.loads(request.data)
        self.assertEqual(request.full_url, "https://openrouter.ai/api/v1/chat/completions")
        self.assertEqual(request.get_header("Authorization"), "Bearer fake-key")
        self.assertEqual(payload["model"], "nvidia/nemotron-3-ultra-550b-a55b:free")
        self.assertEqual(
            payload["tool_choice"], {"type": "function", "function": {"name": "submit_study_pack"}}
        )
        self.assertTrue(payload["provider"]["require_parameters"])
        self.assertEqual(json.loads(payload["messages"][1]["content"]), [[1, paragraphs[0]], [2, paragraphs[1]]])
        self.assertEqual(pack["version"], 1)
        self.assertEqual(pack["paragraphs"], paragraphs)
        self.assertEqual(len(pack["summaries"]), 2)

    def test_rejects_incomplete_and_malformed_tool_output(self):
        malformed = sample_output(source=1.0)
        for reply in (
            make_openrouter_reply(sample_output(), reason="length"),
            make_openrouter_reply(sample_output(), tool_name="unknown"),
            make_openrouter_reply(malformed),
            make_openrouter_reply({"summaries": [], "questions": [], "cards": []}),
        ):
            with self.subTest(response=reply.body), patch("server.urlopen", return_value=reply):
                with self.assertRaises(ValueError):
                    server.generate_pack("Lesson", ["Paragraph one."], "fake-key")

    def test_does_not_retry_a_quota_error(self):
        rate_limited = HTTPError("https://example.com", 429, "Rate limited", {}, io.BytesIO(b""))
        self.addCleanup(rate_limited.close)
        with patch("server.urlopen", side_effect=rate_limited) as open_url:
            with self.assertRaises(HTTPError):
                server.generate_pack("Lesson", ["Paragraph one."], "fake-key")
        open_url.assert_called_once()


if __name__ == "__main__":
    unittest.main()
