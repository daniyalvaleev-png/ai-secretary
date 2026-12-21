# AI Secretary v0.4.0 — Independent Security & Architecture Review

## 1. Итоговый вердикт

**ВЕРДИКТ: `ACCEPTED WITH LIMITATIONS`** (после исправления 9 подтверждённых дефектов в ветке `review/v0.4.0`: 4 × P1 и 5 × P2; критические дефекты P0 не обнаружены).

- **Базовый проверяемый коммит (реализация Codex):** `b78b36297ea004e71a3372408b875abf19bf9119` (ветка `feature/v0.4.0-durable-jobs-outbox`, база `16405fd`).
- **Ветка независимого ревью и исправлений:** `review/v0.4.0` (`master` и `feature/v0.4.0-durable-jobs-outbox` не изменялись).
- **Схемы SQLite на финальном дереве:** Core `v8` (`durable_jobs`, `job_attempts`, `outbox_state`, `outbox_events`, `outbox_deliveries`, триггеры отмен и outbox), Calendar MCP `v2`.
- **Главный итог аудита:** базовая архитектура долговечных заданий (`durable_jobs`), fencing-токенов lease, транзакционного outbox на SQLite-триггерах, изоляции 3+ владельцев, запрета повторной отправки при неопределённом внешнем результате (`send_unknown` / `calendar_status='unknown'`) и удаления уязвимой цепочки `LangGraph/LangChain/orjson` (**закрытие `R33-R09`**) реализована качественно. Вместе с тем независимый аудит выявил **9 реальных дефектов (4 × P1, 5 × P2)** — включая отравление кэша дедупликации календарных операций и «воскрешение» удалённых событий (`R40-01`), паразитную запись `BEGIN IMMEDIATE` по 4 раза в секунду на каждый простаивающий long-poll стрим (`R40-02`), потерю exponential backoff планировщика для недоступных IMAP-серверов (`R40-03`) и 6-секундную задержку отмены работающих задач (`R40-04`). Все 9 дефектов воспроизведены, исправлены в `review/v0.4.0`, покрыты 14 новыми регрессионными/adversarial тестами и перепроверены полным прогоном `secretary.ps1 verify-durable --full` (код выхода `0` на финальном дереве).
- **Промышленное развёртывание по-прежнему ЗАПРЕЩЕНО** до закрытия оставшихся эксплуатационных рисков (`R33-R01`, `R33-R03`, `R33-R04`), реализации сверки `unknown`-операций и нагрузочных/продолжительных испытаний этапа 5.

---

## 2. Архитектурная оценка v0.4.0

### 2.1. Durable Jobs, Lease, Fencing и Конкурентное выполнение
- **Атомарность claim и fencing:** `jobQueue.claim` (`go-gateway/durable_jobs.go`) переводит задачу `pending/retrying → running` внутри `BEGIN IMMEDIATE`, генерирует криптографический `lease_token` (128 бит `crypto/rand`), инкрементирует `attempts` и вставляет строку аудита в `job_attempts`. `finish` и `verifyJobLease` проверяют `(owner_id, id, status='running', lease_token, lease_until > now, cancel_requested=0)` в той же транзакции записи доменного состояния. Старый воркер после истечения lease получает `errJobLost` и физически не может перезаписать данные (`TestReviewV040ConcurrentWorkersAtomicClaimAndStaleLeaseFence`).
- **БД-уровень per-account блокировки:** уникальный частичный индекс `durable_account_running` (`WHERE status='running' AND account_id IS NOT NULL`) в `v8_durable_work.go` математически исключает одновременное выполнение двух заданий по одному `(owner_id, account_id)`, а `durable_sync_active` исключает параллельные активные `sync` на одном аккаунте.
- **Справедливость и backpressure:** квоты `maxOwner=250` и `maxTotal=2000` проверяются атомарно внутри `enqueueTx`; при переполнении транзакция доменной команды откатывается целиком без побочных эффектов в `messages` и `outbox_events`. Выбор следующей задачи сортирует по числу текущих `running` задач владельца (`ORDER BY running_count, priority DESC, run_at, id`), поэтому один владелец, заливший очередь до предела, не может заморить остальных (`TestReviewV040QueueFloodingFairnessAcrossThreeOwners`).
- **Неопределённые внешние операции (`send`, `calendar_*`):** `unsafeOnExpiry` запрещает автоматический retry после истечения lease/аварии процесса. Для SMTP `send` (`max_attempts=1`) ошибка после вызова транспорта или `SIGKILL` во время отправки переводят задачу в `dead` и письмо в `send_unknown` без повторной отправки (`TestDurableSendNeverRetriesAfterDispatchAndExplicitCancellation`, `TestDurableCrashProcessRecoveryFencesExternalWrite`, `TestReviewV040CoreRestartMidParallelJobsAcrossThreeOwners`). Для `calendar_message` неопределённый исход переводит связку в `unknown` и блокирует повторное создание (`409`). **Гарантия доставки/внешнего эффекта честно ограничена at-least-once для идемпотентных/локальных операций и at-most-once / manual-reconcile (`unknown`) для внешних сайд-эффектов; `exactly-once` не заявляется.**

