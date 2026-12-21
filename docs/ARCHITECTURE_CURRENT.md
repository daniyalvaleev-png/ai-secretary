# Как устроен ИИ-секретарь сегодня (v0.5.0)

Срез `review/v0.5.0` с исправлениями для `feature/v0.5.0-user-flow-settings` поверх проверенного `review/v0.4.0` (`6df0a2e`). Ниже показаны фактические границы доверия, контуры выполнения и схемы хранения.

```mermaid
flowchart LR
  UI["Flutter Web / Desktop / Android\n(WorkspaceShell + DraftStore + 14 Settings)"] -->|REST + Outbox cursor/ACK| Core
  subgraph Core["go-gateway (Core Go :8080, SQLite v9 WAL)"]
    API["Owner-scoped REST API\n(Auth, Setup, Mail, Calendar, Accounts, Jobs, Settings, Backup)"] --> DB[("secretary.db (v9)\ndurable_jobs / outbox / messages / accounts / sessions / user_settings")]
    Sched["Multi-User Scheduler\n(fair per-owner, auto_sync_enabled)"] --> DB
    Workers["Durable Workers\n(atomic lease + fencing + heartbeat + DLQ)"] <--> DB
  end
  Workers -->|HMAC + nonce + owner scope| Cal["calendar-mcp (Go :8095)\ninternal network only"]
  Cal --> CalDB[("calendar.db (v2)\nowner-scoped events")]
  Workers -->|"POST /draft/scoped (no secrets)"| Agent["agent (FastAPI :8090)\ndirect Ollama SDK, no orjson"]
  Agent --> Ollama["Ollama :11434 (host)"]
  Workers -.->|"opt-in SSRF-guarded"| Mail["IMAP / SMTP"]
```

## Границы доверия и микросервисы

- **`go-gateway` (Core, единый владелец бизнес-состояния и сессий):**
  - Управляет пользователями, сессиями с `device_label` и отзывом (`GET /api/sessions` и `DELETE /api/sessions/{id}`, `POST /api/security/change-password`, `POST /api/logout-all`), первичным созданием владельца (`POST /api/setup/owner` в новом локальном однопользовательском экземпляре).
  - Владеет транзакционной схемой SQLite `v9` (`PRAGMA user_version = 9`, WAL, `MaxOpenConns(1)`, `foreign_keys = ON`).
  - Выполняет фоновые операции через `durable_jobs` и `job_attempts` с атомарным захватом lease, heartbeat, fencing старых воркеров, backoff с jitter, отменой и DLQ.
  - Публикует owner-scoped события в `outbox_events` / `outbox_deliveries` в тех же транзакциях, а при чтении применяет к флагу important настройки `notifications.enabled`, `urgent_only` и `quiet_hours` в IANA часовом поясе владельца.
  - Шифрует учётные данные почтовых аккаунтов (AES-256-GCM с `MAIL_CREDENTIALS_KEY`), применяет SSRF-защиту и никогда не передаёт почтовые секреты в Agent, Calendar MCP или UI.
  - Требует подписанный `preview_token` с ограниченным сроком действия для каждой отправки письма (`require_send_confirmation` неизменяемо `true`); при неопределённом исходе (`send_unknown`) блокирует повтор до ручной сверки владельцем (`POST /api/emails/{id}/reconcile`, обязательны `resolution` и `expected_revision`).
- **`calendar-mcp` (изолированный Go-микросервис календаря, SQLite `v2`):**
  - Нативно слушает loopback. В Compose доступен из внутренней Docker-сети (`calendar_internal`, без публикации портов на хост) и принимает запросы от Core с HMAC-подписью, TTL, replay-защитой (nonce) и проверкой межсервисных scopes.
  - Изолирует все операции (`list`, `create`, `update`, `delete`, `conflicts`, `free_slots`) по доверенному `owner_id`; исторические записи без владельца не присваиваются автоматически и переводятся только операторским `adopt-legacy` с подтверждённым манифестом.
- **`agent` (Python FastAPI :8090):**
  - Не имеет БД, почтовых секретов и в Compose не имеет сетевого доступа к Calendar MCP; принимает только `POST /draft/scoped` с `extra="forbid"`, проверяет IANA timezone, нормализует язык, применяет известные значения `reply_tone` и флаг `extract_meetings`. Список тонов ограничивает Core.
  - Работает напрямую через `ollama==0.6.3` без `LangGraph`/`LangChain`/`orjson`.
- **`app` (Flutter Web / Desktop / Android):**
  - `SecretaryApp` загружает серверные `UserSettings` до монтирования `WorkspaceShell`, управляя живой темой (`light`/`dark`/`system`) и локалью (`ru`/`en`), различая `401` и сетевые сбои.
  - `WorkspaceShell` обеспечивает адаптивную навигацию (боковая панель `>= 840px` / нижняя панель `< 840px`), 5-шаговый мастер настройки `OnboardingScreen`, разделы `EmailsScreen`/`EmailScreen` (с персистентным `DraftStore`), `CalendarScreen` (CRUD + конфликты/слоты), `AccountsScreen`, `JobsScreen` (монитор Durable Jobs/Outbox) и `SettingsScreen` (14 категорий).

## Схемы данных

| Хранилище | Версия | Основные таблицы и гарантии |
|---|---|---|
| Core SQLite (`secretary.db`) | **v9** | `users`, `sessions` (+`device_label`), `user_settings` (+`display_name`, `theme_mode`, `onboarding_completed`, `automation_json`), `mail_accounts`, `messages`, `durable_jobs`, `job_attempts`, `outbox_state`, `outbox_events`, `outbox_deliveries`, `message_calendar_links`, legacy `emails`/`processed_uids` (сохранены без удаления). |
| Calendar SQLite (`calendar.db`) | **v2** | `events` (с `owner_id`, IANA timezone, revision, source/source_ref, идемпотентностью), `calendar_legacy_adoptions`, `calendar_service_nonces`, `calendar_idempotency`. |
| Клиент (`SharedPreferences`) | — | URL сервера, токен сессии только нативно (Web хранит его в памяти страницы, риск `R33-R03` остаётся), персистентные курсоры/ACK Outbox и локальные черновики `DraftStore` с ключом `(baseUrl, login, uid)` и идентификатором аккаунта в новой записи. |

[Выпуск v0.5.0](RELEASE_V0.5.0.md) · [Архитектура очередей](ARCHITECTURE_DURABLE_JOBS.md) · [Эксплуатация](OPERATIONS_QUEUE.md) · [Целевая схема](ARCHITECTURE_TARGET.md)
