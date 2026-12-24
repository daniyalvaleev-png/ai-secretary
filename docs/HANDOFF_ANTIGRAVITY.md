# AI Secretary — Отчёт об инвентаризации и приёмке передачи (Antigravity Handover)

- **Дата аудита:** 2026-12-21
- **Рабочая директория:** `C:\Users\daniy\ai-secretary`
- **Контрольная точка приёмки:** ветка `review/v0.5.0`, коммит `becc3a08e264f42fd82b0a090984763a5ab65078`
- **Статус проекта на момент передачи:** `ACCEPTED WITH LIMITATIONS` (локальный/пилотный стенд; промышленная эксплуатация и реальная переписка не согласованы до закрытия открытых P1-рисков)
- **Характер этапа:** первичная read-only инвентаризация без изменения архитектуры, кода, миграций, БД и веток Git

---

## 1. Фактическое состояние Git

Проверено командами `git status --short --branch`, `git rev-parse HEAD`, `git branch -vv`, `git remote -v`, `git tag -l`, `git show`, `git log -n 15`.

| Параметр | Фактическое значение | Соответствие ТЗ передачи |
|---|---|---|
| Активная ветка | `review/v0.5.0` | Совпадает |
| `HEAD` | `becc3a08e264f42fd82b0a090984763a5ab65078` (`review(v0.5.0): harden owner setup, session rotation and user workflows`) | Совпадает |
| Предыдущая проверенная ветка | `review/v0.4.0` → `6df0a2e` (`review(v0.4.0): fix 9 durable jobs/outbox/scheduler/agent/flutter defects and add REVIEW_V0.4.0.md`) | Совпадает |
| Исходная feature-ветка v0.5.0 | `feature/v0.5.0-user-flow-settings` → `b80e2d9` (`feat(v0.5.0): complete user flow and settings`) | Совпадает |
| Состояние рабочего дерева до создания данного файла | Чистое (`## review/v0.5.0`, незакоммиченных изменений нет) | Совпадает |
| Remote `origin` | `https://github.com/daniyalvaleev-png/ai-secretary.git` | Проверено |
| Теги | `v0.3.2` (указывает на `19d906d` / `master`) | Проверено |

### Локальные ветки (10)

| Ветка | Коммит | Примечание |
|---|---|---|
| `master` | `19d906d` | `[origin/master: ahead 1]`, тег `v0.3.2` (не изменять) |
| `feature/v0.3.3-multiaccount` | `3b558ce` | Историческая feature-ветка |
| `review/v0.3.3` | `4efa28f` | Историческая review-ветка |
| `feature/v0.3.4-calendar-isolation` | `cc44098` | Историческая feature-ветка |
| `review/v0.3.4` | `0ef8af0` | Историческая review-ветка |
| `feature/v0.3.5-isolation-acceptance` | `16405fd` | Историческая feature-ветка |
| `feature/v0.4.0-durable-jobs-outbox` | `b78b362` | `[origin/feature/v0.4.0-durable-jobs-outbox]` |
| `review/v0.4.0` | `6df0a2e` | Базовая контрольная точка v0.4.0 |
| `feature/v0.5.0-user-flow-settings` | `b80e2d9` | Исходная feature-ветка v0.5.0 (не изменять) |
| `* review/v0.5.0` | `becc3a0` | **Текущая активная ветка** |

> [!NOTE]
> В рабочем каталоге присутствуют локальные игнорируемые Git файлы и каталоги: `go-gateway/{.env,secretary.db*,credentials.json,token.json}`, `calendar-mcp/{.env,calendar.db*,credentials.json,google_token.json}`, `agent/{.env,.venv}`, `.local/` (артефакты проверок, виртуальные окружения `venv`/`venv-v040`, сборки Web `web`/`r50web`, логи). Они не отслеживаются Git и не должны модифицироваться при тестировании.

---

## 2. Фактическая архитектура и границы доверия

```mermaid
flowchart LR
  UI["app (Flutter Web / Desktop / Android)\nWorkspaceShell · DraftStore · 14 Settings"] -->|"REST + Outbox cursor/ACK\n(HTTP loopback / HTTPS remote)"| Core
  subgraph Core["go-gateway (Core Go :8080, SQLite v9 WAL)"]
    API["Owner-scoped REST API\n(Auth, Setup, Mail, Calendar, Accounts, Jobs, Settings, Backup)"] --> DB[("secretary.db (v9)\nusers · sessions · user_settings · mail_accounts\nmessages · durable_jobs · job_attempts\noutbox_state · outbox_events · outbox_deliveries\nmessage_calendar_links · account_secrets")]
    Sched["Multi-User Scheduler\n(sync + analysis, auto_sync_enabled)"] --> DB
    Workers["4 Durable Workers\n(immediate claim · lease 30s · heartbeat 6s · fencing · DLQ)"] <--> DB
  end
  Workers -->|"AISec-Service-V1 HMAC + nonce + body SHA-256 + scopes"| Cal["calendar-mcp (Go :8095)\nStreamable HTTP MCP, SQLite only"]
  Cal --> CalDB[("calendar.db (v2)\nevents · calendar_service_nonces\ncalendar_idempotency · calendar_legacy_adoptions")]
  Workers -->|"POST /draft/scoped\n(Bearer AGENT_API_KEY, no secrets)"| Agent["agent (FastAPI :8090)\ndirect ollama==0.6.3"]
  Workers -->|"Email analysis (go-gateway/ollama.go)"| Ollama["Ollama :11434 (host, granite4.2:3b)"]
  Agent --> Ollama
  Workers -.->|"opt-in MAIL_SYNC_ENABLED / MAIL_SEND_ENABLED\nSSRF-guarded netpolicy"| Mail["IMAP / SMTP"]
```