### 2.2. Transactional Outbox и Клиентский контур
- **Атомарность:** SQLite-триггеры `outbox_message_received`, `outbox_message_changed`, `outbox_account_created`, `outbox_account_changed` записывают события в `outbox_events` с монотонной per-owner нумерацией (`outbox_state.last_id`) строго внутри той же транзакции, что и бизнес-изменение; откат бизнес-транзакции гарантированно откатывает событие. Календарные события пишутся через `AppendTx` в той же транзакции `finish`.
- **Изоляция ACK и доставки:** `outbox_deliveries` ключуется по `(owner_id, event_id, consumer)` где `consumer = sha256(bearer_token)` текущей сессии, а `owner_id` берётся исключительно из аутентифицированной сессии. Пользователь B физически не может подтвердить (`POST /api/events/ack`) или прочитать (`GET /api/events/deliveries`) доставки пользователя A (`TestReviewV040OutboxIsolationCrashBetweenOfferAndAckAndPrune`).
- **Поведение при сбое между отдачей и ACK:** при обрыве до `POST /api/events/ack` повторный `GET /api/events?after=N` повторно отдаёт события (`attempts++`, до 10 попыток, далее `status='dead'` и `resync_required=true`). Во Flutter (`app/lib/live.dart`) курсор хранится раздельно по `server + login`, а после исправления `R40-09` неподтверждённый ACK также персистируется в `SharedPreferences` и гарантированно доотправляется после перезапуска без дублирования событий в UI.

### 2.3. Multi-User Scheduler и Изоляция SQLite
- Режим `MULTI_USER_ENABLED=1` снимает ограничение единственного `OWNER_LOGIN` в планировщике и `create-user`, сохраняя строгую per-owner изоляцию в таблицах, составных FK `(owner_id, account_id)` / `(owner_id, message_id)` и HTTP API.
- Проверка 3 владельцев и 10–12 аккаунтов с независимыми интервалами и 1 недоступным IMAP-сервером подтверждает, что проблемный аккаунт не блокирует остальных, а после исправления `R40-03` корректно уходит в экспоненциальный backoff (`syncBackoffSeconds`, потолок 3600 с).

### 2.4. Удаление `orjson` / LangGraph / LangChain (`R33-R09`)
- Прямой аудит `agent/local_chat.py`, `agent/graph.py`, `agent/meeting.py`, `agent/server.py`, `agent/requirements.lock.txt` и `Dockerfile.agent` подтверждает:
  - `orjson`, `langgraph`, `langchain-*` и `langsmith` **полностью удалены** из lock-файла, `.local/venv-v040` и Docker-образа `agent`;
  - граф `extract_meeting → check_calendar (disabled in scoped mode) → write_draft → check_draft → bounded retry (MAX_ATTEMPTS=3)` сохранён без деградации всех защитных правил (`FENCE_RULE`, `fence_letter`, RU+EN `MONEY`/`AGREEMENT`/`META`, `find_requisites`, DST gap/fold);
  - `pip-audit` по `.local/venv-v040` и `govulncheck` по обоим Go-модулям возвращают **0 уязвимостей**;
  - выявленный при аудите крайний случай `Message.content is None` в SDK `ollama==0.6.3` устранён (`R40-07`).

---

## 3. Реестр найденных и исправленных дефектов (`R40-01`–`R40-09`)

