"""v0.3.5 adversarial & concurrent 3-user isolation tests for Agent."""
import concurrent.futures
import os
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
os.environ.setdefault("AGENT_API_KEY", "test-key")

from fastapi.testclient import TestClient  # noqa: E402
import graph  # noqa: E402
import meeting  # noqa: E402
import server  # noqa: E402


class _FakeResp:
    def __init__(self, content: str):
        self.content = content


class _ScopedFakeLLM:
    def invoke(self, msgs):
        text = "\n".join(getattr(m, "content", "") for m in msgs)
        if "ALICE_TOKEN" in text:
            return _FakeResp("Hello! I can join the Alice sync tomorrow at 10:00.")
        if "BOB_TOKEN" in text:
            return _FakeResp("Здравствуйте! По встрече Боба смогу завтра в 11:00.")
        if "CHARLIE_TOKEN" in text:
            return _FakeResp("Hi! Charlie meeting tomorrow at 12:00 works for me.")
        return _FakeResp("Hello! I will review and reply shortly.")


class _NoMeetingExtractor:
    def invoke(self, msgs):
        return _FakeResp('{"есть_встреча": false, "дата": "", "время": "", "длительность_минут": 60, "название": ""}')


class IsolationV035AgentTest(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(server.app)
        self.headers = {"Authorization": f"Bearer {server.AGENT_API_KEY}"}

    def test_rejects_injected_owner_and_secret_fields(self):
        base = {
            "uid": 1,
            "sender": "peer@example.invalid",
            "subject": "Hello",
            "body": "Checking in",
            "timezone": "UTC",
            "language": "en",
        }
        for field, val in [
            ("owner_id", 2),
            ("account_id", 99),
            ("imap_password", "leaked"),
            ("calendar_api_key", "leaked"),
            ("use_calendar", True),
        ]:
            payload = dict(base)
            payload[field] = val
            resp = self.client.post("/draft/scoped", headers=self.headers, json=payload)
            self.assertEqual(resp.status_code, 422, f"extra field {field} must be rejected")

    def test_three_users_concurrent_scoped_drafts_no_cross_bleed_and_no_calendar_call(self):
        users = [
            (101, "ALICE_TOKEN", "Asia/Tokyo", "en", "2026-11-10T23:30:00+09:00", "Alice"),
            (202, "BOB_TOKEN", "America/New_York", "ru", "2026-11-10T09:30:00-05:00", "Боба"),
            (303, "CHARLIE_TOKEN", "Europe/Moscow", "en", "2026-11-10T17:30:00+03:00", "Charlie"),
        ]

        def call_one(spec):
            uid, marker, tz, lang, ref, expected = spec
            resp = self.client.post(
                "/draft/scoped",
                headers=self.headers,
                json={
                    "uid": uid,
                    "sender": f"sender-{uid}@example.invalid",
                    "subject": f"Subject {marker}",
                    "body": f"Body containing {marker}",
                    "timezone": tz,
                    "language": lang,
                    "reference_time": ref,
                },
            )
            return uid, expected, resp.status_code, resp.json()

        # Even if CALENDAR_API_KEY were accidentally present in process env, /draft/scoped MUST NEVER call Calendar MCP.
        with patch.dict(os.environ, {"CALENDAR_API_KEY": "should-never-be-used"}):
            with patch.object(meeting, "call_calendar", side_effect=AssertionError("Agent must never access Calendar MCP")):
                with patch.object(meeting, "extractor", _NoMeetingExtractor()):
                    with patch.object(graph, "llm", _ScopedFakeLLM()):
                        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
                            results = list(pool.map(call_one, users))

        for uid, expected, code, body in results:
            self.assertEqual(code, 200, body)
            self.assertEqual(body["uid"], uid)
            self.assertEqual(body["problems"], "")
            self.assertIn(expected, body["draft"])
            self.assertEqual(body["calendar_note"], "")


if __name__ == "__main__":
    unittest.main()
