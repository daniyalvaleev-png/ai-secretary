# AI Secretary v0.3.4 — изоляция календаря, межсервисная авторизация, события владельца и усиление сессий

## 1. Исходная база и статус выпуска

- **Исходный проверенный коммит:** `4efa28f7bc09024be4076905ffb0e90a966cf42d` (ветка `review/v0.3.3`, итог независимой приёмки: `ACCEPTED WITH LIMITATIONS`).
- **Рабочая ветка:** `feature/v0.3.4-calendar-isolation`.
- **Схемы SQLite:** Core `v6 → v7`, Calendar MCP `v1 → v2`.
- **Границы выпуска:** реализованы изолированный календарный контур, подписанный межсервисный контракт `Core → Calendar MCP`, owner-scoped volatile-события приложения с интерфейсами будущего outbox, фактическое применение IANA `timezone` и `language`, а также серверное и клиентское усиление сессий (включая обработку риска `R33-R02`).
- **Не входит в выпуск:** долговечные очереди и персистентный outbox (отложены до v0.4.0), Telegram-адаптер, новый дизайн Flutter, подключение реальных внешних почтовых серверов и Google Calendar.
- **Промышленная готовность:** **не готов к production**. Этап изоляции не считается полностью завершённым до комплексной приёмки v0.3.5; внешняя почта, внешние календари и Telegram остаются выключенными по умолчанию.

## 2. Реализованная функциональность

### 2.1. Calendar MCP (`calendar-mcp`)

- Сохранена отдельная служба Go с собственной SQLite (`calendar.db`).
- Все операции строго изолированы по `owner_id` (`WHERE owner_id = ?`, `owner_id > 0`).
- Реализованы 9 owner-scoped MCP-инструментов:
  - `now` — текущее время и метки дней в IANA-поясе и языке владельца;
  - `list_events` — выборка пересечений за `[from, to)`;
  - `get_event` — чтение одного события владельца (404 / `not_found` для чужих ID);
  - `search_events` — поиск по названию и описанию в границах владельца и опционального периода;
  - `check_conflicts` — проверка пересечений с занятыми (`free=0`) событиями с поддержкой `exclude_event_id`;
  - `find_free_slots` — расчёт свободных интервалов с учётом часового пояса и DST-дней (23/25 часов);
  - `create_event` — транзакционное создание с проверкой конфликтов (`reject_on_conflict`), идемпотентностью (`idempotency_key`) и уникальностью `external_id` в пределах владельца (совпадающие `external_id` допустимы у разных владельцев);
  - `update_event` — транзакционное изменение с оптимистичной ревизией (`expected_revision`) и проверкой конфликтов;
  - `delete_event` — удаление события текущего владельца.
- Серверная валидация дат, времени и часовых поясов (`timeparse.go`):
  - отклонение `Local` и неизвестных IANA-зон;
  - явное обнаружение и отклонение **несуществующего локального времени** при переходе на летнее время (`nonexistent_local_time`, например `2026-03-08 02:30` в `America/New_York`);
  - явное обнаружение и отклонение **неоднозначного локального времени** при переходе на зимнее время (`ambiguous_local_time`, например `2026-11-01 01:30` в `America/New_York`) с принятием однозначного RFC3339 со смещением (`-04:00` / `-05:00`);
  - корректная обработка событий с переходом через полночь (например `23:30 → 01:00`).
- Сохранение исторических данных (`adopt_legacy.go`):
  - исторические события с `owner_id IS NULL` никогда не выдаются и не изменяются через owner-scoped операции и не назначаются первому пользователю автоматически;
  - добавлен операторский CLI `calendar-mcp adopt-legacy <calendar.db> <manifest.json>`, требующий явного `confirm: true`, `owner_id > 0`, `evidence` и списка `event_ids`. Оригинальная строка с `owner_id IS NULL` сохраняется нетронутой, создаётся связанная scoped-копия с записью в `calendar_legacy_adoptions`; повтор идемпотентен, переназначение другому владельцу запрещено.

### 2.2. Межсервисная авторизация `Core → Calendar MCP`