### Ключевые инварианты безопасности (сохранять без ослабления)

1. **Единый владелец бизнес-состояния:** только `go-gateway` (Core) работает с `secretary.db`, сессиями, почтовыми секретами и решениями об отправке.
2. **Изоляция владельцев:** все бизнес-запросы проходят `requireSession` / `withMessage`, используют серверный `owner_id` из проверенной сессии (клиентский `owner_id` игнорируется или отклоняется), защищены составными внешними ключами и `WHERE owner_id=?`.
3. **Сессии и пароли:** `bcrypt` cost 12 (проверка <= 72 байт до хеширования), SHA-256 токенов в БД, привязка сессий к `users.auth_version`, транзакционная смена пароля с ротацией токена и немедленной отменой активных операций через `activeSessions`. В Web токен хранится только в памяти страницы (`kIsWeb` очищает `session_token` из `SharedPreferences`).
4. **Почтовые секреты:** AES-256-GCM (`go-gateway/secrets.go`) с AAD, привязанным к `(key_version, owner_id, account_id, kind)`; write-only API; `MAIL_SYNC_ENABLED=0` и `MAIL_SEND_ENABLED=0` по умолчанию; SSRF-защита (`netpolicy.go`).
5. **Безопасная отправка:** `require_send_confirmation` неизменяемо `true` на сервере; отправка требует подписанный `preview_token` с привязкой к владельцу, сессии, аккаунту и ревизии; максимум 1 попытка в `durable_jobs`; любой неопределённый результат становится `send_unknown` + `dead` и требует ручной сверки `POST /api/emails/{id}/reconcile` с `resolution` и `expected_revision`.
6. **Межсервисная авторизация Calendar MCP:** схема `AISec-Service-V1` (HMAC-SHA256 по payload, TTL <= 120s, clock skew <= 30s, SHA-256 тела, строгие `scopes`: `calendar:read`/`write`/`delete`, запрет `owner_id` в query/header/JSON-аргументах, персистентная защита от replay в `calendar_service_nonces`).
7. **Граница Agent:** FastAPI с отключёнными `/docs`/`/openapi.json`, `Bearer AGENT_API_KEY`, `extra="forbid"` на `POST /draft/scoped`, без БД, без почтовых секретов и без доступа к `calendar-mcp` в Compose-сети (`calendar_internal`).
8. **Локальная первичная регистрация (`POST /api/setup/owner`):** разрешена только при `LOCAL_OWNER_SETUP=1`, не в контейнере, при `MULTI_USER_ENABLED!=1`, на loopback, при совпадении `Host`/`Origin`, `application/json`, пустых таблицах `users`/`emails`/`processed_uids` и совпадении логина с `OWNER_LOGIN`. До регистрации `/readyz` возвращает `503`.

---

## 3. Актуальная карта проекта

### 3.1. Корень репозитория

| Путь | Назначение |
|---|---|
| `secretary.ps1` | PowerShell-обёртка над `py -3.13 ./ops/manage.py` |
| `compose.yaml` | Docker Compose стек: `core`, `agent`, `calendar`, профильный `snapshot`; сети `private` (internal), `calendar_internal` (internal), `egress`; тома `core_data`, `calendar_data` |
| `Dockerfile.go` | Multi-stage сборка (`golang:1.27.4-bookworm` + `GOTOOLCHAIN=go1.27.5` → `scratch`, `USER 10001:10001`) для `go-gateway` и `calendar-mcp` + `/probe` |
| `Dockerfile.agent` | Сборка `agent` на `python:3.13.0-slim-bookworm` с `--require-hashes` из `agent/requirements.lock.txt`, `USER 10001:10001` |
| `.env.example` | Шаблон конфигурации без реальных секретов |
| `.github/workflows/checks.yml` | CI workflow (Go tests/race/vet/build/govulncheck, Python tests/pip-audit, Flutter analyze/test/web + Compose smoke, опционально Android debug APK) |
| `evals/cases.json` | Корпус оценочных кейсов модели (`AC08`) |
| `docs/` | 22 документа архитектуры, аудита, приёмки, эксплуатации и релизов (`v0.2.0`–`v0.5.0`) |

### 3.2. Core — Go (`go-gateway/`)

Модуль `go-gateway` (`go 1.27.0`, `toolchain go1.27.5`; `modernc.org/sqlite v1.61.0`, `go-imap v1.2.1`, `modelcontextprotocol/go-sdk v1.8.0`, `x/crypto v0.59.0`, `x/oauth2 v0.37.0`).

