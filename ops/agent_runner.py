"""Uvicorn entry point used by the Windows supervisor."""
import os
from pathlib import Path
from threading import Thread
import time
import uvicorn

server = uvicorn.Server(uvicorn.Config(
    "server:app", host="127.0.0.1", port=int(os.environ["NATIVE_AGENT_PORT"]),
    timeout_graceful_shutdown=25,
))


def observe_stop():
    stop_file = Path(os.environ["SECRETARY_STOP_FILE"])
    while not stop_file.exists():
        time.sleep(0.25)
    server.should_exit = True


Thread(target=observe_stop, daemon=True).start()
server.run()
raise SystemExit(0 if server.started else 1)