- Статический `Bearer <CALENDAR_API_KEY>` на `/mcp` отклонён (401).
- Введена подписанная схема `Authorization: AISec-Service-V1 <base64url(claims)>.<hex(HMAC-SHA256)>`:
  - `v`: версия протокола (`1`);
  - `iss`: идентификатор вызывающего сервиса (`core`; для `agent` политика жёстко ограничивает потолок полномочий только `calendar:read`, при этом `agent` в нативном и Compose-контуре вообще не получает `CALENDAR_API_KEY`, `CALENDAR_URL` и маршрута в сеть `calendar_internal`);
  - `sub`: доверенный `owner_id` из проверенной серверной сессии Core;
  - `scopes`: минимальные права на операцию (`calendar:read`, `calendar:write`, `calendar:delete`);
  - `iat` / `exp`: короткий срок жизни (≤ 120 с, допуск расхождения часов ≤ 30 с);
  - `jti`: одноразовый 128-битный nonce на каждый HTTP-запрос, сохраняемый в `calendar_service_nonces` (SQLite) — повторный запрос отклоняется с 401 даже после перезапуска сервиса;
  - `method`, `path`, `body_sha256`: криптографическая привязка подписи к HTTP-методу, пути и точному телу запроса;
  - `tz`, `lang`, `sid`: доверенный IANA-пояс, язык и ссылка на сессию владельца.
- Запрещена подмена `owner_id` от клиента: query `?owner_id=`, заголовок `X-Owner-ID` и аргумент `owner_id` в JSON-RPC-вызовах MCP отклоняются с `400 Bad Request`; в Core API неизвестные JSON-поля (включая `owner_id`) отклоняются с `400`, а query/header игнорируются.
- В Calendar MCP не передаются `MAIL_CREDENTIALS_KEY`, пароли IMAP/SMTP и `AGENT_API_KEY`.
- В `compose.yaml` добавлена отдельная внутренняя сеть `calendar_internal` только между `core` и `calendar`; контейнер `agent` не имеет сетевого доступа к `calendar`.

### 2.3. Интеграция календаря с Core (`go-gateway`)

- Реализованы owner-scoped маршруты (все защищены `requireSession`, мутирующие защищены `sessionOperationContext`):
  - `GET /api/calendar`, `GET /api/calendar/events` (период `from`/`to`, поиск `q`, опциональный `timezone`);
  - `GET /api/calendar/events/{id}`;
  - `POST /api/calendar/events` (с `allow_conflicts` по умолчанию `false`, `idempotency_key` / заголовком `Idempotency-Key`, `external_id`);
  - `PATCH` / `PUT /api/calendar/events/{id}` (с `expected_revision` и проверкой конфликтов);
  - `DELETE /api/calendar/events/{id}`;
  - `POST /api/calendar/conflicts`;
  - `GET /api/calendar/free-slots`;
  - `POST /api/emails/{id}/calendar` — привязка события к исходному письму с проверкой принадлежности письма владельцу (`withMessage` → 404 на чужое письмо), атомарной фиксацией `message_calendar_links` до сетевого вызова, защитой от повторного создания (409 `already_in_calendar` / `calendar_operation_pending`), обработкой конфликтов времени (409 `calendar_conflict` со списком пересечений) и безопасным состоянием `unknown` при неопределённом исходе записи или восстановлении после рестарта (`recoverScopedMail`).
- При недоступности Calendar MCP Core возвращает `503` с безопасным диагностическим кодом (`calendar_unavailable` / `calendar_auth_failed` / `calendar_outcome_unknown`) без утечки ключей, URL и трассировок; почтовые маршруты продолжают работать.
- `/api/status` проверяет реальный `/readyz` сервиса Calendar MCP и публикует фактический статус `calendar` (`ok` / `unavailable` / `blocked`) и `events` (`volatile` / `disabled`).

### 2.4. Фактическое применение пользовательских настроек

- **IANA `timezone`:** применяется в календарном контуре (форматирование, границы дней, DST-валидация, свободные окна) и передаётся из Core в Agent (`/draft/scoped`) вместе с явным `reference_time` (RFC3339 со смещением, вычисленным по встроенной `time/tzdata` Go) для точного вычисления «сегодня»/«завтра» на границе полуночи.
- **`language` (`ru` / `en`):** применяется в Calendar MCP (названия дней недели), в Core (тексты календарных заметок, конфликтов, диагностических ошибок и уведомлений событий) и в Agent (таблица дат, распознавание относительных дат `today`/`tomorrow`/дней недели, системный промпт и проверка языка черновика).
- **Остальные настройки** (`notifications`, `quiet_hours`, `reply_tone`, `signature`, `channels`) по-прежнему сохраняются и валидируются в БД, но не объявляются полностью применёнными в этом выпуске.

