import os
import unittest
from types import SimpleNamespace
from unittest.mock import patch

os.environ.setdefault("AGENT_API_KEY", "test-key")

from fastapi.testclient import TestClient

import graph
import server


class V050AgentPreferencesTests(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(server.app)
        self.headers = {"Authorization": f"Bearer {server.AGENT_API_KEY}"}

    def test_scoped_endpoint_honors_extract_meetings_false_and_reply_tone(self):
        captured = {}

        def fake_invoke(messages):
            captured["prompt"] = messages[-1].content
            return SimpleNamespace(content="Здравствуйте! Уточню и вернусь с ответом.")

        with (
            patch.object(graph, "extract_meeting") as mock_extract,
            patch.object(graph.llm, "invoke", side_effect=fake_invoke),
        ):
            resp = self.client.post(
                "/draft/scoped",
                headers=self.headers,
                json={
                    "uid": 501,
                    "sender": "client@example.invalid",
                    "subject": "Встреча завтра",
                    "body": "Давайте созвонимся завтра в 14:00",
                    "timezone": "Europe/Moscow",
                    "language": "ru",
                    "reply_tone": "formal",
                    "extract_meetings": False,
                },
            )
        self.assertEqual(resp.status_code, 200, resp.text)
        mock_extract.assert_not_called()
        self.assertIn("официальный", captured["prompt"])
        self.assertIsNone(resp.json()["meeting"])

    def test_scoped_endpoint_still_rejects_extra_fields(self):
        resp = self.client.post(
            "/draft/scoped",
            headers=self.headers,
            json={
                "uid": 502,
                "sender": "a@example.invalid",
                "subject": "Hi",
                "body": "Test",
                "owner_id": 999,
            },
        )
        self.assertEqual(resp.status_code, 422)


if __name__ == "__main__":
    unittest.main()