| Группа | Ключевые файлы | Ответственность |
|---|---|---|
| Точка входа и эксплуатация | `main.go`, `operations.go`, `stop_file.go`, `users_cli.go`, `adopt_legacy.go` | Запуск HTTP-сервера и 4 durable-воркеров, CLI (`create-user`, `reset-password`, `migrate-db`, `adopt-legacy`, `gmail-auth`), `/livez`, `/readyz`, `/api/status`, проверка Host=loopback, graceful shutdown |
| Миграции SQLite (v1→v9) | `migrations.go`, `legacy_import.go`, `v4_mail.go`, `v5_multiaccount.go`, `v6_account_revision.go`, `v7_calendar_and_sessions.go`, `v8_durable_work.go`, `v9_user_experience.go` | Транзакционные миграции (`PRAGMA application_id = 0x41495347`, `PRAGMA user_version = 9`, WAL, `foreign_keys = ON`, `MaxOpenConns(1)`). Сохраняют legacy `emails`/`processed_uids` |
| Авторизация и защита | `auth.go`, `protect.go`, `secrets.go`, `netpolicy.go`, `injection.go`, `intake.go` | Bcrypt, сессии с `auth_version` и случайным rowid, rate limiting, security headers, CORS, AES-256-GCM секреты, SSRF-dialer, защита от prompt injection и mail-bomb |
| REST API и действия | `api.go`, `api_actions.go`, `actions.go`, `v5_user_flow_api.go`, `settings.go`, `accounts.go`, `account_operations.go`, `calendar_api.go` | Полный owner-scoped API: setup, login/logout/sessions/change-password, settings, accounts CRUD/test/sync/archive/purge, emails CRUD/draft/preview/send/reconcile, calendar CRUD/conflicts/free-slots, backup status/export, jobs/outbox |
| Почта и ИИ | `mail.go`, `mail_repository.go`, `imap_sync.go`, `sender_router.go`, `gmail.go`, `ollama.go`, `agent.go`, `storage.go` | Owner-scoped IMAP/SMTP (opt-in), маршрутизация отправителя, анализ писем через Ollama (`ollama.go`), клиент `POST /draft/scoped` (`agent.go`) с применением подписи владельца |
| Durable Jobs и Outbox | `durable_jobs.go`, `durable_runtime.go`, `durable_outbox.go`, `durable_calendar.go`, `scoped_events.go`, `events.go`, `calendar.go` | Атомарный claim (`BEGIN IMMEDIATE`), lease 30s / heartbeat 6s, fencing, backoff с jitter, DLQ, лимиты 2000 всего / 250 на владельца, fair scheduling, Transactional Outbox с ACK/retention/quiet_hours/urgent_only, подписанный клиент Calendar MCP |
| Legacy (заблокировано) | `telegram.go` | Старый Telegram-код (не запускается в Core runtime) |
| Тесты | 17 файлов `*_test.go` (106 тестовых функций `Test*` + `TestMain`) | Модульные, интеграционные, миграционные, изоляция 3 владельцев, crash/lease, v0.5.0 user flow |

### 3.3. Calendar MCP — Go (`calendar-mcp/`)

Модуль `calendar-mcp` (`go 1.27.0`, `toolchain go1.27.5`; `modelcontextprotocol/go-sdk v1.8.0`, `modernc.org/sqlite v1.61.0`).

| Файл | Ответственность |
|---|---|
| `main.go`, `stop_file.go` | Запуск Streamable HTTP MCP на `/mcp`, `/livez`, `/readyz`, CLI (`migrate-db`, `adopt-legacy`, `google-auth`). В runtime допускается только `SQLiteCalendar` |
| `auth.go` | Проверка `AISec-Service-V1` (HMAC, TTL, clock skew, body SHA-256, scopes, запрет `owner_id` в параметрах/JSON, `SQLiteNonceStore`) |
| `migrations.go`, `adopt_legacy.go` | Схема SQLite `v2` (`PRAGMA application_id = 0x41495343`): `events`, `calendar_service_nonces`, `calendar_idempotency`, `calendar_legacy_adoptions` |
| `calendar.go`, `sqlite_calendar.go`, `timeparse.go`, `tools.go` | Owner-scoped MCP-инструменты: `now`, `list_events`, `get_event`, `search_events`, `check_conflicts`, `find_free_slots`, `create_event`, `update_event`, `delete_event`; строгий парсинг дат и DST-проверки |
| `google-auth.go`, `google-calendar.go` | Код Google Calendar backend (заблокирован в multi-owner runtime проверкой в `main.go`) |
| Тесты | 6 файлов `*_test.go` (18 тестовых функций `Test*` + `TestMain`) |

### 3.4. Agent — Python (`agent/`)

Python 3.13 (`ollama==0.6.3`, `fastapi==0.162.0`, `uvicorn==0.54.0`, `python-dotenv==1.2.4`, `mcp==1.30.0`, `opentelemetry-api>=1.45.2`; без `LangGraph`/`LangChain`/`orjson`; зафиксировано в `requirements.lock.txt` с SHA-256 хешами).

