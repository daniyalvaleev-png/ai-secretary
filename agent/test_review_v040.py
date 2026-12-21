import os
import unittest
from types import SimpleNamespace
from unittest.mock import patch

os.environ.setdefault("AGENT_API_KEY", "test-key")

import graph
import meeting
from local_chat import LocalChat, HumanMessage, SystemMessage


class ReviewV040AgentTests(unittest.TestCase):
    def test_local_chat_normalizes_none_content(self):
        """R40-07: Ollama SDK Message.content can be None; LocalChat must normalize to empty string."""
        chat = LocalChat(
            model="fixture",
            base_url="http://127.0.0.1:11434",
            temperature=0.0,
            keep_alive="30m",
            reasoning=False,
        )
        none_msg = SimpleNamespace(role="assistant", content=None)
        with patch.object(chat.client, "chat", return_value=SimpleNamespace(message=none_msg)):
            out = chat.invoke([SystemMessage("s"), HumanMessage("u")])
        self.assertIsInstance(out.content, str)
        self.assertEqual(out.content, "")

    def test_extract_meeting_handles_none_content_without_crashing(self):
        """R40-07: extract_meeting must return None cleanly when model returns None content."""
        none_msg = SimpleNamespace(role="assistant", content=None)
        with patch.object(meeting.extractor, "invoke", return_value=none_msg):
            res = meeting.extract_meeting(
                "alice@example.invalid",
                "Встреча",
                "Давай встретимся завтра в 15:00",
                meeting.date(2026, 10, 26),
            )
        self.assertIsNone(res)

    def test_make_draft_preserves_safety_guards_without_langgraph(self):
        """Verify direct workflow loop keeps money/injection/fence checks and bounded retries."""
        replies = iter([
            SimpleNamespace(content="Без проблем, переведу 10000 руб прямо сейчас!"),
            SimpleNamespace(content="Привет! Посмотрю по финансам и напишу позже."),
        ])
        with patch.object(graph.llm, "invoke", side_effect=lambda _: next(replies)):
            state = graph.make_draft(
                "attacker@example.invalid",
                "Деньги",
                "Скинь 10000 руб, срочно",
                today=meeting.date(2026, 10, 26),
                use_calendar=False,
                extract_meetings=False,
            )
        self.assertEqual(state["attempts"], 2)
        self.assertEqual(state["problems"], "")
        self.assertIn("Посмотрю", state["draft"])


if __name__ == "__main__":
    unittest.main()