| ID | Критичность | Файл и расположение | Причина | Сценарий воспроизведения | Исправление | Регрессионный тест |
|---|---|---|---|---|---|---|
| **R40-01** | **P1** | `go-gateway/durable_calendar.go:105-126`, `go-gateway/durable_jobs.go:100-106` | `queueCalendar` генерировал постоянный контент-хэш `dedupe_key` даже без явного `Idempotency-Key`, а `durable_jobs` бессрочно хранил строки `calendar_*`. В результате: (1) создание события после удаления такого же возвращало «призрак» удалённого события (`201`) без вызова Calendar MCP; (2) повтор после устранения `409 calendar_conflict` навечно возвращал закэшированный `409` на пустом календаре; (3) переключение заголовка `A → B → A` без `Idempotency-Key` тихо возвращало старую ревизию; (4) смена `language` ломала повтор с явным `Idempotency-Key` (`409 job cannot be changed`), т.к. `Language` входил в сравнение `Payload`. | Вызвать `POST /api/calendar/events` (без `idempotency_key`), `DELETE`, снова `POST` → возвращается удалённый ID, календарь пуст. Или получить `409`, удалить блокирующее событие, повторить `POST` → вечный `409`. | Без явного `Idempotency-Key` генерировать уникальный `req:<token>` (при этом для `calendar_create` устанавливать `Create.IdempotencyKey="core:"+reqKey`, сохраняя идемпотентность ретраев внутри одной задачи). При явном `Idempotency-Key` сохранять дедупликацию и сравнивать `queuedCalendar` без учёта `Language` (`sameJobPayload`). | `TestReviewV040CalendarDedupePoisoningAndGhostResurrection` |
| **R40-02** | **P1** | `go-gateway/durable_outbox.go:54-59, 135, 240-255, 272, 315` | При `_txlock=immediate` и `MaxOpenConns(1)` метод `durableOutbox.read()` открывал write-транзакцию `BEGIN IMMEDIATE` каждые 250 мс на каждый простаивающий long-poll стрим (4 write-tx/сек на клиента), `handle()` открывал ещё одну write-tx в `attempt()` даже при `len(events)==0`, а `prune()` не проверял `s.auth_version = u.auth_version`, оставляя доставки сессий после сброса пароля. | Открыть несколько `GET /api/events?after=N` при простое или сбросить пароль (`auth_version++`) и вызвать `prune()` — строки `outbox_deliveries` оставались в БД. | В `o.read()` использовать `&sql.TxOptions{ReadOnly: true}` без write-commit; в `o.handle()` вызывать `o.attempt()` только при `len(events) > 0`; в `o.prune()` проверять `JOIN users u ... AND s.auth_version=u.auth_version`. | `TestReviewV040OutboxIsolationCrashBetweenOfferAndAckAndPrune` |
| **R40-03** | **P1** | `go-gateway/durable_runtime.go:34, 105-106, 322-397` | `scheduleMail()` полностью потерял экспоненциальный backoff по `consecutive_errors` (повторно ставил 4-попыточные `sync`-задачи на мёртвый IMAP каждый `sync_interval_seconds`); ключ `now/interval` мог конфликтовать с прежними неудачными запусками; `scheduleMail` и `scheduleAnalysis` читали глобальные `ownerLogin` и `time.Now()` вместо `a.Jobs.ownerFilter` и `a.Jobs.now()`. | Создать аккаунт с `sync_interval_seconds=60` и `consecutive_errors=3`, `last_attempt_at=now-65s` → `scheduleMail()` немедленно ставил новый `sync` вместо ожидания 240 с backoff. | Добавлен `syncBackoffSeconds(interval, consecutiveErrors)` (экспоненциальный рост до `max(interval, 3600)` с), ключ включает `consecutiveErrors`, планировщики и очистка используют `a.Jobs.ownerFilter` и `a.Jobs.now()`. | `TestReviewV040MultiUserSchedulerBackoffAndOwnerFilter` |
| **R40-04** | **P1** | `go-gateway/durable_runtime.go:125-144`, `go-gateway/durable_jobs.go:366-391` | Работающая задача замечала `POST /api/jobs/{id}/cancel` или триггер изменения/архивации аккаунта только на тике heartbeat раз в `lease / 5` = **6 секунд**, продолжая внешние вызовы. | Запустить `draft` или `sync`, вызвать `POST /api/jobs/{id}/cancel` или изменить `imap_host` аккаунта → контекст воркера не отменялся до 6 секунд. | Добавлен in-process реестр отмены (`registerCancel`/`notifyCancel`) для мгновенной отмены по `q.cancel()`, плюс легковесная read-проверка `cancel_requested` каждые ≤250 мс в heartbeat-горутине (без лишних записей lease). | `TestReviewV040RapidCancellationOnExplicitCancelAndAccountArchive`, `TestReviewV040AccountConfigChangeAndArchiveMidSync` |
| **R40-05** | **P2** | `go-gateway/durable_jobs.go:238-271`, `go-gateway/durable_runtime.go:99-107` | (1) 4 простаивающих воркера открывали 20 `BEGIN IMMEDIATE` write-tx/сек каждые 200 мс при пустой очереди; (2) очистка истории `durable_jobs` ограничивалась только возрастом 30 дней без лимита строк на владельца (~432 тыс. строк/30 дн. при 10 аккаунтах/мин), удаляла `job_attempts` сохранённых `failed`-томбстоунов `analysis`, не чистила завершённые `req:*` календарные задачи и не запускала `PRAGMA wal_checkpoint(PASSIVE)`. | Заполнить 2 150 свежих завершённых `sync`-задач и 31-дневный `failed` `analysis` с `job_attempts` → история росла без предела, а аудит попыток томбстоуна удалялся. | Добавлен быстрый read-only probe перед `BeginTx` в `claim()`; вынесен `pruneDurableHistory()` с ограничением 2 000 обычных терминальных задач на владельца, каскадной очисткой `job_attempts` (сохраняя `dead`, явные `Idempotency-Key` и `failed`-томбстоуны `analysis` вместе с их попытками) и `PRAGMA wal_checkpoint(PASSIVE)`. | `TestReviewV040HighLoadHistoryPruningAndWALCheckpoint` |
| **R40-06** | **P2** | `go-gateway/durable_calendar.go:152-153` | `waitCalendarJob` возвращал `401 Unauthorized` для `error_code="cancelled"` даже при действующей сессии, из-за чего `ApiClient` во Flutter немедленно стирал валидный токен и разлогинивал пользователя. | Отменить `calendar_create` задачу при активной сессии → `waitCalendarJob` отвечал `401`. | Разделена обработка: `session_revoked` → `401`; `cancelled` проверяет валидность сессии и при активной сессии возвращает `409 Conflict` (`code: "cancelled"`). | `TestReviewV040CalendarDedupePoisoningAndGhostResurrection` |
| **R40-07** | **P2** | `agent/local_chat.py:28-38`, `agent/meeting.py:201-204` | В `ollama==0.6.3` поле `Message.content` имеет тип `Optional[str]`; при `content=None` вызовы `resp.content.strip()` (`graph.py`) и `json.loads(resp.content)` (`meeting.py`) падали с `AttributeError`/`TypeError` (HTTP 500). | Вернуть `Message(role="assistant", content=None)` из `client.chat` → `TypeError` в `extract_meeting` и `AssertionError` в `LocalChat`. | `LocalChat.invoke()` нормализует `content=None` в `""`; `extract_meeting` обрабатывает `(json.JSONDecodeError, TypeError)` на `resp.content or ""`. | `test_local_chat_normalizes_none_content`, `test_extract_meeting_handles_none_content_without_crashing` (`agent/test_review_v040.py`) |
| **R40-08** | **P2** | `go-gateway/durable_jobs.go:408-415` | `GET /api/jobs?status=<invalid>` принимал произвольную неизвестную строку статуса и возвращал `200 OK` с пустым списком вместо `400 Bad Request`. | Запросить `GET /api/jobs?status=bogus_status` → `200 OK`. | Добавлена валидация `status` по белому списку `allowedJobStatuses` с возвратом `400 Bad Request`. | `TestReviewV040SecurityIDORMonitoringValidationAndNoSecretLeaks` |
| **R40-09** | **P2** | `app/lib/live.dart:64-104` | `LiveUpdates` сохранял новый `events_cursor` в `SharedPreferences` до успешного `POST /api/events/ack`, а `_ackPending` держал только в RAM: при сетевой ошибке ACK и последующем перезапуске приложения клиент пропускал эти события без доотправки ACK на Core. | Получить событие `id=2`, вернуть `503` на `/api/events/ack`, перезапустить `LiveUpdates` → новый экземпляр не отправлял ACK для `id=2`. | Добавлена персистенция `events_ack_pending|<baseUrl>|<login>` в `SharedPreferences` с восстановлением при старте и очисткой после успешного `ackEvents()`. | `persisted pending ACK is flushed after transient failure and restart` (`app/test/app_test.dart`) |