### 2.5. Изоляция событий приложения и подготовка к outbox

- Глобальный `EventHub` исключён из HTTP-маршрутов. Реализован `ScopedEventHub` (`go-gateway/scoped_events.go`) с независимым потоком и курсором на каждого `owner_id`.
- Перед публикацией выполняется проверка принадлежности ресурса (`DefaultResourceOwnerVerifier` проверяет `messages.owner_id` / `mail_accounts.owner_id` в Core SQLite).
- Версионируемый минимальный контракт `ScopedEvent`: `event_id` (стабильный уникальный идентификатор), `id` (локальный курсор владельца), `schema_version: 1`, `type`, `account_id`, `aggregate_type`, `aggregate_id`, `uid`, `revision`, `status`, `occurred_at`, `correlation_id`, `text` (только короткая безопасная метка без тела письма, приватных описаний календаря и секретов), `important`, `durable: false`.
- Заголовок ответа `X-Events-Durability: volatile-memory` и поле `"durable": false` явно фиксируют, что текущая живая лента работает в памяти и **не является долговечной или персистентной**.
- События полностью независимы от Telegram.
- Подготовлены интерфейсы `OutboxWriter` и `OutboxReader` для долговечной транзакционной очереди в v0.4.0; сама долговечная публикация/доставка сохранена отключённой (`app.Outbox == nil`).
- Активная long-poll подписка `GET /api/events?after=N` немедленно завершается с `401 Unauthorized` при отзыве сессии (`POST /api/logout`, `POST /api/logout-all`, `setPassword`).

### 2.6. Сессии, авторизация и устойчивость Flutter (`R33-R02`)

- **Core (`go-gateway/auth.go`):**
  - добавлено поле `auth_version` в `users` и `sessions` (миграция v7);
  - `setPassword` обновляет хэш пароля, инкрементирует `auth_version` и удаляет сессии пользователя в **одной транзакции**, немедленно отменяя активные операции и подписки через `activeSessions`;
  - добавлен маршрут `POST /api/logout-all` для транзакционного отзыва всех сессий владельца;
  - `sessionOperationContext` сочетает мгновенную отмену через `activeSessions` и периодическую проверку БД (250 мс) для межпроцессного CLI-отзыва;
  - сохранена гарантия ревью v0.3.3: ошибка SQL при `POST /api/logout` возвращает `500`, не маскируясь под `204`.
- **Flutter (`app/lib/api.dart`, `main.dart`, `live.dart`, `screens/emails_screen.dart`, `screens/email_screen.dart`):**
  - добавлены явные таймауты (`requestTimeout = 15s`, `longPollTimeout = 35s`) с отменяемым `CancelToken` (без утечек таймеров при выходе или закрытии экрана);
  - ошибки классифицируются через `ApiErrorKind` (`unauthorized`, `network`, `timeout`, `server`, `client`, `invalidResponse`);
  - при временной недоступности Core (`network`, `timeout`, `5xx`) локальная сессия **не удаляется**; показывается экран «Сервер временно недоступен» с сохранением сессии и кнопкой «Повторить подключение»;
  - `logout()` очищает локальный токен **только** после подтверждения сервера (`204`/`200` или `401`); при `500`/сетевом сбое локальная сессия сохраняется и показывается диалог «Выход не подтверждён сервером» с возможностью повторить серверный выход или явно очистить только локальное устройство;
  - исправлена ошибка `D09` в `EmailScreen._addToCalendar()`: при ошибке добавления больше не выводится ложное сообщение об успехе.

## 3. Изменения схем SQLite

### Core SQLite: v6 → v7 (`go-gateway/v7_calendar_and_sessions.go`)

- Таблица `messages`: добавлены столбцы `meeting_title`, `meeting_start`, `meeting_end`, `calendar_note`, `calendar_event_id`, `calendar_status CHECK(calendar_status IN ('','adding','created','unknown','failed'))`.
- Индекс `messages_owner_id_unique ON messages(owner_id, id)` для составного внешнего ключа.
- Таблица `message_calendar_links` (`STRICT, WITHOUT ROWID`, PK `(owner_id, message_id)`, FK на `messages(owner_id, id) ON DELETE CASCADE`) — атомарная защита от дублей и учёт статуса связи с календарным событием.
- Таблицы `users` и `sessions`: добавлен столбец `auth_version INTEGER NOT NULL DEFAULT 1 CHECK(auth_version > 0)`.

