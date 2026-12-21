"""HTTP-обёртка над графом. Go-шлюз зовёт POST /draft/scoped.

Агента зовёт только шлюз — и пропускает его по общему секрету AGENT_API_KEY (тот же ключ в go-gateway/.env).
Агент не имеет доступа к Calendar MCP или почтовым секретам: он только анализирует письмо
в контексте часового пояса и языка владельца и возвращает предложение черновика и встречи.
"""

import inspect
import logging
import os
import secrets

from dotenv import load_dotenv
from fastapi import Depends, FastAPI, Header, HTTPException
from pydantic import BaseModel, ConfigDict, Field

if os.getenv("SECRETARY_MANAGED") != "1":
    load_dotenv()

AGENT_API_KEY = os.getenv("AGENT_API_KEY", "").strip()
if not AGENT_API_KEY or AGENT_API_KEY.startswith("replace-"):
    raise SystemExit("❌ Задай AGENT_API_KEY в agent/.env (тот же, что в go-gateway/.env) — без ключа агента не запускаю")

from graph import make_draft  # noqa: E402
from meeting import normalize_language, resolve_today, validate_timezone_name  # noqa: E402

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")
log = logging.getLogger("agent")

# Документация /docs и /openapi.json не нужны — это внутренний сервис, лишнее не светим
app = FastAPI(title="AI Secretary Agent", docs_url=None, redoc_url=None, openapi_url=None)


def require_key(authorization: str = Header(default="")) -> None:
    """Пускает только запросы с заголовком Authorization: Bearer <AGENT_API_KEY>"""
    scheme, _, given = authorization.partition(" ")
    if scheme != "Bearer" or not secrets.compare_digest(given.strip().encode(), AGENT_API_KEY.encode()):
        raise HTTPException(status_code=401, detail="нужен заголовок Authorization: Bearer <AGENT_API_KEY>")


class DraftRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    uid: int
    sender: str = Field(max_length=500)
    subject: str = Field(max_length=1000)
    body: str = Field(max_length=20000)
    timezone: str = Field(default="Europe/Moscow", max_length=64)
    language: str = Field(default="ru", max_length=16)
    reference_time: str = Field(default="", max_length=64)
    reply_tone: str = Field(default="neutral", max_length=16)
    extract_meetings: bool = True


class MeetingOut(BaseModel):
    title: str
    start: str  # 2026-10-28 13:59
    end: str


class DraftResponse(BaseModel):
    uid: int
    draft: str
    attempts: int
    problems: str  # не пусто — даже после всех попыток черновик кривой
    meeting: MeetingOut | None = None  # предложение встречи для подтверждения владельцем в Core
    calendar_note: str = ""  # заполняется в Core после owner-scoped проверки календаря


@app.get("/livez")
@app.get("/readyz")
@app.get("/health")
def health():
    return {"status": "ok"}


# Обычный def, не async: FastAPI сам вынесет долгий вызов Ollama в отдельный поток
@app.post("/draft/scoped", response_model=DraftResponse, dependencies=[Depends(require_key)])
def draft(req: DraftRequest):
    try:
        tz = validate_timezone_name(req.timezone)
        today = resolve_today(tz, req.reference_time)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from None

    lang = normalize_language(req.language)
    log.info("✍️ Пишу черновик для UID %d (tz=%s, lang=%s)", req.uid, tz, lang)

    params = inspect.signature(make_draft).parameters
    kwargs: dict = {"use_calendar": False}
    if "today" in params:
        kwargs["today"] = today
    if "timezone_name" in params:
        kwargs["timezone_name"] = tz
    if "language" in params:
        kwargs["language"] = lang
    if "extract_meetings" in params:
        kwargs["extract_meetings"] = bool(req.extract_meetings)
    if "reply_tone" in params:
        kwargs["reply_tone"] = req.reply_tone

    result = make_draft(req.sender, req.subject, req.body, **kwargs)

    log.info("✅ UID %d: попыток %d, проблемы: %s", req.uid, result["attempts"], result["problems"] or "нет")
    if result["calendar_note"]:
        log.info("📅 UID %d: %s", req.uid, result["calendar_note"])

    return DraftResponse(
        uid=req.uid,
        draft=result["draft"],
        attempts=result["attempts"],
        problems=result["problems"],
        meeting=result["meeting"],
        calendar_note=result["calendar_note"],
    )
