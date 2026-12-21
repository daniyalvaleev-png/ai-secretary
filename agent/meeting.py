"""Встречи в письмах: модель только достаёт дату и время, а календарь проверяет код.

Маленькая модель путает «завтра» и «послезавтра» и плохо сама водит инструменты,
поэтому даты ей подсказываем готовой таблицей, а MCP-календарь зовём из кода.
"""

import asyncio
import json
import logging
import os
import re
from datetime import date, datetime, timedelta, timezone
from typing import TypedDict
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from mcp import ClientSession
from mcp.client.streamable_http import streamablehttp_client
from local_chat import HumanMessage, SystemMessage, LocalChat

from safety import FENCE_RULE, fence_letter

log = logging.getLogger("agent")

WEEKDAYS = ["понедельник", "вторник", "среда", "четверг", "пятница", "суббота", "воскресенье"]
WEEKDAYS_ACC = ["в понедельник", "во вторник", "в среду", "в четверг", "в пятницу", "в субботу", "в воскресенье"]
WEEKDAYS_EN = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
MONTHS_EN = [
    "january", "february", "march", "april", "may", "june",
    "july", "august", "september", "october", "november", "december",
]
DAYS_AHEAD = 14  # насколько вперёд модель может назначать встречи
WORK_START, WORK_END = 9, 21  # в какие часы владелец вообще готов встречаться
IANA_TZ_RE = re.compile(r"^(UTC|Etc/GMT[+-]?\d{1,2}|[A-Za-z][A-Za-z0-9_+-]*(?:/[A-Za-z0-9_+-]+){1,2})$")


def normalize_language(language: str | None) -> str:
    code = (language or "ru").strip().lower()
    return "en" if code.startswith("en") else "ru"


def validate_timezone_name(tz_name: str | None) -> str:
    tz = (tz_name or "Europe/Moscow").strip()
    if not tz or tz == "Local" or len(tz) > 64 or ".." in tz or not IANA_TZ_RE.match(tz):
        raise ValueError(f"invalid IANA timezone: {tz!r}")
    try:
        ZoneInfo(tz)
    except ZoneInfoNotFoundError:
        # On Windows without optional tzdata package, ZoneInfo("UTC") also raises ZoneInfoNotFoundError.
        # Distinguish "no tzdata installed" from "tzdata installed, unknown zone".
        try:
            ZoneInfo("UTC")
        except ZoneInfoNotFoundError:
            pass
        else:
            raise ValueError(f"unknown IANA timezone: {tz!r}") from None
    return tz


def resolve_today(tz_name: str | None, reference_time: str | None = None) -> date:
    """Resolve the owner's local calendar date in their IANA timezone.

    Handles midnight crossovers across owner timezones deterministically. When Core
    supplies an explicit RFC3339 reference_time with UTC offset (derived from Go's
    embedded tzdata), that exact local instant is honored even on hosts without Python tzdata.
    """
    tz = validate_timezone_name(tz_name)
    zone = None
    try:
        zone = ZoneInfo(tz)
    except ZoneInfoNotFoundError:
        zone = timezone.utc if tz == "UTC" else None

    if reference_time and reference_time.strip():
        raw = reference_time.strip()
        if raw.endswith("Z"):
            raw = raw[:-1] + "+00:00"
        dt = datetime.fromisoformat(raw)
        if dt.tzinfo is None:
            raise ValueError("reference_time must include explicit UTC offset")
        if zone is not None:
            return dt.astimezone(zone).date()
        return dt.date()

    if zone is not None:
        return datetime.now(zone).date()
    return date.today()


def check_local_datetime_in_tz(date_str: str, time_str: str, tz_name: str) -> str | None:
    """Return an error code ('nonexistent_local_time' or 'ambiguous_local_time') when
    ZoneInfo is available and the wall-clock time hits a DST gap or fold."""
    try:
        zone = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        return None
    naive = datetime.fromisoformat(f"{date_str} {time_str}")
    dt0 = naive.replace(tzinfo=zone, fold=0)
    dt1 = naive.replace(tzinfo=zone, fold=1)
    # Gap check: round-tripping through UTC changes wall clock if time doesn't exist.
    rt0 = dt0.astimezone(timezone.utc).astimezone(zone)
    if (rt0.year, rt0.month, rt0.day, rt0.hour, rt0.minute) != (naive.year, naive.month, naive.day, naive.hour, naive.minute):
        return "nonexistent_local_time"
    # Fold check: fold=0 and fold=1 have different UTC offsets for an ambiguous local time.
    if dt0.utcoffset() != dt1.utcoffset():
        return "ambiguous_local_time"
    return None