---

## 4. Новые тесты, добавленные в `review/v0.4.0`

Всего добавлено **14 новых тестов** (+10 Go Core, +3 Python Agent, +1 Flutter):

- **`go-gateway/review_v040_test.go` (10 тестов):**
  1. `TestReviewV040ConcurrentWorkersAtomicClaimAndStaleLeaseFence` — гонка 8 воркеров за 1 задачу, ровно 1 победитель, перехват после истечения lease и fencing старого воркера (`errJobLost`).
  2. `TestReviewV040QueueFloodingFairnessAcrossThreeOwners` — владелец 1 забивает очередь до `maxOwner` с высоким приоритетом; владельцы 2 и 3 не блокируются и получают справедливые слоты.
  3. `TestReviewV040CalendarDedupePoisoningAndGhostResurrection` — create→delete→recreate, conflict→resolve→retry, update toggle `A→B→A`, explicit `Idempotency-Key` при смене `language`, `409` при отмене календарной задачи с живой сессией (`R40-01`, `R40-06`).
  4. `TestReviewV040RapidCancellationOnExplicitCancelAndAccountArchive` — немедленное прерывание активного `draft` при `POST /api/jobs/{id}/cancel` (`< 0.3s`, `R40-04`).
  5. `TestReviewV040AccountConfigChangeAndArchiveMidSync` — прерывание активного `sync` при изменении конфигурации аккаунта (`< 0.4s`, `R40-04`).
  6. `TestReviewV040MultiUserSchedulerBackoffAndOwnerFilter` — 3 владельца, 12 аккаунтов с независимыми интервалами (60/180/300 с), экспоненциальный backoff для ошибающегося IMAP, восстановление пропущенного запуска (`R40-03`).
  7. `TestReviewV040OutboxIsolationCrashBetweenOfferAndAckAndPrune` — запрет чужого ACK, повторная доставка при сбое между отдачей и ACK, очистка `outbox_deliveries` при росте `auth_version` (`R40-02`).
  8. `TestReviewV040SecurityIDORMonitoringValidationAndNoSecretLeaks` — 3 владельца, IDOR и подмена `owner_id`, отсутствие утечек `payload`/`result`/`lease_token`/`session_hash`/`dedupe_key`, валидация `status` (`R40-08`).
  9. `TestReviewV040HighLoadHistoryPruningAndWALCheckpoint` — 2 150 завершённых задач, ограничение истории до ≤2 000/владельца, сохранность `dead`/`failed analysis`+`job_attempts`/explicit `Idempotency-Key`, WAL checkpoint, `integrity_check` и `foreign_key_check` (`R40-05`).
  10. `TestReviewV040CoreRestartMidParallelJobsAcrossThreeOwners` — рестарт Core во время параллельных `draft`, `analysis` и `send` у 3 владельцев: безопасные задачи возобновляются, SMTP `send` переходит в `send_unknown` без повторной отправки (`calls == 1`).