### Calendar MCP SQLite: v1 → v2 (`calendar-mcp/migrations.go`)

- Таблица `events`: добавлены столбцы `external_id`, `source`, `source_ref`, `free CHECK(free IN (0,1))`, `timezone`, `revision CHECK(revision > 0)`, `created_at`, `updated_at`.
- Частичный уникальный индекс `events_owner_external_id ON events(owner_id, external_id) WHERE owner_id IS NOT NULL AND external_id <> ''`.
- Таблица `calendar_service_nonces` (`STRICT`) и индекс `calendar_service_nonces_expires` — персистентная защита от повтора подписанных межсервисных запросов.
- Таблица `calendar_idempotency` (`STRICT, WITHOUT ROWID`) — идемпотентность создания событий по `(owner_id, idempotency_key)`.
- Таблица `calendar_legacy_adoptions` (`STRICT`) — аудит подтверждённого операторского переноса исторических событий без изменения исходных строк `owner_id IS NULL`.
- Включена прагма `foreign_keys(1)` при открытии БД календаря.

## 4. Обнаруженные и исправленные дефекты в ходе разработки

| Дефект | Где обнаружен | Исправление |
|---|---|---|
| Пустой `r.URL.Path` при канонизации подписи | `calendar-mcp/auth.go`, `go-gateway/calendar.go` | При запросе к корню `http://host:port` клиент передавал `Path=""`, сервер получал `"/"`. Введена единая нормализация `canonicalRequestPath`. |
| `work_start_hour=0` подменялся на `9` | `calendar-mcp/tools.go` | `orDefault(0, 9)` не различал отсутствие поля и полночь `00:00`, искажая расчёт 23-часового DST-дня. Поля `WorkStartHour`/`WorkEndHour` переведены на `*int`. |
| Неосвобождаемый `Timer` в `Future.timeout` и повторный `_sleep` после `stop()` | `app/lib/api.dart`, `app/lib/live.dart` | Введён `CancelToken` с явной отменой таймера ожидания при `LiveUpdates.stop()` и проверка `_running` до планирования паузы. |
| Удаление локальной сессии при временном сбое сети и маскировка ошибки logout (`R33-R02`) | `app/lib/main.dart`, `app/lib/api.dart`, `app/lib/screens/emails_screen.dart` | Разделены 401 и сетевые/5xx отказы, добавлены таймауты, экран сохранения офлайн-сессии и явный диалог неподтверждённого серверного logout. |
| Ложное сообщение успеха при ошибке добавления в календарь (`D09`) | `app/lib/screens/email_screen.dart` | `_run` возвращает `bool`, уведомление об успехе показывается только при подтверждённом ответе сервера. |
| Отсутствие `tzdata` в Windows Python venv | `agent/meeting.py`, `go-gateway/agent.go` | Core вычисляет `reference_time` через встроенную Go `time/tzdata` и передаёт вместе с IANA `timezone`; Agent валидирует IANA-имя и корректно использует `ZoneInfo` при наличии системного tzdata (Linux/Docker) и `reference_time` на Windows. |

## 5. Перечень изменённых и добавленных файлов

- **Calendar MCP:** `calendar-mcp/migrations.go`, `calendar-mcp/adopt_legacy.go` (новый), `calendar-mcp/auth.go` (новый), `calendar-mcp/timeparse.go` (новый), `calendar-mcp/calendar.go`, `calendar-mcp/sqlite_calendar.go`, `calendar-mcp/tools.go`, `calendar-mcp/main.go`, `calendar-mcp/mcp_test.go`, `calendar-mcp/migrations_test.go`, `calendar-mcp/isolation_test.go` (новый).
- **Core (`go-gateway`):** `go-gateway/v7_calendar_and_sessions.go` (новый), `go-gateway/migrations.go`, `go-gateway/v4_mail.go`, `go-gateway/mail_repository.go`, `go-gateway/calendar.go`, `go-gateway/calendar_api.go` (новый), `go-gateway/scoped_events.go` (новый), `go-gateway/auth.go`, `go-gateway/actions.go`, `go-gateway/agent.go`, `go-gateway/api.go`, `go-gateway/api_actions.go`, `go-gateway/main.go`, `go-gateway/operations.go`, `go-gateway/migrations_test.go`, `go-gateway/calendar_events_sessions_test.go` (новый).
- **Agent:** `agent/meeting.py`, `agent/graph.py`, `agent/server.py`, `agent/test_timezone_language.py` (новый).
- **Flutter:** `app/lib/api.dart`, `app/lib/live.dart`, `app/lib/main.dart`, `app/lib/screens/email_screen.dart`, `app/lib/screens/emails_screen.dart`, `app/test/app_test.dart`.
- **Инфраструктура и документация:** `compose.yaml`, `ops/manage.py`, `ops/smoke.py`, `ops/compose_smoke.py`, `README.md`, `docs/RELEASE_V0.3.4.md` (новый).