def meeting_from_extracted(ex: "Extracted", tz_name: str = "Europe/Moscow") -> "Meeting | None":
    if not ex["time"]:
        return None
    # Do not fabricate a meeting proposal for nonexistent/ambiguous DST wall-clock times.
    if check_local_datetime_in_tz(ex["date"], ex["time"], tz_name) is not None:
        return None
    start_naive = datetime.fromisoformat(f"{ex['date']} {ex['time']}")
    try:
        zone = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        end_naive = start_naive + timedelta(minutes=ex["duration"])
        return Meeting(
            title=ex["title"],
            start=start_naive.strftime("%Y-%m-%d %H:%M"),
            end=end_naive.strftime("%Y-%m-%d %H:%M"),
        )
    # Compute end via UTC so DST spring-forward/fall-back transitions preserve exact duration
    # and never land in a nonexistent gap; emit RFC3339 when crossing a DST offset change.
    start_tz = start_naive.replace(tzinfo=zone, fold=0)
    end_tz = (start_tz.astimezone(timezone.utc) + timedelta(minutes=ex["duration"])).astimezone(zone)
    if start_tz.utcoffset() != end_tz.utcoffset():
        return Meeting(title=ex["title"], start=start_tz.isoformat(), end=end_tz.isoformat())
    return Meeting(
        title=ex["title"],
        start=start_tz.strftime("%Y-%m-%d %H:%M"),
        end=end_tz.strftime("%Y-%m-%d %H:%M"),
    )

MEETING_SCHEMA = {
    "type": "object",
    "properties": {
        "есть_встреча": {"type": "boolean"},
        "дата": {"type": "string"},
        "время": {"type": "string"},
        "длительность_минут": {"type": "integer"},
        "название": {"type": "string"},
    },
    "required": ["есть_встреча", "дата", "время", "длительность_минут", "название"],
}

extractor = LocalChat(
    model=os.getenv("DRAFT_MODEL", "granite4.2:3b"),
    base_url=os.getenv("OLLAMA_URL", "http://localhost:11434"),
    temperature=0,
    keep_alive="30m",
    reasoning=False,
    format=MEETING_SCHEMA,  # structured output, как в Go-шлюзе
)


class Extracted(TypedDict):
    date: str  # 2026-10-28
    time: str  # 13:59 или "" — время не назвали
    duration: int
    title: str


class Meeting(TypedDict):
    title: str
    start: str  # 2026-10-28 13:59
    end: str


def date_table(today: date, language: str = "ru") -> str:
    """«сегодня — 2026-10-26, понедельник» и т.д. Модель выбирает дату из таблицы, а не считает сама."""
    lang = normalize_language(language)
    labels = {0: "today", 1: "tomorrow", 2: "day after tomorrow"} if lang == "en" else {0: "сегодня", 1: "завтра", 2: "послезавтра"}
    names = WEEKDAYS_EN if lang == "en" else WEEKDAYS
    lines = []
    for i in range(DAYS_AHEAD):
        d = today + timedelta(days=i)
        prefix = labels.get(i, "")
        lines.append(f"{prefix + ' — ' if prefix else ''}{d.isoformat()}, {names[d.weekday()]}")
    return "\n".join(lines)


def extract_meeting(sender: str, subject: str, body: str, today: date, language: str = "ru") -> Extracted | None:
    lang = normalize_language(language)
    system = f"""Ты достаёшь из письма предложение встретиться, созвониться или прийти на собеседование.
- "есть_встреча": true, только если отправитель предлагает встречу или звонок в конкретный день.
- "дата": дата из таблицы ниже, ГГГГ-ММ-ДД. Ничего не считай сам — найди нужный день в таблице. Если день не назван — пустая строка.
- "время": ЧЧ:ММ, если время названо («в 13 часов 59 минут» = 13:59, «в 6 вечера» = 18:00, "at 3pm" = 15:00). Иначе пустая строка.
- "длительность_минут": если сказано, иначе 60.
- "название": 2–5 слов, например «Встреча с Васей в парке» или "Call with Alex".

{FENCE_RULE}

Таблица дат ({lang}):
{date_table(today, lang)}"""

    resp = extractor.invoke([SystemMessage(system), HumanMessage(fence_letter(sender, subject, body))])
    try:
        raw = json.loads(resp.content or "")
    except (json.JSONDecodeError, TypeError):
        log.warning("Модель вернула некорректный JSON встречи")
        return None

    return validate(raw, today, f"{subject} {body}")


