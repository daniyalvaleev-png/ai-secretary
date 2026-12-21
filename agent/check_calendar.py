"""Проверка связи агент → календарь по MCP. Модель не нужна, только сам сервер календаря.

Запуск (из папки agent, с активным .venv и запущенным calendar-mcp):
    $env:CALENDAR_API_KEY = "ключ_из_calendar-mcp/.env"
    python check_calendar.py
"""

import asyncio
import os

from mcp import ClientSession
from mcp.client.streamable_http import streamablehttp_client


async def main():
    async with streamablehttp_client(
        os.getenv("CALENDAR_URL", "http://127.0.0.1:8095/mcp"),
        headers={"Authorization": "Bearer " + os.environ["CALENDAR_API_KEY"]},
    ) as (read, write, _):
        async with ClientSession(read, write) as client:
            await client.initialize()
            tools = await client.list_tools()
            print("Инструменты:", ", ".join(t.name for t in tools.tools))


asyncio.run(main())