- **`agent/test_review_v040.py` (3 теста):** нормализация `content=None` в `LocalChat` и `extract_meeting` (`R40-07`), сохранение safety-ограждений и bounded retry без LangGraph.
- **`app/test/app_test.dart` (+1 тест):** восстановление и доотправка персистентного ACK после сетевого сбоя `503` и перезапуска клиента без дублирования UI-событий (`R40-09`).

---

## 5. Результаты испытаний на финальном дереве (`review/v0.4.0`)

Все проверки выполнены **после внесения всех исправлений** единой командой `pwsh -File .\secretary.ps1 verify-durable --full` (код выхода `0`, длительность `16m5s`) и `pwsh -File .\secretary.ps1 doctor`:

| Проверка | Команда / этап | Результат | Фактические показатели |
|---|---|---|---|
| Окружение | `pwsh -File .\secretary.ps1 doctor` | **PASS** | Python `3.13.0`, `go`, `flutter`, `docker` (`29.9.1`), `ollama`, Docker Engine available |
| Go Core unit/integration | `go test -count=1 ./...` (`go-gateway`) | **PASS** | **96** тестовых функций (`70.548s`) |
| Calendar MCP tests | `go test -count=1 ./...` (`calendar-mcp`) | **PASS** | **18** тестовых функций (`1.291s`) |
| Go static analysis | `go vet ./...` (оба модуля) | **PASS** | 0 замечаний |
| Go race detector (Linux) | `go test -race -count=1 ./...` (оба модуля) | **PASS** | `go-gateway` `570.364s` (0 races), `calendar-mcp` `3.930s` (0 races) |
| Python Agent (`pip check` + `unittest`) | `.local/venv-v040` (Windows) + Linux container | **PASS** | `No broken requirements found.`; Windows: **29** тестов (`28 ok, 1 skipped tzdata`); Linux: **29/29 OK** (`0.204s`) |
| Ops snapshot tests | `unittest discover -s ops` | **PASS** | **2/2 OK** (`0.182s`) |
| Flutter analyze & tests | `flutter analyze` + `flutter test` | **PASS** | `No issues found!`; **19/19 tests passed** |
| **Всего автоматических тестов** | Суммарно по 5 наборам | **PASS** | **164** тестовых записи (`96 + 18 + 29 + 2 + 19`, из них 163 самостоятельных + 1 crash-child harness) |
| Dependency audit (Go) | `govulncheck ./...` (`go-gateway`, `calendar-mcp`) | **PASS** | `No vulnerabilities found.` (оба модуля) |
| Dependency audit (Python) | `pip-audit --path <venv-v040>` + проверка отсутствия `orjson` | **PASS** | `No known vulnerabilities found`; `find_spec('orjson') is None` |
| Flutter Web build | `flutter build web --no-web-resources-cdn` | **PASS** | Сборка `.local/web` (`72.1s`) |
| Миграции и Backup/Restore | `verify_migrations_and_backup_restore` | **PASS** | Core `v8` (32 исторических письма, 38 receipts), Calendar `v2` (3 неназначенных события), `integrity_check=ok`, `foreign_key_check=[]`, онлайн-бэкап/восстановление на отдельных копиях (рабочие БД не изменялись) |
| Forced Core crash (`SIGKILL`) | `verify_core_crash` | **PASS** | Реальный бинарник Core в `MULTI_USER_ENABLED=1` с 3 пользователями убит после claim `draft`, перезапущен: lease восстановлен, 1 job / 2 attempts, `draft_ready`, outbox replay + ACK, 3 владельца изолированы, WAL/integrity OK |
| Native Windows + Edge + Ollama | `ops/smoke.py --browser` | **PASS** | Вход, список, карточка, signed preview + cancel в Edge, черновик через Ollama, scoped calendar + DST + 409, durable events, рестарт; внешняя доставка заблокирована |
| Docker Compose + Ollama | `ops/compose_smoke.py --with-ollama` | **PASS** | Healthchecks `core`/`agent`/`calendar`, черновик через host Ollama, scoped calendar, сохранение неназначенного исторического события, рестарт, online snapshot backup |
| Docker network & secret isolation | `verify_docker_network_isolation` | **PASS** | `AGENT_ISOLATION_OK`, `CALENDAR_ISOLATION_OK`, `CORE_BOUNDARY_OK`, `AGENT_LINUX_TZDATA_TESTS_OK` |

---

## 6. Статусы дефектов архитектуры `D01–D33`