## 6. Фактические результаты проверок и тестов

Всего пройдено **115 автоматических тестов** (все 96 тестов v0.3.3 сохранены без регрессий + 19 новых тестов v0.3.4):
- `go-gateway`: **67** (подтверждено `go test -list ^Test ./...`)
- `calendar-mcp`: **14** (подтверждено `go test -list ^Test ./...`)
- `agent`: **18** (`unittest`, подтверждено на Windows и в Linux-контейнере с `tzdata`)
- `ops`: **2** (`test_snapshot.py`)
- `app` (Flutter): **14** (widget и unit тесты)

| Проверка | Статус | Фактический результат |
|---|---|---|
| `./secretary.ps1 doctor` | PASS | Python 3.13.0, Go, Flutter, Docker, Ollama найдены; Docker Engine `29.9.1` доступен. |
| `./secretary.ps1 test` | PASS | 115/115: `go-gateway` 35.339 с, `calendar-mcp` 0.732 с, `go vet ./...` без замечаний, `pip check` OK, `agent` 18/18, `ops` 2/2, `flutter analyze` 0 замечаний, Flutter tests 14/14. |
| `go test -race -count=1 ./...` (Linux `golang:1.27.4-bookworm`) | PASS | `calendar-mcp` 3.034 с, `go-gateway` 445.062 с; race reports отсутствуют, exit 0. |
| `agent` unittest в Linux-контейнере (с системным `tzdata`) | PASS | 18/18, включая проверки DST gap/fold через `zoneinfo.ZoneInfo`. |
| `govulncheck ./...` (`go-gateway`, `calendar-mcp`) | PASS | Уязвимостей не обнаружено (exit 0 в обоих модулях). |
| `pip_audit --path .local/venv/Lib/site-packages` | **FAIL (открытый риск R33-R09)** | `orjson 3.13.0`: 4 известные уязвимости (`PYSEC-2026-4403`, `4404`, `4405`, `4406`), исправленных версий сканер не указал; `pip index versions orjson` подтвердил, что `3.13.0` — последняя доступная версия на PyPI. |
| `./secretary.ps1 build-web` | PASS | Сборка Flutter Web в `.local/web` за 53.4 с. |
| Windows native + Edge browser smoke (`ops/smoke.py --browser --evidence .local/evidence-v034`) | PASS | Реальный вызов Agent с локальной Ollama, подписанный обмен Core ↔ Calendar MCP, CRUD календаря, конфликт 409, DST gap 400, связь письма с календарём и защита от дубля 409, volatile events (`schema_version=1, durable=false`), мультиаккаунт, SSRF-блок, настройки (`Asia/Almaty`), Edge (вход, список, карточка, signed preview, отмена), сохранность после `stop`/`start`. |
| Docker Compose smoke с локальной Ollama (`ops/compose_smoke.py --prefix aisec-v034 --with-ollama`) | PASS | Собраны `core`, `agent`, `calendar`, все `healthy`, изолированная сеть `calendar_internal`, историческая запись `owner_id IS NULL` не утекла в `/api/calendar` и осталась нетронутой, черновик через хостовую Ollama, сохранность после `down`/`up`, online snapshots `integrity_check ok`. |
| Миграции на отдельных восстановленных копиях (`migrate-db` × 2 + `adopt-legacy` × 2) | PASS | Копии сняты через read-only SQLite Backup API в `.local/v034-migration-check`; Core v6→v7 (`legacy_emails=32`, `legacy_receipts=38`, `users=1`, `sessions=7`), Calendar v1→v2 (`unassigned_events=3`), `integrity_check=ok`, `foreign_key_check=[]`; `adopt-legacy` создал 1 scoped-копию, сохранив все 3 оригинала `owner_id IS NULL`; SHA-256 исходных файлов не изменился. |

