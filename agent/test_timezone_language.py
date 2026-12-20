"""Tests for owner timezone, midnight crossover, language settings, and strict Agent boundaries."""

from datetime import date
import os
import unittest
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

os.environ["AGENT_API_KEY"] = "test-key"

from fastapi.testclient import TestClient  # noqa: E402

import graph  # noqa: E402
import meeting  # noqa: E402
import server  # noqa: E402


class TestTimezoneAndLanguage(unittest.TestCase):
    def test_midnight_crossover_between_owner_timezones(self):
        # 2026-12-20 22:30 UTC is:
        #   - 2026-12-20 17:30-05:00 in America/New_York
        #   - 2026-12-21 07:30+09:00 in Asia/Tokyo
        ny_today = meeting.resolve_today("America/New_York", "2026-12-20T17:30:00-05:00")
        tokyo_today = meeting.resolve_today("Asia/Tokyo", "2026-12-21T07:30:00+09:00")
        self.assertEqual(ny_today, date(2026, 12, 20))
        self.assertEqual(tokyo_today, date(2026, 12, 21))

        # Relative "tomorrow" / "завтра" resolves to different calendar dates per owner timezone!
        self.assertEqual(meeting.date_from_words("Let's meet tomorrow at 15:00", ny_today), date(2026, 12, 21))
        self.assertEqual(meeting.date_from_words("Созвонимся завтра в 15:00", tokyo_today), date(2026, 12, 22))

    def test_rejects_local_and_invalid_timezone(self):
        with self.assertRaises(ValueError):
            meeting.validate_timezone_name("Local")
        with self.assertRaises(ValueError):
            meeting.validate_timezone_name("../etc/passwd")
        with self.assertRaises(ValueError):
            meeting.resolve_today("UTC", "2026-12-20T12:00:00")  # missing offset

    def test_check_draft_respects_english_and_russian_language(self):
        en_ok = graph.check_draft({
            "draft": "Hi! Tomorrow at 15:00 works for me.",
            "body": "Can we meet tomorrow at 15:00?",
            "calendar_note": "",
            "language": "en",
        })
        self.assertEqual(en_ok["problems"], "")

        en_wrong_lang = graph.check_draft({
            "draft": "Привет! Давай завтра в 15:00.",
            "body": "Can we meet tomorrow at 15:00?",
            "calendar_note": "",
            "language": "en",
        })
        self.assertIn("English", en_wrong_lang["problems"])

    def test_scoped_endpoint_forwards_timezone_language_and_blocks_extra_fields(self):
        captured = {}

        def spy_make_draft(sender, subject, body, today=None, *, use_calendar=True, extract_meetings=True, timezone_name="Europe/Moscow", language="ru"):
            captured.update({
                "use_calendar": use_calendar,
                "extract_meetings": extract_meetings,
                "today": today,
                "timezone_name": timezone_name,
                "language": language,
            })
            return {
                "draft": "Sure, tomorrow at 15:00 works!",
                "attempts": 1,
                "problems": "",
                "meeting": {"title": "Call", "start": "2026-12-22 15:00", "end": "2026-12-22 16:00"},
                "calendar_note": "",
            }

        orig = server.make_draft
        server.make_draft = spy_make_draft
        try:
            client = TestClient(server.app)
            # Valid timezone + language + reference_time
            r = client.post(
                "/draft/scoped",
                json={
                    "uid": 99,
                    "sender": "alice@example.invalid",
                    "subject": "Call",
                    "body": "Let's talk tomorrow at 15:00",
                    "timezone": "Asia/Tokyo",
                    "language": "en",
                    "reference_time": "2026-12-21T07:30:00+09:00",
                },
                headers={"Authorization": "Bearer test-key"},
            )
            self.assertEqual(r.status_code, 200)
            self.assertFalse(captured["use_calendar"])
            self.assertEqual(captured["today"], date(2026, 12, 21))
            self.assertEqual(captured["timezone_name"], "Asia/Tokyo")
            self.assertEqual(captured["language"], "en")
            self.assertEqual(r.json()["meeting"]["start"], "2026-12-22 15:00")

            # Reject Local timezone -> 422
            bad_tz = client.post(
                "/draft/scoped",
                json={"uid": 99, "sender": "a@b.c", "subject": "s", "body": "b", "timezone": "Local"},
                headers={"Authorization": "Bearer test-key"},
            )
            self.assertEqual(bad_tz.status_code, 422)

            # Reject injected owner_id or extra fields -> 422
            spoof = client.post(
                "/draft/scoped",
                json={"uid": 99, "sender": "a@b.c", "subject": "s", "body": "b", "owner_id": 2},
                headers={"Authorization": "Bearer test-key"},
            )
            self.assertEqual(spoof.status_code, 422)
        finally:
            server.make_draft = orig

    def test_dst_detection_when_tzdata_available(self):
        try:
            ZoneInfo("America/New_York")
        except ZoneInfoNotFoundError:
            # Windows host without optional tzdata package; Go Core & Calendar MCP enforce full DST validation via embedded tzdata.
            return
        self.assertEqual(meeting.check_local_datetime_in_tz("2026-03-08", "02:30", "America/New_York"), "nonexistent_local_time")
        self.assertEqual(meeting.check_local_datetime_in_tz("2026-11-01", "01:30", "America/New_York"), "ambiguous_local_time")
        self.assertIsNone(meeting.check_local_datetime_in_tz("2026-10-28", "15:00", "America/New_York"))


if __name__ == "__main__":
    unittest.main()