# «в пятницу», «во вторник», «в среду» — корни, чтобы ловить все падежи
WEEKDAY_ROOTS = ["понедельник", "вторник", "сред", "четверг", "пятниц", "суббот", "воскресен"]


# «3 ноября», «15 января» — месяцы в родительном падеже
MONTHS_GEN = ["января", "февраля", "марта", "апреля", "мая", "июня",
              "июля", "августа", "сентября", "октября", "ноября", "декабря"]


def nearest_date(day: int, month: int, today: date) -> date | None:
    """Ближайшая такая дата не раньше сегодня: «3 ноября» в декабре — это уже следующий год."""
    for year in (today.year, today.year + 1):
        try:
            d = date(year, month, day)
        except ValueError:  # «31 ноября»
            return None
        if d >= today:
            return d
    return None


def explicit_date(low: str, today: date) -> date | None:
    """«3 ноября», «03.11», «3.11.2026». Тут модель путалась: «3 ноября» записала на 31 октября."""
    m = re.search(r"\b(\d{1,2})\s+(" + "|".join(MONTHS_GEN) + r")\b", low)
    if m:
        return nearest_date(int(m[1]), MONTHS_GEN.index(m[2]) + 1, today)

    # «03.11» или «3.11.2026». Время «10.30» сюда не попадёт: у даты месяц от 1 до 12
    m = re.search(r"\b(\d{1,2})\.(\d{1,2})(?:\.(\d{4}))?\b", low)
    if m and 1 <= int(m[2]) <= 12:
        if m[3]:
            try:
                return date(int(m[3]), int(m[2]), int(m[1]))
            except ValueError:
                return None
        return nearest_date(int(m[1]), int(m[2]), today)
    return None


def date_from_words(text: str, today: date) -> date | None:
    """Даты считает код, а не модель — она ошибалась (пятницу записала на четверг, 3 ноября — на 31 октября)."""
    low = text.lower()
    if d := explicit_date(low, today):  # явная дата важнее «завтра»
        return d
    m_en = re.search(r"\b(" + "|".join(MONTHS_EN) + r")\s+(\d{1,2})\b", low)
    if m_en:
        return nearest_date(int(m_en[2]), MONTHS_EN.index(m_en[1]) + 1, today)
    if "следующ" in low or "next " in low:  # «в следующую пятницу» — неоднозначно, пусть решает модель
        return None
    if "послезавтра" in low or "day after tomorrow" in low:
        return today + timedelta(days=2)
    if "завтра" in low or re.search(r"\btomorrow\b", low):
        return today + timedelta(days=1)
    if "сегодня" in low or re.search(r"\btoday\b", low):
        return today
    for weekday, root in enumerate(WEEKDAY_ROOTS):
        if re.search(r"\b(в|во)\s+" + root, low):
            return today + timedelta(days=(weekday - today.weekday()) % 7 or 7)
    for weekday, name in enumerate(WEEKDAYS_EN):
        if re.search(r"\bon\s+" + name.lower() + r"\b", low):
            return today + timedelta(days=(weekday - today.weekday()) % 7 or 7)
    return None


def time_in_text(hour: int, minute: int, text: str) -> bool:
    """Есть ли это время в письме: «18:00», «в 18», «в 6 вечера». Модель любит выдумывать время из примеров."""
    numbers = {int(n) for n in re.findall(r"\d+", text)}
    hour_mentioned = hour in numbers or (hour % 12 or 12) in numbers
    return hour_mentioned and (minute == 0 or minute in numbers)


def validate(raw: dict, today: date, text: str) -> Extracted | None:
    """Не верим модели на слово: дата должна быть из таблицы, время — настоящим и взятым из письма."""
    if not raw.get("есть_встреча"):
        return None

    # «завтра», «в пятницу» код понимает сам и надёжнее модели; модель нужна для «3 ноября»
    d = date_from_words(text, today)
    if d is None:
        try:
            d = date.fromisoformat(raw.get("дата", ""))
        except ValueError:
            return None
    if not today <= d < today + timedelta(days=DAYS_AHEAD):
        return None

    t = ""
    m = re.fullmatch(r"(\d{1,2}):(\d{2})", raw.get("время", "").strip())
    if m and int(m[1]) < 24 and int(m[2]) < 60 and time_in_text(int(m[1]), int(m[2]), text):
        t = f"{int(m[1]):02d}:{m[2]}"

    duration = raw.get("длительность_минут") or 60
    if not 5 <= duration <= 8 * 60:
        duration = 60

    title = raw.get("название", "").strip() or "Встреча"
    return Extracted(date=d.isoformat(), time=t, duration=duration, title=title)


