"""Minimal local Ollama transport using the official SDK and standard JSON.
The Agent's existing prompts and validation remain in graph.py/meeting.py.
"""
from ollama import Client, Message


def SystemMessage(content: str) -> Message:
    return Message(role="system", content=content)


def HumanMessage(content: str) -> Message:
    return Message(role="user", content=content)


def AIMessage(content: str) -> Message:
    return Message(role="assistant", content=content)


class LocalChat:
    def __init__(self, *, model, base_url, temperature, keep_alive, reasoning, format=None):
        self.model = model
        self.client = Client(host=base_url, timeout=90.0)
        self.temperature = temperature
        self.keep_alive = keep_alive
        self.reasoning = reasoning
        self.format = format

    def invoke(self, messages):
        response = self.client.chat(
            model=self.model,
            messages=messages,
            options={"temperature": self.temperature},
            keep_alive=self.keep_alive,
            think=self.reasoning,
            format=self.format,
            stream=False,
        )
        msg = response.message
        if msg.content is None:
            return Message(role=msg.role, content="")
        return msg