## 7. Статусы дефектов D01–D33

| ID | Статус в v0.3.4 |
|---|---|
| D01 | Существенно закрыт для Core, почты, настроек, Calendar MCP и volatile-событий. Полная сквозная приёмка и будущий Telegram-адаптер остаются на v0.3.5 / этап 4. |
| D02 | Закрыт для IMAP-модели и синтетического транспорта. Gmail OAuth и живые ящики остаются открытыми. |
| D03 | Частично: серверные API аккаунтов, настроек и календаря готовы; UI мастера подключения и настроек — этап 3. |
| D04 | Частично: scoped поиск и фильтры работают; курсорная пагинация и облегчённый DTO списка открыты. |
| D05 | Частично: ручной черновик из `pending` работает в API; кнопка в UI открыта. |
| D06 | Частично: транзакционная запись до ИИ и восстановление анализа есть; долговечная очередь заданий — v0.4.0. |
| D07 | Частично: сохранение до preview и защита при конфликте ревизий есть; защита при уходе с экрана и перезапуске клиента открыты. |
| D08 | Закрыт для Core/Flutter preview и send. Telegram-привязки отложены вместе с адаптером. |
| D09 | Закрыт для Core и `EmailScreen._addToCalendar`: ошибка больше не маскируется ложным успехом; возвращаются актуальный объект и код ошибки. |
| D10 | Существенно закрыт на синтетике: проверка конфликтов по умолчанию блокирует запись (`409` со списком пересечений), требует явного подтверждения (`allow_conflicts: true`), сохраняется `availability_unknown` при сбое календаря. Живые внешние провайдеры не тестировались. |
| D11 | Закрыт для клиентского HTTP-слоя: явные таймауты, отменяемый `CancelToken`, различение 401/сети/таймаута/5xx, сохранение локальной сессии при недоступности Core. |
| D12 | Частично: атомарное сохранение писем/receipt и транзакционное создание/связь событий календаря реализованы; долговечный outbox — v0.4.0. |
| D13 | Частично: `send_unknown` и `calendar_status='unknown'` с восстановлением после рестарта защищают от слепых повторов; сверка с внешними провайдерами открыта. |
| D14 | Частично: per-account координация, отмена операций и таймауты есть; ограниченные воркеры с lease — v0.4.0. |
| D15 | Частично: глобальная лента заменена owner-scoped `ScopedEventHub` с версионируемым контрактом, проверкой владения и отзывом подписок; долговечный персистентный outbox — v0.4.0. |
| D16 | Частично: `/livez`, `/readyz`, `/api/status` (включая реальный статус Calendar MCP и `events=volatile`); метрики и алертинг — этап 5. |
| D17 | Открыт (Telegram выключен до выделения отдельного адаптера). |
| D18 | Открыт для боевого Telegram-адаптера (Telegram выключен; отклонение групп сохранено). |
| D19 | Открыт (HTTPS-вход и безопасное хранилище сессий вне `SharedPreferences` — этап 5 / следующий этап). |
| D20 | Частично: AES-256-GCM, раздельные ключи сервисов и отсутствие секретов почты в Calendar/Agent; ACL, ротация и внешнее хранилище ключей открыты. |
| D21 | Частично: безопасные диагностические коды ошибок для почты и календаря, минимальный payload событий без тела писем и секретов; полный сквозной аудит PII/уведомлений остаётся. |
| D22 | Закрыт для `Core → Calendar MCP`: подписанные короткоживущие токены `AISec-Service-V1`, минимальные scopes (`read`/`write`/`delete`), replay-защита по nonce, отдельный сетевой сегмент `calendar_internal`, отсутствие доступа Agent к Calendar MCP. |
| D23 | Частично: безопасная рекомендация при suspicious в sync сохранена; регламентные eval модели не запускались. |
| D24 | Частично: проблемные черновики не получают `draft_ready`; хранение истории замечаний и версий черновиков открыто. |
| D25 | Существенно закрыт: транзакционная смена пароля с `auth_version`, `POST /api/logout-all`, мгновенное прерывание активных подписок, обработка сбоя серверного logout в Core и Flutter. Доверенная цепочка прокси-IP для rate-limit остаётся на этап 5. |
| D26 | Частично: `InternalDate` и `BodyErr` сохранены; глубокий MIME, `Reply-To`/`In-Reply-To` и импорт прочитанных (`R33-R01`) открыты. |
| D27 | Существенно закрыт: IANA `timezone` и `language` реально применяются в Calendar MCP, Core и Agent, проверены переходы через полночь и DST (gaps/folds), добавлен статус `availability_unknown`. Полная локализация Flutter UI и расписание рабочих часов профиля — этап 3. |
| D28 | Открыт (release-подпись Android и checksum Gradle wrapper не изменялись). |
| D29 | Частично: границы параметров и per-account Guard сохранены; персистентные счётчики открыты. |
| D30 | Частично: 115 автоматических тестов, `-race`, `govulncheck`, `pip-audit`, миграции копий, native/Edge/Compose smoke; удалённый CI и регламентные eval не запускались. |
| D31 | Частично: обновлены `README.md` и `docs/RELEASE_V0.3.4.md`; шаблонный `app/README.md` открыт. |
| D32 | Открыт (фоновые серверные уведомления на закрытые устройства не входят в v0.3.4). |
| D33 | Закрыт для текущего контура (Telegram выключен; проверено под `go test -race`). |