| Файл | Ответственность |
|---|---|
| `server.py` | FastAPI-сервис: `/livez`, `/readyz`, `/health`, `POST /draft/scoped` (`extra="forbid"`, `Bearer AGENT_API_KEY`, валидация IANA TZ, `reference_time`, `language`, `reply_tone`, `extract_meetings`; вызывает `make_draft(..., use_calendar=False)`) |
| `graph.py` | Пайплайн без LangGraph: `extract_meeting_node` → `check_calendar_node` (в scoped-режиме без обращения к MCP) → цикл `write_draft` + `check_draft` (до 3 попыток) с правилами RU/EN, защитой от согласия на деньги/сделки, мета-утечек и реквизитов |
| `local_chat.py` | Прямая обёртка над `ollama==0.6.3` (`reasoning=False` для `granite4.2:3b`) |
| `meeting.py` | Извлечение даты/времени встречи, валидация IANA TZ, `resolve_today`, проверки DST gap/fold |
| `safety.py` | Изоляция чужого текста тегами `<письмо>...</письмо>`, поиск утечек реквизитов |
| `eval_drafts.py`, `eval_meetings.py`, `check_calendar.py` | Утилиты оценки качества и диагностики |
| Тесты | 7 файлов `test_*.py` (31 тест `def test_*`) |

### 3.5. App — Flutter (`app/`)

Flutter 3.50.0 / Dart ^3.14.0 (`material_ui ^1.1.0`, `http ^1.6.0`, `shared_preferences ^2.5.6`, `flutter_local_notifications ^23.0.2`). Целевые платформы: Web, Desktop (Windows), Android.

| Файл | Ответственность |
|---|---|
| `lib/main.dart` | `SecretaryApp`: восстановление сессии (Web только в памяти, native в `SharedPreferences`), загрузка серверных `UserSettings`, живые `themeMode` и `locale`, `_OfflineSessionScreen` |
| `lib/api.dart` | `ApiClient`: запрет удалённого HTTP и userinfo, таймауты и `CancelToken`, защита от гонки смены токена/сервера, все REST-методы Core |
| `lib/models.dart`, `lib/l10n.dart`, `lib/ui.dart` | Модели данных, RU/EN словарь `S` и `humanErrorCode`, светлая/тёмная темы и общие виджеты |
| `lib/draft_store.dart` | Персистентное автосохранение локальных черновиков в `SharedPreferences` по `(baseUrl, login, uid)` с привязкой к `accountId` и совместимостью со старым строковым форматом |
| `lib/live.dart`, `lib/notifications.dart` | Long-poll чтение `/api/events`, курсор/ACK, дедупликация, локальные системные уведомления |
| `lib/screens/login_screen.dart` | Вход и первичная регистрация владельца (`/api/setup/status`, `/api/setup/owner`) |
| `lib/screens/workspace_shell.dart` | Адаптивная оболочка (`>= 840px` sidebar / `< 840px` bottom bar), 5 вкладок, бейджи с debounce 300 мс, запуск `OnboardingScreen` |
| `lib/screens/onboarding_screen.dart` | 5-шаговый мастер настройки |
| `lib/screens/emails_screen.dart`, `email_screen.dart` | Категории, фильтр по аккаунту, серверный поиск `q` с защитой от гонок, карточка письма, `DraftStore`, подписанный предпросмотр/отправка, панель ручной сверки `send_unknown` с `expected_revision` |
| `lib/screens/calendar_screen.dart` | Просмотр 7/14/30 дней, поиск, CRUD событий, проверка конфликтов и подбор свободных окон |
| `lib/screens/accounts_screen.dart` | Менеджер IMAP/SMTP-аккаунтов (включая `include_archived=1`), тест подключения, синхронизация, архивирование, `purge` |
| `lib/screens/jobs_screen.dart` | Монитор Durable Jobs, активные воркеры, история попыток, отмена, вкладка `Outbox deliveries` |
| `lib/screens/settings_screen.dart` | 14 функциональных категорий настроек, управление сессиями, смена пароля, статус/экспорт backup, живой `/api/status` |
| Тесты | `test/app_test.dart`, `test/v050_user_flow_test.dart` (29 тестов `test`/`testWidgets`) |

### 3.6. Инфраструктура и верификация (`ops/`)

| Файл | Назначение |
|---|---|
| `ops/manage.py` | Единый CLI (`doctor`, `init`, `setup`, `build`, `build-web`, `owner`, `add-user`, `reset-password`, `start`, `stop`, `supervise`, `status`, `logs`, `backup`, `restore`, `test`, `verify-durable`, `verify-isolation`) |
| `ops/agent_runner.py` | Обёртка запуска uvicorn для нативного супервизора |
| `ops/snapshot.py`, `ops/test_snapshot.py` | Онлайн-резервирование и восстановление SQLite с SHA-256, `manifest.json` и `integrity_check` (2 теста) |
| `ops/smoke.py`, `ops/smoke_setup.py`, `ops/compose_smoke.py` | Нативные, браузерные (Playwright + Edge/Chromium), setup и Docker Compose дымовые проверки на временных БД/томах |
| `ops/verify_durable.py`, `ops/verify_isolation.py` | Комплексная верификация миграций, backup/restore, принудительного `kill` Core, 3-owner изоляции, уязвимостей (`govulncheck`/`pip-audit`), Docker-сетей и `go test -race` |
| `ops/probe.go` | Минимальный HTTP-probe бинарник для `healthcheck` в `scratch`-контейнерах |