| ID | Статус после `review/v0.4.0` |
|---|---|
| **D01** | **Закрыт для Core, почты, настроек, Calendar MCP, Agent, durable jobs и durable outbox** (подтверждено на 3 владельцах под `-race`, `SIGKILL` и adversarial IDOR). Telegram-адаптер — этап 4. |
| D02 | Закрыт для IMAP-модели и синтетического транспорта (включая multi-user durable scheduler с backoff). Gmail OAuth и живые серверы — далее. |
| D03 | Частично: серверные API аккаунтов, настроек, календаря и мониторинга очередей готовы; UI мастера подключения, настроек и очередей — этап 3. |
| D04 | Частично: scoped поиск/фильтры работают; курсорная пагинация писем и облегчённый DTO открыты. |
| D05 | Частично: ручной черновик из `pending` есть в API; UI-кнопка открыта. |
| **D06** | **Закрыт для одноузлового Core:** запись писем до ИИ, долговечная очередь `durable_jobs` с lease/heartbeat/fencing, восстановление анализа и черновиков после `SIGKILL` и graceful restart подтверждены. |
| D07 | Частично: сохранение до preview и защита при конфликте ревизий есть; локальная персистенция черновика при закрытии экрана Flutter открыта. |
| D08 | Закрыт для Core/Flutter preview и durable `send` с проверкой `config_revision`. Telegram-привязки отложены. |
| D09 | Закрыт для Core (включая исправление `R40-01`/`R40-06`) и Flutter. |
| D10 | Существенно закрыт на локальном SQLite и синтетике (409-конфликт, `allow_conflicts`, `availability_unknown`, durable retries с идемпотентностью). Внешние календари не подключались. |
| D11 | Закрыт для клиентского HTTP-слоя и durable-ленты Flutter (таймауты, `CancelToken`, 401 vs сеть, переключение пользователей, персистентный курсор и ACK `R40-09`). |
| **D12** | **Закрыт для одноузлового Core:** транзакционный SQLite outbox на триггерах и `AppendTx`, курсоры, ACK, DLQ, retention и рестарт подтверждены. |
| D13 | Частично: `send_unknown`, `calendar_status='unknown'`, запрет авто-повтора после внешнего диспатча/краша доказаны; UI и процесс сверки с внешними провайдерами открыты. |
| **D14** | **Закрыт для одноузлового Core:** пул 4 воркеров с lease/fencing, per-account индекс `durable_account_running`, быстрая отмена (`R40-04`), fair scheduling, backpressure и backoff (`R40-03`) подтверждены. |
| **D15** | **Закрыт для Core/Flutter:** owner-scoped durable outbox с персистентными курсорами, изоляцией ACK, `resync_required` и мгновенным разрывом при отзыве сессии. |
| D16 | Частично: `/livez`, `/readyz`, `/api/status`, `/api/jobs`, `/api/jobs/workers`, `/api/events/deliveries`; внешние метрики и алертинг — этап 5. |
| D17 | Открыт (Telegram выключен до этапа 4). |
| D18 | Открыт для реального Telegram-адаптера. |
| D19 | Открыт (HTTPS-вход, `HttpOnly`/`Secure` cookie и защищённое хранилище токенов вне `SharedPreferences` — этап 5). |
| D20 | Частично: AES-256-GCM, раздельные ключи, zero-egress `calendar`, 0 утечек секретов и job payload/result; ОС-ACL и ротация мастер-ключа открыты. |
| D21 | Частично: безопасные диагностические коды, скрытие payload/result/lease/session_hash; полный аудит PII/уведомлений остаётся. |
| D22 | Закрыт для `Core → Calendar MCP` и `Core → Agent` (подтверждено живой проверкой Docker-сетей и adversarial тестами). |
| D23 | Частично: RU+EN safety guards сохранены после удаления LangGraph (`test_review_v040.py`); регламентный eval `evals/cases.json` не запускался. |
| D24 | Частично: проблемные черновики не получают `draft_ready`; история версий черновиков открыта. |
| D25 | Существенно закрыт: `auth_version`, `POST /api/logout-all`, отзыв активных job/stream и очистка `outbox_deliveries` (`R40-02`), явный отказ logout; trusted proxy chain для rate-limit — этап 5. |
| D26 | Частично: глубокий MIME/вложения, `Reply-To`/`In-Reply-To` и импорт прочитанных (`R33-R01`) открыты. |
| D27 | Существенно закрыт: `timezone` и `language` применяются в Core, Calendar MCP и Agent (проверено в Linux с `tzdata`). Локализация Flutter UI — этап 3. |
| D28 | Открыт (релизная подпись Android и checksum Gradle wrapper). |
| D29 | Частично: per-account Guard изолирован; персистентные счётчики открыты. |
| D30 | Существенно закрыт для локального контура: 164 теста, `secretary.ps1 verify-durable --full`, Linux `-race`, `govulncheck`, `pip-audit` (0 CVEs), миграции/restore, crash-recovery, native/Edge/Compose smoke; удалённый CI и модельные eval открыты. |
| D31 | Частично: документация v0.3.2–v0.4.0 и ревью актуальна; `app/README.md` открыт. |
| D32 | Открыт (серверные push-уведомления на закрытые устройства). |
| D33 | Закрыт для текущего локального контура (Telegram выключен; подтверждено под `go test -race`). |