## 8. Статусы критериев AC01–AC18

| Критерий | Статус в v0.3.4 | Комментарий |
|---|---|---|
| AC01 | Частично | `doctor`, 115 тестов, `vet`, `analyze`, `-race`, Web build, native/Compose smoke пройдены локально; CI и чистая установка на отдельном узле не выполнялись. |
| AC02 | Пройден (для Core v0→v7 / v6→v7 и Calendar v0→v2 / v1→v2) | Проверены копии через read-only backup, двукратный `migrate-db`, rollback-тесты, `adopt-legacy` с сохранением оригинальных исторических строк, `integrity_check=ok`, `foreign_key_check=[]`. |
| AC03 | Частично (усилен) | Двухвладельческая изоляция подтверждена для почты, аккаунтов, настроек, Calendar MCP, Core Calendar API и volatile-событий. Полная комплексная приёмка изоляции запланирована на v0.3.5; Telegram остаётся выключенным. |
| AC04 | Частично | Синтетическая мультипочта, эпохи, выбор отправителя и отмена подтверждены; живые тестовые почтовые серверы не подключались. |
| AC05 | Частично (усилен) | Подтверждены `auth_version` при смене пароля, отзыв активных соединений, сбой logout в Core/Flutter, права MCP, запрет записи для Agent, отсутствие секретов в ошибках. HTTPS-вход, cookie/Keystore-хранение сессий (`R33-R03`), ротация ключей (`R33-R04`) и `orjson` (`R33-R09`) остаются открытыми. |
| AC06 | Частично | Сохранение до ИИ и восстановление анализа есть; долговечная очередь заданий и 15-минутный прогон на 100 письмах — v0.4.0. |
| AC07 | Частично | Signed `preview_token`, конкурентная отправка 1 из 2, `send_unknown`, идемпотентность и `unknown` календарной записи подтверждены; второй канал и сверка с внешним провайдером открыты. |
| AC08 | Не проверен | Регламентные модельные eval на `evals/cases.json` не запускались. |
| AC09 | Частично | Атомарные receipt и календарные ссылки; долговечный outbox на 500 событий и восстановление после рестарта — v0.4.0. |
| AC10 | Не пройден | Требует UI-мастера подключения и пользовательского теста (этап 3). |
| AC11 | Частично (усилен) | Сохранение настроек/аккаунтов/календаря при рестарте, сохранение локальной сессии Flutter при временном обрыве связи и защита локальной правки черновика при конфликте подтверждены; UI настроек и персистентный локальный черновик при закрытии экрана открыты. |
| AC12 | Пройден на локальном SQLite и синтетических сценариях | Проверены переход через полночь в двух зонах, DST gaps/folds, отказ конфликта с подтверждением, отказ Calendar MCP без ложного успеха, защита от повтора и состояние `unknown`. Внешний Google Calendar намеренно не подключался. |
| AC13 | Частично | Web 390×760 в Edge и 14 Flutter widget tests пройдены; физический Android и полный набор клавиатурной/фоновой проверки не выполнялись. |
| AC14 | Не проверен | Telegram-адаптер не входит в v0.3.4. |
| AC15 | Частично (усилен) | Независимая работа при отказе Calendar MCP, локальная Ollama в native и Compose, синтетический отказ IMAP/AI проверены; живые внешние провайдеры не подключались. |
| AC16 | Не проверен | 30-минутное нагрузочное тестирование — этап 5. |
| AC17 | Не проверен | 24-часовой прогон и алертинг — этап 5. |
| AC18 | Не проверен | Боевой узел, HTTPS, автозапуск ОС и релизная подпись Android — этап 5. |