---

## 4. Доступное окружение и команды сборки/тестирования/запуска

### 4.1. Фактическая проверка локального окружения (`py -3.13 ops/manage.py doctor`)

Проверено 2026-12-21:
- **Python:** `3.13.0` (`py -3.13`, окружение `.local/venv-v040` существует)
- **Go:** системный `go1.27.0 windows/amd64` (внутри `go-gateway/` и `calendar-mcp/` модули задают `toolchain go1.27.5`)
- **Flutter:** `3.50.0` (channel stable, revision `ab2912035e`)
- **Docker:** установлен, Docker Engine доступен
- **Ollama:** установлена
- **PowerShell:** `pwsh` доступен

### 4.2. Основные команды

**Нативный запуск на Windows:**
```powershell
./secretary.ps1 doctor
./secretary.ps1 init <owner-login>          # создаёт .env со случайными ключами
./secretary.ps1 setup                       # создаёт .local/venv-v040 по requirements.lock.txt
./secretary.ps1 owner                       # CLI-создание владельца (рекомендуется на общем ПК)
./secretary.ps1 build-web                   # Flutter Web с локальными ресурсами -> .local/web
./secretary.ps1 start                       # сборка Go + запуск supervisor (Core, Agent, Calendar)
./secretary.ps1 status
./secretary.ps1 logs --tail 35
./secretary.ps1 stop
```

**Резервное копирование и многопользовательский режим:**
```powershell
./secretary.ps1 backup                      # снимок .local/default/{core,calendar}
./secretary.ps1 backup --legacy             # снимок legacy-БД в go-gateway/ и calendar-mcp/
./secretary.ps1 --instance .local/test-restore restore <snapshot-dir>
./secretary.ps1 add-user <another-login>    # требует MULTI_USER_ENABLED=1 и остановленный instance
./secretary.ps1 reset-password
```

**Docker Compose:**
```powershell
./secretary.ps1 build-web
docker compose config --quiet
docker compose build
docker compose run --rm --no-deps core create-user <owner-login>
docker compose up -d --wait
docker compose ps
docker compose stop
```

**Тестирование и верификация:**
```powershell
./secretary.ps1 test                        # Go tests + vet, Python pip check + unittest, ops unittest, Flutter analyze + test
./secretary.ps1 test --race                 # то же + go test -race (на Linux)
./secretary.ps1 verify-durable              # базовый прогон durable-проверок
./secretary.ps1 verify-durable --full       # полный прогон (миграции, crash, vuln, docker isolation, race, smoke)
py -3.13 ops/smoke_setup.py <web-dir>       # проверка первичной регистрации через UI
py -3.13 ops/smoke.py --browser             # нативный + браузерный smoke (Edge) с локальной Ollama
py -3.13 ops/compose_smoke.py --with-ollama # Compose + Ollama smoke на временном проекте
```

### 4.3. Статус тестов

> [!IMPORTANT]
> В ходе текущей read-only инвентаризации тесты **не перезапускались**. Статически подтверждено наличие тестовых функций в исходниках `becc3a0`:
> - `go-gateway`: 106 `Test*` (+ `TestMain` = 107 совпадений `^func Test`)
> - `calendar-mcp`: 18 `Test*` (+ `TestMain` = 19 совпадений `^func Test`)
> - `agent`: 31 `def test_*`
> - `ops`: 2 `def test_*`
> - `app`: 29 `test`/`testWidgets`
>
> Результаты приёмочных прогонов (Go/Calendar/Agent/Flutter, Go Race Detector, `govulncheck`, `pip-audit`, OSV pub.dev, Windows+Edge, Docker Compose+Ollama, 3-owner isolation) зафиксированы в [REVIEW_V0.5.0.md](REVIEW_V0.5.0.md) для коммита `becc3a0`. При начале любых кодовых изменений соответствующие наборы тестов должны быть запущены повторно.

---

## 5. Расхождения между документацией и фактической реализацией

Зафиксировано при сопоставлении кода (`becc3a0`) с `README.md`, `docs/ARCHITECTURE_CURRENT.md`, `docs/RELEASE_V0.5.0.md`, `docs/OPERATIONS.md` и `.github/workflows/checks.yml`:

| # | Область | Что указано в документации / описании | Фактическая реализация в коде |
|---|---|---|---|
| 1 | Анализ писем (`Core` vs `Agent`) | В ряде описаний анализ писем отнесён к Python `agent` | Классификация писем (`urgency`, `requires_confirmation`, `suggested_action`, `scamSigns`) выполняется в **Go Core** (`go-gateway/ollama.go`, `app.Analyzer`). Python `agent` (`POST /draft/scoped`) отвечает за извлечение встреч, генерацию черновика и его проверку (`check_draft`) |
| 2 | Устаревшие упоминания LangGraph/MCP в `agent` | В докстринге `agent/graph.py` указано «LangGraph-граф»; `agent/requirements.txt` содержит `mcp==1.30.0` | `LangGraph`/`LangChain` удалены, используется прямой цикл на `ollama==0.6.3` (`local_chat.py`). В `POST /draft/scoped` принудительно передаётся `use_calendar=False` — `agent` не обращается к MCP; `mcp` остался для legacy-пути в `agent/meeting.py` |
| 3 | Backend `calendar-mcp` | `docs/OPERATIONS.md` описывает поддержку `CALENDAR_BACKEND=google` | В `calendar-mcp/main.go:71-79` процесс завершается через `log.Fatal`, если бэкенд не `*SQLiteCalendar` («only isolated sqlite backend is permitted for multi-owner calendar-mcp runtime»). Также в `calendar-mcp/tools.go:40` версия MCP-сервера указана как `v0.3.4` |
| 4 | Метод эндпоинта свободных слотов | `docs/RELEASE_V0.5.0.md` (п. 5) указывает `POST /api/calendar/free-slots` | В `go-gateway/api.go:81` зарегистрирован **`GET /api/calendar/free-slots`** |
| 5 | Диапазон `sync.default_interval_seconds` | `docs/RELEASE_V0.5.0.md` (п. 2) указывает 60..3600 с | Серверная валидация в `go-gateway/settings.go:178` допускает **30..86400 с** |
| 6 | Устаревшие сведения `docs/OPERATIONS.md` | Упоминания `Core v0.3.2` и «Calendar в этом статусе заблокирован со стороны Core» | В `go-gateway/operations.go:133-138` и `main.go:162-186` Calendar проверяется по `/readyz`, если заданы `CALENDAR_URL`/`CALENDAR_API_KEY`; scoped IMAP/SMTP включаются через `MAIL_SYNC_ENABLED=1` / `MAIL_SEND_ENABLED=1` |
| 7 | Таймаут `go test -race` в CI | `REVIEW_V0.5.0.md` отмечает, что race в `go-gateway` занял 618 с (> 10 мин) и в `ops/verify_durable.py` добавлен `-timeout=30m` | В `.github/workflows/checks.yml:20` по-прежнему указано `go test -race -count=1 ./...` без `-timeout=30m` — риск таймаута в GitHub Actions |
| 8 | Legacy-код в `go-gateway/agent.go` | `POST /draft/scoped` — единственный endpoint в `agent/server.py` | В `go-gateway/agent.go:65` сохраняется неиспользуемая legacy-функция `requestDraft` на `/draft` |
| 9 | Неполная EN-локализация стартовых экранов | Заявлена поддержка RU/EN | `app/lib/screens/login_screen.dart` и `_OfflineSessionScreen` в `app/lib/main.dart` содержат захардкоженные русские строки (отмечено также в `REVIEW_V0.5.0.md`, `R50-L4`) |

---

## 6. Реестр открытых проблем и рисков

Синхронизировано с `docs/REVIEW_V0.5.0.md`, `docs/RELEASE_V0.5.0.md`, `docs/ACCEPTANCE_CRITERIA.md` и `docs/SECURITY_AUDIT.md`.

### P1 — Блокируют промышленное развёртывание и работу с реальной почтой

1. **`R50-L1` — Безопасное восстановление и защита первичной регистрации на общем хосте:**
   - Пока владелец не создан, локальный процесс на том же ПК, знающий `OWNER_LOGIN`, может опередить регистрацию; прерывание до создания владельца оставляет непустые каталоги и блокирует повторный старт.
   - Требуется одноразовый локальный код (bootstrap token) и безопасное возобновление без ручной очистки БД.
2. **`R50-L2` / `R33-R03` — Защищённое хранение нативных токенов и локальных черновиков + HTTPS/TLS:**
   - `main.dart` и `draft_store.dart` используют `SharedPreferences` без OS Keychain / Android Keystore / Windows DPAPI.
   - Локальный purge не охватывает другие устройства и legacy-записи без `account_id`; ключ `(baseUrl, login)` не различает переустановки с теми же координатами (нужен `instance_id`).
   - Отсутствует HTTPS/TLS termination (и защищённые HttpOnly/SameSite cookie + CSRF для Web либо согласованная TLS-модель).
3. **`R33-R04` — ACL и ротация `MAIL_CREDENTIALS_KEY`:**
   - Нет проверки/настройки ОС-ACL на `.env`, БД и резервные копии (особенно на Windows).
   - В `go-gateway/secrets.go` захардкожен `secretKeyVersion = 1` — нет механизма ротации ключа и перешифрования `account_secrets` без простоя/потери данных.

### P2 — Корректность, восстановление и зрелость клиента

4. **`R50-L3` / `R40-R02` — Сверка неопределённых операций Calendar и надёжность SMTP/`send_unknown`:**
   - Для `calendar_status='unknown'` (и `message_calendar_links.status='unknown'`) нет полноценного API/UI сверки по внешнему ID; `purgeAccount` корректно блокирует удаление, но пользователю нужен явный инструмент разрешения.
   - При `send_unknown` требуется интеграция сверки с реальной папкой «Отправленные» там, где провайдер это поддерживает, и минимизация риска ошибочной повторной отправки.
   - Политика архивирования старых DLQ-записей и приватных payload/result.