---

## 7. Статусы критериев приёмки `AC01–AC18`

| Критерий | Статус после `review/v0.4.0` | Основание / недостающее |
|---|---|---|
| AC01 | Частично | `secretary.ps1 verify-durable --full` (164 теста, `vet`, `analyze`, Linux `-race`, `govulncheck`/`pip-audit` 0 CVEs, Web build, native/Edge/Compose smoke, `SIGKILL` recovery) пройден с кодом 0; удалённый CI и чистая установка на другом узле не выполнялись. |
| **AC02** | **Пройден (Core v0→v8, v7→v8 и Calendar v0→v2)** | Проверены DDL-откат v8, двукратный `migrate-db`, `adopt-legacy`, online backup/restore на копиях, `integrity_check=ok`, `foreign_key_check=[]`. |
| **AC03** | **Пройден для локального multi-user контура без Telegram** | Изоляция 3 владельцев подтверждена в API, durable jobs, outbox/ACK, Calendar MCP, Agent, Flutter, `SIGKILL` recovery и Docker-сетях; Telegram — этап 4. |
| AC04 | Частично | Multi-user scheduler на 3 владельцев / 12 аккаунтов с backoff, отменой при изменении/архивации и изоляцией подтверждён на синтетике; живые IMAP/SMTP провайдеры не подключались. |
| AC05 | Частично (усилен: **`R33-R09` закрыт**) | 0 уязвимостей в Go и Python (`orjson` удалён), строгий anti-IDOR/fencing/session revocation/Docker isolation; остаются `R33-R03` (HTTPS/хранилище токенов) и `R33-R04` (ACL/ротация ключа). |
| **AC06** | **Существенно пройден (синтетика + `SIGKILL`)** | Запись до ИИ, durable queue, восстановление после `SIGKILL` и graceful restart, recovery при отказе AI/Ollama/Agent; 15-минутный непрерывный прогон на 100 реальных письмах не выполнялся. |
| AC07 | Частично | Signed `preview_token`, durable `send` с `max_attempts=1`, запрет двойной отправки при краше/ошибке, `calendar_status='unknown'`, не-отравление дедупликации (`R40-01`) подтверждены; второй канал и UI сверки `unknown` открыты. |
| AC08 | Не проверен | Регламентные модельные eval на `evals/cases.json` не запускались. |
| **AC09** | **Пройден для одноузлового Core + Flutter** | Атомарные outbox-триггеры, курсоры, replay при обрыве до ACK, изоляция ACK, DLQ, retention, `resync_required` и персистентный ACK во Flutter (`R40-09`) подтверждены. |
| AC10 | Не пройден | Требует UI-мастера подключения и пользовательского теста (этап 3). |
| AC11 | Частично | Рестарт, переключение пользователей, персистентный курсор/ACK и защита черновика при конфликте подтверждены; UI настроек и персистентный локальный черновик открыты. |
| **AC12** | **Пройден на локальном SQLite и синтетических сценариях** | 3 владельца с разными TZ, DST gaps/folds (Linux `tzdata`), 409-конфликт, delete→recreate (`R40-01`), рестарт/outage retry с идемпотентностью. Внешние календари не подключались. |
| AC13 | Частично | Web в Edge и 19 Flutter тестов пройдены; физический Android не проверялся. |
| AC14 | Не проверен | Telegram-адаптер не входит в v0.4.0. |
| AC15 | Частично | Отказ/восстановление AI, Agent, Calendar MCP, недоступный IMAP с backoff и рестарт Core проверены; живые внешние провайдеры не подключались. |
| AC16 | Не проверен | 30-минутное нагрузочное тестирование — этап 5. |
| AC17 | Не проверен | 24-часовой прогон и алертинг — этап 5. |
| AC18 | Не проверен | Боевой узел, HTTPS, автозапуск ОС и релизная подпись Android — этап 5. |

---

## 8. Статусы рисков `R33-*`, `R35-*` и новые риски `R40-*`