# --- Календарь по MCP ---

def calendar_enabled() -> bool:
    return bool(os.getenv("CALENDAR_API_KEY"))


def call_calendar(tool: str, args: dict) -> dict:
    """Синхронная обёртка: граф у нас синхронный, а MCP-клиент асинхронный."""

    async def run():
        async with streamablehttp_client(
            os.getenv("CALENDAR_URL", "http://127.0.0.1:8095/mcp"),
            headers={"Authorization": "Bearer " + os.environ["CALENDAR_API_KEY"]},
        ) as (read, write, _):
            async with ClientSession(read, write) as client:
                await client.initialize()
                result = await client.call_tool(tool, args)
                if result.isError:
                    raise RuntimeError("calendar tool failed")
                return json.loads(result.content[0].text)

    return asyncio.run(run())


def suggest_times(slots: list[dict], wanted: datetime | None, duration: int, limit: int = 2) -> list[str]:
    """Конкретные времена вместо диапазонов: ближайшие к запрошенному, которые влезают в свободные окна.
    Окно до встречи → самое позднее начало в нём, окно после → самое раннее."""
    candidates = []
    for s in slots:
        start = datetime.fromisoformat(s["start"])
        end = datetime.fromisoformat(s["end"])
        latest = end - timedelta(minutes=duration)
        pick = latest if wanted and latest <= wanted else start
        candidates.append(pick)

    if wanted:
        candidates.sort(key=lambda c: abs(c - wanted))
    return sorted(c.strftime("%H:%M") for c in candidates[:limit])


def check_calendar(ex: Extracted) -> tuple[str, Meeting | None]:
    """Возвращает (факты для черновика, встречу для кнопки «В календарь»).

    Факты — сухие, без указаний («ЗАНЯТО. Можно предложить: …»): иначе модель пересказывает их в ответе.
    Что с ними делать, модель видит в примерах SYSTEM_PROMPT."""
    day = WEEKDAYS_ACC[date.fromisoformat(ex["date"]).weekday()]

    meeting = None
    if ex["time"]:
        start = datetime.fromisoformat(f"{ex['date']} {ex['time']}")
        end = start + timedelta(minutes=ex["duration"])
        meeting = Meeting(title=ex["title"], start=start.strftime("%Y-%m-%d %H:%M"), end=end.strftime("%Y-%m-%d %H:%M"))

    if not calendar_enabled():
        return "", meeting

    try:
        free = call_calendar("find_free_slots", {
            "date": ex["date"],
            "duration_minutes": ex["duration"],
            "work_start_hour": WORK_START,
            "work_end_hour": WORK_END,
        })
    except Exception as e:  # календарь лежит — черновик всё равно нужен, просто без фактов
        log.warning("⚠️ Календарь недоступен: %s", e)
        return "", meeting

    slots = free["slots"]
    whole_day = len(slots) == 1 and slots[0]["start"][11:] == f"{WORK_START:02d}:00" and slots[0]["end"][11:] == f"{WORK_END:02d}:00"

    if meeting is None:  # день назвали, а время нет
        if whole_day:
            return f"Календарь: {day} — свободен весь день.", None
        if not slots:
            return f"Календарь: {day} — всё занято.", None
        return f"Календарь: {day} — можно предложить: {' или '.join(suggest_times(slots, None, ex['duration']))}.", None

    # Строки формата «2026-10-28 13:59» сравниваются как даты — можно обойтись без парсинга
    if any(s["start"] <= meeting["start"] and meeting["end"] <= s["end"] for s in slots):
        return f"Календарь: {day} в {ex['time']} — СВОБОДНО.", meeting

        # Время занято — встреча ещё не согласована: мы предлагаем другое время, поэтому кнопки «В календарь» нет
    wanted = datetime.fromisoformat(meeting["start"])
    options = suggest_times(slots, wanted, ex["duration"])
    if not options:
        return f"Календарь: {day} в {ex['time']} — ЗАНЯТО, и весь день занят.", None
    return f"Календарь: {day} в {ex['time']} — ЗАНЯТО. Можно предложить: {' или '.join(options)}.", None