5. **`R50-L4` — Пагинация почты, серверные счётчики, полнота UX:**
   - `emails_screen.dart` загружает ограниченную первую страницу, счётчики категорий и бейджа «Ждут решения» считаются по загруженной выборке, а не на сервере.
   - Доработать полную локализацию RU/EN (`login_screen.dart`, `_OfflineSessionScreen`), редактирование многодневных встреч, клавиатурную навигацию, сценарные тесты доставки уведомлений.
6. **`R50-L5` — Стабильный ID сессии/устройства и устойчивость БД:**
   - `handleListSessions` / `handleRevokeSessionByID` опираются на SQLite `rowid` (случайный int64, но не отдельный стабильный столбец/идентификатор устройства с миграцией).
   - Не проверены: `SQLITE_FULL`/`ENOSPC` (`R40-R04`), политика импорта прочитанных писем / UNSEEN (`R33-R01`), извлечение вложений (`R35-R02`), криптографическая проверка SPF/DKIM/DMARC (`R33-R08`).
7. **Реальные испытания почтовых провайдеров и Android:**
   - Живые IMAP/SMTP/Gmail/Google Calendar аккаунты (на выделенных тестовых ящиках) не испытывались (`AC04`, `AC12`, `AC15`).
   - Физическое Android-устройство, экранная клавиатура, фон, отказ в разрешениях уведомлений и release-подпись не тестировались (`AC13`, `AC18`).

### Дополнительные незавершённые контуры (вне v0.5.0)

- **Telegram-адаптер и локальный прокси (`AC14`):** не реализованы (требуется изолированный адаптер с собственным хранилищем `bindings + inbox + delivery`, явным прокси без обхода, `retry_after`, защитой от групповых/чужих чатов и тестами под `-race`).
- **Регламентный eval модели (`AC08`):** не проведены 3 прогона `evals/cases.json` с фиксированной моделью и проверкой критических правил.
- **Нагрузочное тестирование (`AC16`):** не проведён 30-минутный профиль (20 сессий, 10 RPS, p95 <= 500 мс, 5xx < 1%).
- **Суточный soak-тест (`AC17`):** не проведён 24-часовой прогон на целевом узле с поочерёдным отключением зависимостей и мониторингом.
- **Промышленная готовность (`AC18`):** не проверены автозапуск после перезагрузки, RPO <= 15 мин / RTO <= 60 мин, откат и CI-таймаут race.

---

## 7. Правила работы, принятые к исполнению

1. Не изменять ветки `master` и `feature/v0.5.0-user-flow-settings`; всю дальнейшую разработку вести в новой ветке от `review/v0.5.0` (`becc3a0`).
2. Не выполнять `merge` и `push` без отдельного разрешения пользователя.
3. Не удалять и не переписывать существующие миграции Core (`v1`–`v9`) и Calendar (`v1`–`v2`); новые изменения схемы оформлять только следующей транзакционной миграцией (`v10+` / `v3+`).
4. Не трогать рабочие БД в `go-gateway/`, `calendar-mcp/` и `.local/default/`; для всех проверок использовать изолированные временные БД и каталоги.
5. Не ослаблять и не отключать существующие механизмы безопасности, изоляции владельцев, `preview_token`, `AISec-Service-V1`, `extra="forbid"`, SSRF-защиту и `require_send_confirmation`.
6. Не заменять рабочие реализации заглушками и не переписывать архитектуру с нуля.
7. Перед правками изучать контракты всех связанных компонентов (Core ↔ Calendar MCP ↔ Agent ↔ Flutter), после правок запускать соответствующие тесты и не заявлять `PASS` без фактического выполнения проверки.

---

## 8. Рекомендуемый план продолжения разработки

Вся работа ведётся поэтапно от контрольной точки `review/v0.5.0` (`becc3a0`), с созданием выделенной feature-ветки на каждый релизный срез (например, `feature/v0.6.0-security-hardening`).

### Этап A — Закрытие P1-блокеров безопасности (`v0.6.0`)
1. **Защита первичной регистрации (`R50-L1`):** одноразовый локальный bootstrap-код (печатается CLI/сохраняется с ограниченным ACL, однократное использование, TTL), безопасное возобновление прерванной регистрации без очистки БД.
2. **Защищённое клиентское хранилище и идентификатор экземпляра (`R50-L2`):**
   - Выдать серверный `instance_id` в `/api/setup/status` и `/api/me`, включить его в ключи `DraftStore` и Outbox-курсора.
   - Перевести нативное хранение Bearer-токена и локальных черновиков с открытого `SharedPreferences` на защищённое хранилище ОС (Keystore / DPAPI / Keychain) + политика очистки устаревших записей.
3. **Ротация `MAIL_CREDENTIALS_KEY` и ACL (`R33-R04`):**
   - Поддержка нескольких версий ключей (`key_version` в `account_secrets`, `MAIL_CREDENTIALS_KEY` + `MAIL_CREDENTIALS_KEY_PREVIOUS` или keyring) и CLI-команда транзакционного перешифрования (`rotate-credentials-key`) с тестами отката.
   - Проверки и установка минимальных ОС-ACL (вкл. Windows) для `.env`, каталогов данных и резервных копий в `ops/manage.py` и `ops/snapshot.py`.