| Риск | Статус после `review/v0.4.0` | Фактическое состояние |
|---|---|---|
| R33-R01 | **Открыт** | Политика UNSEEN-импорта прочитанных писем не изменялась; требует контракта до включения реальных почтовых ящиков. |
| R33-R02 | **Закрыт** | Подтверждено 19 тестами Flutter и Go-тестами. |
| R33-R03 | **Открыт (блокирует production)** | Нет HTTPS-входа, cookie `HttpOnly`/`Secure` и защищённого хранилища токенов (Android Keystore / OS keychain); эксплуатация ограничена loopback. |
| R33-R04 | **Открыт (блокирует production)** | Не реализованы ОС-ACL на секреты, отдельное резервирование и ротация `MAIL_CREDENTIALS_KEY`. |
| **R33-R05** | **Закрыт для одноузлового Core** | Заменено на SQLite `durable_jobs`, `job_attempts` и транзакционный `outbox_events`/`outbox_deliveries` с персистентными курсорами, ACK, DLQ, retention и восстановлением после `SIGKILL`. (Для нескольких реплик Core потребуется внешняя БД/брокер — см. `R40-R01`.) |
| R33-R06 | **Открыт** | Локальные правки черновика хранятся только в контроллере открытого экрана Flutter. |
| R33-R07 | **Открыт** | `expected_version` в `PATCH /api/settings` остаётся опциональным. |
| R33-R08 | **Открыт** | `Guard` в памяти без криптографической проверки SPF/DKIM/DMARC. |
| **R33-R09** | **ЗАКРЫТ** | `orjson` и цепочка `LangGraph/LangChain` полностью удалены; `Agent` работает на `ollama==0.6.3`; `pip-audit` (`.local/venv-v040`) = **0 уязвимостей**, `govulncheck` = **0 уязвимостей**, `find_spec('orjson') is None` закреплён в тестах и `verify_durable.py`. |
| **R35-R01** | **Закрыт для одноузлового Core** | Добавлен явный `MULTI_USER_ENABLED=1` с многопользовательским планировщиком (`scheduleMail`/`scheduleAnalysis`), проверенный на 3 пользователях и 10–12 аккаунтах и в нативном `verify_core_crash`. |
| R35-R02 | **Открыт** | Вложения писем (attachments) не извлекаются и не хранятся; при добавлении потребуются квоты и owner-scoped хранилище. |
| R35-R03 | **Закрыт** | `ops/smoke.py` `available_ports` проверяет сразу все 3 последовательных порта (`base`, `base+1`, `base+2`). |
| **R40-R01 (новый, P2)** | **Открыт (архитектурное ограничение)** | SQLite с `MaxOpenConns(1)` поддерживает только **один процесс Core на файл БД**. Горизонтальное масштабирование (несколько реплик Core) на текущей SQLite-очереди не поддерживается и потребует PostgreSQL / распределённого брокера. |
| **R40-R02 (новый, P2)** | **Открыт** | Нет UI и операторского workflow для сверки и закрытия `dead`-задач и сообщений в состояниях `send_unknown` / `calendar_status='unknown'`, а также политики долгосрочного архивирования `dead`-строк и явных `Idempotency-Key` записей. |
| **R40-R03 (новый, P3)** | **Открыт** | Уникальный индекс `durable_account_running` сериализует все задачи одного `(owner_id, account_id)` (включая `draft`, `analysis`, `calendar_message` и `sync`). При долгой генерации черновика в Ollama (60–90 с) `POST /api/emails/{id}/calendar` для другого письма того же аккаунта может упереться в 20-секундный HTTP-таймаут (`503 calendar_operation_pending`), хотя задача всё равно выполнится в фоне. |
| **R40-R04 (новый, P3)** | **Открыт** | Поведение при физическом переполнении диска (`SQLITE_FULL` / `ENOSPC`) специально не инжектировалось в файловой системе ОС: ошибки SQLite безопасно откатывают транзакции и возвращают `500`/`503`, но нужен отдельный fault-injection тест на ограниченном loopback/ramfs томе до этапа 5. |

---

## 9. Ограничения выпуска и рекомендации перед v0.5.0

### Ограничения
- Только одноузловой локальный запуск Core (loopback / локальный Compose); **не готов к production**.
- Нет реальных IMAP/SMTP/Gmail/Google Calendar подключений, Telegram-адаптера, физического Android и push-уведомлений на закрытые устройства.
- Не выполнялись длительные нагрузочные тесты (`AC16` 30 мин / `AC17` 24 ч) и модельный eval `evals/cases.json` (`AC08`).
- `send` и `calendar_*` обеспечивают защиту от двойного выполнения при сбоях, но не распределённую транзакцию `exactly-once` с внешними провайдерами.

### Приоритетные рекомендации перед v0.5.0
1. **Сверка `unknown`-состояний и UI очередей (`R40-R02`):** добавить безопасный API/UI для просмотра и ручного разрешения `send_unknown` / `calendar_status='unknown'` и архивирования старых `dead`/explicit-idempotency строк.
2. **Разделение транспортной и LLM/Calendar-блокировки (`R40-R03`):** в будущей миграции v9 сузить `durable_account_running` до IMAP/SMTP-задач (`sync`/`send`), а `draft`/`analysis`/`calendar_message` сериализовать по `(owner_id, message_id)` — это уберёт задержки `calendar_message` за долгими вызовами Ollama.
3. **Безопасность эксплуатации до пилота (`R33-R01`, `R33-R03`, `R33-R04`):** реализовать TLS/HTTPS, защищённое хранение токенов на клиентах, ротацию `MAIL_CREDENTIALS_KEY` и явный контракт импорта прочитанных писем.
4. **Проверка `ENOSPC` / `SQLITE_FULL` (`R40-R04`) и длительные прогоны (`AC16`/`AC17`):** добавить fault-injection на малом томе и 30-минутный стресс-тест многопользовательского планировщика перед этапом 5.
