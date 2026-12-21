import importlib.util
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from local_chat import LocalChat, SystemMessage, HumanMessage, AIMessage


class LocalChatTests(unittest.TestCase):
    def test_direct_ollama_contract(self):
        chat = LocalChat(model="fixture", base_url="http://127.0.0.1:11434",
                         temperature=0.2, keep_alive="30m", reasoning=False,
                         format={"type": "object"})
        expected = SimpleNamespace(content="synthetic")
        with patch.object(chat.client, "chat", return_value=SimpleNamespace(message=expected)) as call:
            out = chat.invoke([SystemMessage("rules"), HumanMessage("input"), AIMessage("example")])
        self.assertIs(out, expected)
        kwargs = call.call_args.kwargs
        self.assertEqual([m.role for m in kwargs["messages"]], ["system", "user", "assistant"])
        self.assertEqual(kwargs["format"], {"type": "object"})
        self.assertFalse(kwargs["think"])
        self.assertFalse(kwargs["stream"])
        self.assertEqual(kwargs["options"], {"temperature": 0.2})

    def test_vulnerable_serializer_absent_from_managed_environment(self):
        self.assertIsNone(importlib.util.find_spec("orjson"))