4. **HTTPS/TLS-контур (`R33-R03`):**
   - Документированный и воспроизводимый reverse-proxy / TLS-вход для Compose и нативного режима, корректная обработка `Host`/заголовков доверенного прокси, сохранение запрета удалённого HTTP в клиенте.
5. **Исправление CI-таймаута:** добавить `-timeout=30m` к `go test -race` в `.github/workflows/checks.yml`.

### Этап B — Сверка внешних эффектов, пагинация и зрелость UX (`v0.6.x`)
1. **Сверка `calendar_status='unknown'` (`R50-L3`):** серверный API + UI сверки неопределённых записей календаря по `external_id`/поиску в Calendar MCP, снятие блокировки `purgeAccount` после подтверждённого разрешения.
2. **Пагинация почты и серверные счётчики (`R50-L4`):** cursor/offset-пагинация в `GET /api/emails`, серверный подсчёт счётчиков категорий и «Ждут решения», полная локализация `login_screen.dart` и `_OfflineSessionScreen`.
3. **Стабильный идентификатор сессий (`R50-L5`):** миграция Core `v10` со стабильным `session_id` (UUID/случайный идентификатор вместо зависимости от SQLite `rowid`), синхронизация документации (`docs/OPERATIONS.md`, `docs/ARCHITECTURE_CURRENT.md`).

### Этап C — Реальные интеграции, Telegram и приёмка пилота (`v0.7.0`)
1. **Изолированный Telegram-адаптер + локальный прокси (`AC14`):** отдельный процесс/модуль на закрытом API Core, собственное хранилище `bindings + inbox + delivery`, явный прокси без прямого fallback, `retry_after`, запрет групп/чужих чатов, тесты под `-race`.
2. **Испытания реальных почтовых провайдеров и Android (`AC04`, `AC12`, `AC13`, `AC15`):** выделенные тестовые ящики IMAP/SMTP, политика UNSEEN/backfill, проверка физического Android-устройства.
3. **Регламентная приёмка (`AC08`, `AC16`, `AC17`, `AC18`):** 3 прогона `evals/cases.json`, 30-минутная нагрузка, 24-часовой soak-тест, замеры RPO/RTO и проверка автозапуска.


## Продолжение v0.5.1

Рабочая ветка `feature/v0.5.1-security-reliability`, родитель `becc3a08e264f42fd82b0a090984763a5ab65078`. Исходный отчёт выше сохранён как историческая инвентаризация. Core schema v10, Calendar schema v2. Новый выпуск меняет контур безопасности регистрации, сессий, клиентского хранения и ревизий настроек. Смотрите [RELEASE_V0.5.1.md](RELEASE_V0.5.1.md) для фактических результатов, ограничений и следующего этапа. Рабочие БД и внешние интеграции не использовались для тестирования.

Итог проверки v0.5.1 — ACCEPTED WITH LIMITATIONS. Общий комплект тестов и отдельный полный Go race (Core 603,256 с, Calendar 3,732 с) завершились с кодом 0. Edge восстановил локальную правку после reload и повторного входа. Детали и оставшиеся риски в RELEASE_V0.5.1.md.


## Продолжение v0.5.2

Ветка `feature/v0.5.2-infrastructure-security` (`da4600b05bb8169e7b6262955d7d2311b52cefe9`) создана от `2e44db4e0eadc9ced7d5e001044dcac8e22b05ed`. Core schema v10 сохранена, Calendar v2. Введены опциональный TLS contour, cookie-сессии, versioned mail keyring, транзакционная ротация и защищённые снимки.

Независимая техническая приёмка выполнена в ветке `review/v0.5.2` (см. [REVIEW_V0.5.2.md](REVIEW_V0.5.2.md)). Итоговый вердикт: **`ACCEPTED WITH LIMITATIONS`**. Обнаружено и исправлено 7 дефектов (`R52-01`–`R52-07`), включая воспроизведённую и устранённую первопричину сброса TLS `WinError 10054` (непрочитанное тело запроса при раннем `403` с `Connection: close`, после исправления 0/50 сбросов на TLS 1.2 и 0/50 на TLS 1.3), усиление границ `runTLSProxy` (нормализация путей `/api/setup/*`, заголовки безопасности, graceful shutdown), исправление cookie при `GET /api/setup/status` и `DELETE /api/sessions/{current}`, межпроцессную ОС-блокировку `<db>.lock` при ротации/бэкапе, валидацию дублей keyring, атомарное восстановление `protected_backup.py` с перезаписью путей `instance.env` и совместимость Windows ACL с PowerShell 5.1. Подтверждены 205 автотестов, Linux Go `-race` (0 гонок), реальный Microsoft Edge по HTTPS (`ignore_https_errors=False`, SPKI-доверие), Docker Compose HTTPS на финальном дереве, `govulncheck`/`pip-audit` (0 уязвимостей) и запуск восстановленного экземпляра Core по TLS. Остаточные ограничения: физический Android, целевой Linux-узел, реальные почтовые/календарные провайдеры, Telegram, `AC08` и `AC16–AC18`.