## 9. Статусы открытых рисков R33-R01–R33-R09

| Риск | Статус в v0.3.4 | Фактическое состояние |
|---|---|---|
| R33-R01 | Открыт | UNSEEN-политика импорта прочитанных писем не изменялась; требует решения контракта импорта до включения реальных ящиков. |
| **R33-R02** | **Закрыт в v0.3.4** | Добавлены явные HTTP-таймауты (`15s` / `35s` с `CancelToken`), различение 401 и сетевых/5xx сбоев, сохранение локальной сессии при недоступности Core и явная обработка неподтверждённого серверного logout в Flutter и Core; подтверждено 4 новыми Flutter-тестами и Go-тестами. |
| R33-R03 | Открыт | HTTPS-вход, cookie HttpOnly/Secure и Android Keystore не входили в v0.3.4; локальный режим остаётся ограниченным loopback. |
| R33-R04 | Открыт | Защита ОС/ACL, отдельный backup и CLI ротации `MAIL_CREDENTIALS_KEY` остаются обязательными до пилота. |
| R33-R05 | Открыт (с явным ограничением) | Временные очереди, `ScopedEventHub` (`durable: false`) и блокировки остаются в памяти одного процесса Core; интерфейсы `OutboxWriter`/`OutboxReader` подготовлены к v0.4.0. |
| R33-R06 | Открыт | Локальные правки черновика живут в контроллере открытого экрана Flutter (не персистируются при закрытии приложения). |
| R33-R07 | Открыт | `expected_version` в `PATCH /api/settings` остаётся опциональным для обратной совместимости; строгий режим запланирован в публичном контракте. |
| R33-R08 | Открыт | `Guard` в памяти и эвристика знакомых отправителей без криптографической аутентификации источника (SPF/DKIM/DMARC). |
| R33-R09 | Открыт (блокирует production) | `orjson 3.13.0` по-прежнему имеет 4 уязвимости (`PYSEC-2026-4403..4406`), более новой версии на PyPI нет; стек не менялся массово. Промышленное развёртывание остаётся запрещённым до устранения или подтверждённой изоляции. |

## 10. Ограничения выпуска и готовность к v0.3.5

### Ограничения
- События `/api/events` работают через volatile-буфер в памяти (`durable: false`) и не обеспечивают гарантированную доставку после перезапуска или офлайн-режима (долговечный outbox — v0.4.0).
- Реальные внешние провайдеры (IMAP/SMTP, Gmail OAuth, Google Calendar, Telegram) остаются выключенными по умолчанию и не испытывались на живых учётных записях.
- В Python-окружении Windows отсутствует необязательный пакет `tzdata`, поэтому полная проверка `zoneinfo.ZoneInfo` на стороне Agent активна в Linux/Docker-контуре; на Windows Agent опирается на проверенный `reference_time` от Core (Go `time/tzdata`) и валидацию формата IANA, а строгая серверная DST-валидация выполняется в Go Core и Calendar MCP.
- Открытые риски `R33-R01`, `R33-R03`, `R33-R04`, `R33-R05`, `R33-R06`, `R33-R07`, `R33-R08`, `R33-R09` сохраняются и исключают промышленное развёртывание.

### Готовность к v0.3.5
Выпуск **готов к переходу к комплексной верификации и приёмке этапа изоляции в v0.3.5**:
- почтовый, мультиаккаунтный, настроечный, календарный, межсервисный, событийный и сессионный контуры имеют сквозную привязку к `owner_id` и подтверждены 115 автоматическими тестами, `-race`, `govulncheck`, миграциями копий и нативным/Edge/Compose smoke;
- весь этап изоляции **не объявляется завершённым** до независимой комплексной приёмки v0.3.5 и последующей реализации долговечных очередей/outbox в v0.4.0.
