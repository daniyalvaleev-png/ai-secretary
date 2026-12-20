# AI Secretary v0.3.5 — Comprehensive Isolation & Security Verification

## 1. Общие сведения

- **Базовый проверенный коммит:** `0ef8af057cc2448df1549873da1dffc3fe0d77c2` (`review/v0.3.4`).
- **Рабочая ветка выпуска:** `feature/v0.3.5-isolation-acceptance` (ветки `master`, `review/v0.3.3`, `review/v0.3.4` не изменялись).
- **Схемы SQLite:** Core v7, Calendar MCP v2 (без ломки схем; усилены транзакционная аварийная очистка и проверки миграций/резервирования).
- **Общее количество автоматических тестов:** **135** (`74 go-gateway`, `18 calendar-mcp`, `24 agent`, `2 ops`, `17 app`), прирост `+7` новых комплексных/сквозных тестовых наборов поверх `128` в `review/v0.3.4`.
- **Однокомандный раннер приёмки изоляции:** `./secretary.ps1 verify-isolation [--race] [--docker] [--smoke] [--with-ollama] [--full]`.

---

## 2. Изменения архитектуры

Архитектурные границы целевой модели (`Core` — единый владелец состояния и команд; `Agent` — stateless-анализ и генерация предложений без доступа к почтовым секретам и календарю; `Calendar MCP` — изолированный Go-микросервис с собственной SQLite и сетью `calendar_internal`; `Telegram` — выключенный будущий адаптер; `Flutter` — независимый клиент) сохранены без переписывания работающего каркаса и усилены в пяти точках:

1. **Транзакционное многопользовательское аварийное восстановление Core (`go-gateway/v4_mail.go`):** `recoverScopedMail` объединяет восстановление `messages.status` (`drafting → draft_failed`, `sending → send_unknown`), `messages.calendar_status` (`adding → unknown`), `message_calendar_links.status` (`adding → unknown`) и `mail_account_sync_state.status` (`syncing → idle`) в одну транзакцию SQLite с поддержкой как однопользовательского (`ownerLogin != ""`), так и многопользовательского (`ownerLogin == ""`) режимов.
2. **Точная обработка отзыва сессии во время сетевых операций аккаунта (`go-gateway/accounts.go`):** `POST /api/accounts/{id}/sync` и `POST /api/accounts/{id}/test` гарантированно возвращают `401 Unauthorized` при отзыве сессии во время выполнения, не читая состояние БД через отменённый `opCtx`.
3. **Защита от дублей при аварийном обрыве Calendar MCP во время записи (`go-gateway/calendar.go`):** любой транспортный разрыв (включая `ECONNRESET` / `forcibly closed` / `broken pipe` / `EOF`) или неожиданный `5xx` (кроме пред-исполнительного `503`) после установки MCP-соединения во время write-инструмента классифицируется как `calendar_outcome_unknown` (`Uncertain: true`).
4. **Unicode-поиск почты и публикация `message.received` (`go-gateway/mail_repository.go`, `go-gateway/imap_sync.go`, `go-gateway/main.go`):** поиск `GET /api/emails?q=...` переведён на регистронезависимое сравнение Unicode в Go (кириллица); `MailSyncService` подключён к `ScopedEventHub` и публикует минимальные owner-scoped события `message.received` после коммита новых писем.
5. **Воспроизводимый раннер приёмки (`ops/verify_isolation.py`, `ops/manage.py`):** команда `./secretary.ps1 verify-isolation` объединяет в один запуск Go/Python/Flutter тесты, `go vet`, `flutter analyze`, проверки миграций/legacy-preservation/online snapshot restore, Linux `-race`, живую проверку Docker-сетей/секретов, Linux Agent `tzdata` suite, нативный + Edge smoke и Docker Compose + Ollama smoke.

---

## 3. Проверенные сквозные сценарии и adversarial testing (3 независимых пользователя)

Во всех многопользовательских сценариях участвовали три независимых владельца (`alice-v035` / `Asia/Tokyo` / `en`, `bob-v035` / `America/New_York` / `ru`, `charlie-v035` / `Europe/Moscow` / `en`), каждый с двумя активными сессиями, собственными зашифрованными IMAP/SMTP секретами, совпадающими IMAP UID/UIDVALIDITY, совпадающими `external_id` и `Idempotency-Key`, а также неназначенными историческими записями (`emails` и `events WHERE owner_id IS NULL`).

| Сценарий / вектор проверки | Реализация и фактический результат |
|---|---|
| 1. Три пользователя одновременно подключают разные почтовые аккаунты | **PASS** (`TestV035ThreeUsersConcurrentEndToEndIsolationAndAdversarialIDOR`): параллельные `POST /api/accounts`, уникальные AES-256-GCM секреты с AAD, нулевая утечка паролей в ответах/БД/транспортах. |
| 2. Все трое одновременно получают письма (совпадающие UID `1, 2`, UIDVALIDITY `500`, кириллица) | **PASS** (`TestV035ThreeUsersConcurrentEndToEndIsolationAndAdversarialIDOR`): параллельные `POST /api/accounts/{id}/sync`, отсутствие коллизий receipt, кириллический поиск `?q=встреча` находит только письма владельца; историческая запись `LEGACY_UNASSIGNED_SECRET` скрыта от всех троих. |
| 3. Все трое запускают AI-анализ и параллельный scoped draft в Agent | **PASS** (`TestV035ThreeUsersConcurrentEndToEndIsolationAndAdversarialIDOR`, `agent/test_isolation_v035.py`): анализ обновляет только сообщения владельца; 3 параллельных запроса в `/draft/scoped` не смешивают контексты, отклоняют лишние поля (`owner_id`, `account_id`, `imap_password`, `calendar_api_key`, `use_calendar`) с `422` и никогда не обращаются к Calendar MCP. |
| 4. Все трое одновременно создают календарные события (совпадающие `external_id` и `Idempotency-Key`) | **PASS** (`TestV035ThreeUsersConcurrentEndToEndIsolationAndAdversarialIDOR`, `TestV035ThreeUsersConcurrentCalendarIsolationRestartAndReplayPersistence`): независимые события в часовом поясе каждого владельца, нулевые утечки при `list`/`search`/`get`/`update`/`delete`. |
| 5. Все трое одновременно меняют настройки (`PATCH /api/settings` с `expected_version`) | **PASS** (`TestV035ThreeUsersConcurrentEndToEndIsolationAndAdversarialIDOR`): независимые версии `v1 → v2 → v3`, часовые пояса, языки, подписи и интервалы синхронизации без межпользовательского влияния. |
| 6. Adversarial IDOR и подмена `owner_id` (матрица всех пар из 3 пользователей) | **PASS**: все перекрёстные обращения к чужим аккаунтам (`GET/PATCH/DELETE/enable/disable/default/test/sync`), письмам (`GET/DELETE/confirm/reject/draft/preview/send/calendar`), фильтрам `?account_id=` и календарным событиям (`GET/PATCH/DELETE`) с `X-Owner-ID` и `?owner_id=` возвращают `404`; подмена `owner_id` в JSON-теле — `400`; эскалация scope `agent → calendar:write` в Calendar MCP — `403`. |
| 7. Изоляция событий и подписок (`GET /api/events?after=0`) | **PASS**: 3 одновременно открытые long-poll подписки получают строго события своего владельца (`message.received`, `calendar.event_created`), без утечки чужих `account_id`, `uid` или текстов. |
| 8. Один пользователь отзывает все сессии (`POST /api/logout-all`) во время генерации, sync и подписки | **PASS** (`TestV035RevocationDisableArchiveCalendarRestartAndCrashRecovery`, `TestV035TestAccountConnectionRevocationReturns401`): обе сессии Алисы мгновенно отозваны (`401`), HTTP-запрос к Agent отменён, активный sync и connection test вернули `401`, активная подписка `/api/events` закрылась с `401`; сессии и операции Боба и Чарли не затронуты. |
| 9. Один пользователь отключает почтовый аккаунт во время активной синхронизации | **PASS** (`TestV035RevocationDisableArchiveCalendarRestartAndCrashRecovery`): `POST /api/accounts/{id}/disable` отменяет активный `SyncAccount`, дожидается освобождения блокировки и фиксирует `enabled=false`, `sync.status='disabled'`. |
| 10. Один пользователь удаляет/архивирует почтовый аккаунт | **PASS** (`TestV035RevocationDisableArchiveCalendarRestartAndCrashRecovery`): `DELETE /api/accounts/{id}` очищает `account_secrets` (`count=0`), блокирует `preview`/`send`/`sync` (`409`), сохраняет исторические письма только для владельца (`200` для Чарли, `404` для Боба). |
| 11. Перезапуск Calendar MCP во время создания события + replay-защита после рестарта | **PASS** (`TestV035RevocationDisableArchiveCalendarRestartAndCrashRecovery`, `TestV035ThreeUsersConcurrentCalendarIsolationRestartAndReplayPersistence`): аварийный TCP-разрыв во время `create_event` переводит связь в `calendar_status='unknown'` (`503`, повтор заблокирован `409`); полный простой до записи даёт `503` и успешный повтор (`201`) после рестарта; перехваченный подписанный токен `AISec-Service-V1` отклоняется (`401`) даже после перезапуска Calendar MCP благодаря персистентной таблице `calendar_service_nonces`. |
| 12. Аварийный перезапуск Core во время фоновых операций всех 3 пользователей | **PASS** (`TestV035RevocationDisableArchiveCalendarRestartAndCrashRecovery`): `recoverScopedMail(ctx, db, "")` атомарно переводит `drafting → draft_failed` (Алиса), `sending → send_unknown` и `syncing → idle` (Боб), `adding → unknown` в `messages` и `message_calendar_links` (Чарли); `PRAGMA integrity_check = ok`, `PRAGMA foreign_key_check = []`. |
| 13. Переключение пользователей во Flutter | **PASS** (`app/test/app_test.dart`): после logout Алисы и входа Боба состояние писем и календаря Алисы полностью очищено, отображаются только данные Боба. |
| 14. Docker network & secret isolation | **PASS** (`ops/verify_isolation.py --docker`): живая проверка подтвердила `AGENT_ISOLATION_OK` (`calendar:8095` недоступен из `agent`, нет секретов календаря/почты), `CALENDAR_ISOLATION_OK` (только `*_calendar_internal` с `Internal: true`, 0 проброшенных портов, нет секретов Core/Agent/почты), `CORE_BOUNDARY_OK` (порт только `127.0.0.1`, нет legacy-секретов). |

---

## 4. Обнаруженные и исправленные дефекты (`R35-01`–`R35-05`)

| ID / уровень | Расположение в исходниках | Воспроизведение и причина | Исправление и регрессионный тест |
|---|---|---|---|
| **R35-01 / P1** | `go-gateway/v4_mail.go:36-88` | `recoverScopedMail` выполнял 3 отдельных `Exec` без транзакции, никогда не сбрасывал зависший после SIGKILL `mail_account_sync_state.status='syncing'`, а при пустом `ownerLogin` (многопользовательский режим) не восстанавливал ни одной строки (`SELECT id FROM users WHERE login=''`). | Все 4 `UPDATE` (`messages.status`, `messages.calendar_status`, `message_calendar_links.status`, `mail_account_sync_state.status`) объединены в одну транзакцию SQLite с поддержкой single-owner (`ownerLogin != ""`) и multi-owner (`ownerLogin == ""`). Тест: `TestV035RevocationDisableArchiveCalendarRestartAndCrashRecovery`. |
| **R35-02 / P1** | `go-gateway/accounts.go:970-1085` | При отзыве сессии во время `POST /api/accounts/{id}/sync` обработчик читал `store.account(opCtx, id)` через уже отменённый `opCtx` и отдавал `500 Internal Server Error` вместо `401`; при отзыве во время `POST /api/accounts/{id}/test` возвращался `200 OK` (`ok: false`) вместо `401`. | Добавлена явная проверка отзыва сессии (`opCtx.Err() != nil && r.Context().Err() == nil` и финальная проверка `userBySession`) с возвратом `401 Unauthorized`; чтение состояния после несвязанной с отзывом ошибки sync выполняется с `r.Context()`. Тесты: `TestV035RevocationDisableArchiveCalendarRestartAndCrashRecovery`, `TestV035TestAccountConnectionRevocationReturns401`. |
| **R35-03 / P1** | `go-gateway/calendar.go:273-290` | При аварийном падении/перезапуске `Calendar MCP` во время `create_event` разрыв TCP (`connection reset by peer`, `forcibly closed`, `broken pipe`) без подстроки `"EOF"` классифицировался как `calendar_unavailable` (`Uncertain: false`) вместо `calendar_outcome_unknown`, что позволяло перезаписать статус в `failed` и создать дубль события. | Любой транспортный разрыв без чистого HTTP-ответа (`lastStatus == 0`) или неожиданный `5xx` (кроме `503`) во время write-операции на установленной MCP-сессии классифицируется как `calendar_outcome_unknown` (`Uncertain: true`). Тест: `TestV035RevocationDisableArchiveCalendarRestartAndCrashRecovery`. |
| **R35-04 / P2** | `go-gateway/mail_repository.go:144-174` | `GET /api/emails?q=...` использовал встроенный SQLite `lower()`, работающий только для ASCII, из-за чего `?q=встреча` не находил письма с темой `"Встреча по проекту"`. | Реализовано регистронезависимое Unicode-сравнение `strings.ToLower` в Go поверх выборки, строго ограниченной `owner_id`, `account_id` и `status`. Тест: `TestV035ThreeUsersConcurrentEndToEndIsolationAndAdversarialIDOR`. |
| **R35-05 / P2** | `go-gateway/imap_sync.go:51-65, 309-350`, `go-gateway/main.go:164-165` | `MailSyncService.persistFetchedMessage` сохранял новые письма в SQLite, но не публиковал owner-scoped событие `message.received` в `ScopedEventHub`, из-за чего подписчики `/api/events` не получали уведомлений о входящих письмах. | В `MailSyncService` добавлен `events *ScopedEventHub` (подключённый в `main.go`), публикующий минимальное owner-scoped событие `message.received` (без тела письма и секретов) только при фактической вставке новой строки (`RowsAffected() == 1`) после `tx.Commit()`. Тест: `TestV035ThreeUsersConcurrentEndToEndIsolationAndAdversarialIDOR`. |

---

## 5. Фактические результаты всех проверок

Точное число автоматических тестов: **135** (`74 go-gateway`, `18 calendar-mcp`, `24 agent`, `2 ops`, `17 app`).

| Проверка | Статус | Фактический результат |
|---|---|---|
| `./secretary.ps1 verify-isolation --docker --smoke --with-ollama` | **PASS** | Полный прогон одной командой (3 мин 05 с, exit 0): Go tests + vet, `pip check`, Agent 24, Ops 2, Flutter analyze + 17 tests, миграции + `adopt-legacy` + snapshot backup/restore + read-only копии, Docker network/secret isolation, Linux Agent `tzdata` 24/24, native Windows + Edge smoke, Docker Compose + Ollama smoke. |
| Linux `go test -race -count=1 ./...` (`golang:1.27.4-bookworm`) | **PASS** | `calendar-mcp`: `ok 3.863s` (18 тестов); `go-gateway`: `ok 567.469s` (74 теста); **0 data races**, exit 0. |
| `go vet ./...` (`go-gateway`, `calendar-mcp`) | **PASS** | Без замечаний. |
| Linux `agent` unittest (в собранном образе `agent` с системным `tzdata`) | **PASS** | **24/24 OK (0 skipped)** (`AGENT_LINUX_TZDATA_TESTS_OK`). |
| `flutter analyze` и `flutter test` | **PASS** | `No issues found!`, **17/17** тестов пройдены (включая переключение пользователей). |
| `govulncheck ./...` (`go-gateway`, `calendar-mcp`) | **PASS** | `No vulnerabilities found.` в обоих Go-модулях. |
| `pip_audit --path .local/venv/Lib/site-packages --desc` | **FAIL (блокер R33-R09)** | 4 известные уязвимости в `orjson 3.13.0` (`PYSEC-2026-4403..4406`, fix отсутствует, последняя версия на PyPI — `3.13.0`). |
| Миграции, резервирование и восстановление (`ops/verify_isolation.py`) | **PASS** | Синтетическая 3-пользовательская база v0→v7/v0→v2 (двукратный `migrate-db`, `adopt-legacy` × 2, `transfer backup`/`restore`, `integrity_check=ok`, `foreign_key_check=[]`) + read-only копии `.local/v035-backups/core-v6-copy.db` (`legacy_emails=32, legacy_receipts=38`) и `calendar-v1-copy.db` (`unassigned_events=3`) с контролем неизменности SHA-256 исходников. |
| Живая проверка Docker-сетей и секретов (`ops/verify_isolation.py --docker`) | **PASS** | `AGENT_ISOLATION_OK`, `CALENDAR_ISOLATION_OK` (`Internal=True`, 0 host ports), `CORE_BOUNDARY_OK` (`127.0.0.1` only). |
| Native Windows + Edge browser smoke + Docker Compose + Ollama smoke | **PASS** | Обе проверки выполнены внутри `secretary.ps1 verify-isolation --docker --smoke --with-ollama` с реальной локальной Ollama, перезапуском и online snapshots. |

---

## 6. Статусы дефектов `D01–D33`

| ID | Статус после v0.3.5 |
|---|---|
| **D01** | **Закрыт для Core, почты, настроек, Calendar MCP, Agent и volatile-событий** (подтверждено на 3 независимых пользователях под нагрузкой, `-race` и adversarial IDOR). Будущий Telegram-адаптер — этап 4. |
| D02 | Закрыт для IMAP-модели и синтетического транспорта. Gmail OAuth и живые почтовые серверы — этап 2+. |
| D03 | Частично: серверные API аккаунтов, настроек и календаря готовы; UI мастера подключения и настроек — этап 3. |
| D04 | Частично: scoped поиск/фильтры работают с Unicode-кириллицей (`R35-04`); курсорная пагинация и облегчённый DTO открыты. |
| D05 | Частично: ручной черновик из `pending` есть в API; UI-кнопка открыта. |
| D06 | Частично: запись до ИИ, восстановление анализа и аварийная очистка `syncing`/`drafting` (`R35-01`) есть; долговечная очередь заданий — v0.4.0. |
| D07 | Частично: сохранение до preview и защита при конфликте ревизий есть; персистенция локальных правок при закрытии экрана/приложения открыта. |
| D08 | Закрыт для Core/Flutter preview и send. Telegram-привязки отложены вместе с адаптером. |
| D09 | Закрыт для Core и Flutter (включая отвязку при удалении события и защиту от обрыва Calendar MCP `R35-03`). |
| D10 | Существенно закрыт на локальном SQLite и синтетике (409-конфликт, `allow_conflicts`, `availability_unknown`). Внешние календари не подключались. |
| D11 | Закрыт для клиентского HTTP-слоя Flutter (таймауты, `CancelToken`, различение 401/сети/5xx, сохранение сессии, переключение пользователей). |
| D12 | Частично: транзакционные записи писем/receipt и событий/ссылок календаря; долговечный outbox — v0.4.0. |
| D13 | Частично: `send_unknown`, `calendar_status='unknown'` (включая `ECONNRESET` в `R35-03`) и транзакционное восстановление после рестарта (`R35-01`); сверка с внешними провайдерами открыта. |
| D14 | Частично: per-account координация, отмена операций, таймауты и аварийное восстановление `syncing` (`R35-01`); пул воркеров с lease — v0.4.0. |
| D15 | Частично: `ScopedEventHub` с изоляцией 3 пользователей, `message.received` (`R35-05`), проверкой владения и отзывом подписок; долговечный outbox — v0.4.0. |
| D16 | Частично: `/livez`, `/readyz`, `/api/status`; метрики и алертинг — этап 5. |
| D17 | Открыт (Telegram выключен до выделения отдельного адаптера). |
| D18 | Открыт для реального Telegram-адаптера (сейчас выключен). |
| D19 | Открыт (HTTPS-вход и безопасное хранилище токенов вне `SharedPreferences` — этап 5). |
| D20 | Частично: AES-256-GCM, раздельные ключи сервисов, очистка секретов при архиве, нулевые утечки и zero-egress `calendar`; ACL и ротация мастер-ключа открыты. |
| D21 | Частично: безопасные диагностические коды, отсутствие секретов в API/логах/транспортах; полный сквозной аудит PII/уведомлений остаётся. |
| D22 | Закрыт для `Core → Calendar MCP` и `Core → Agent` (подтверждено 3-пользовательским adversarial тестированием, персистентными nonce после рестарта и живой проверкой Docker-сетей). |
| D23 | Частично: русско- и англоязычные guards в Agent активны; регламентные модельные eval на `evals/cases.json` не запускались. |
| D24 | Частично: проблемные черновики не получают `draft_ready`; история замечаний и версий черновиков открыта. |
| D25 | Существенно закрыт: `auth_version`, `POST /api/logout-all`, отмена `draft`/`sync`/`test`/`events` с `401` (`R35-02`), явный сбой logout. Доверенная цепочка прокси-IP для rate-limit — этап 5. |
| D26 | Частично: `InternalDate` и `BodyErr` сохранены; глубокий MIME/вложения, `Reply-To`/`In-Reply-To` и импорт прочитанных (`R33-R01`) открыты. |
| D27 | Существенно закрыт: `timezone` и `language` применяются в Calendar MCP, Core и Agent для 3 пользователей с разными зонами, проверены полночь и DST (gaps/folds). Локализация Flutter UI — этап 3. |
| D28 | Открыт (релизная подпись Android и checksum Gradle wrapper не изменялись). |
| D29 | Частично: per-account Guard изолирован; персистентные счётчики открыты. |
| D30 | Существенно закрыт для локального контура: 135 тестов, однокомандный `secretary.ps1 verify-isolation --full`, Linux `-race`, `govulncheck`, `pip-audit`, миграции/restore, smoke и проверка Docker-сетей; удалённый CI и модельные eval открыты. |
| D31 | Частично: документация релизов v0.3.2–v0.3.5 и ревью актуальна; шаблонный `app/README.md` открыт. |
| D32 | Открыт (фоновые серверные уведомления на закрытые устройства не входят в v0.3.5). |
| D33 | Закрыт для текущего локального контура (Telegram выключен; проверено под `go test -race`). |

---

## 7. Статусы критериев приёмки `AC01–AC18`

| Критерий | Статус после v0.3.5 | Основание / недостающее |
|---|---|---|
| AC01 | Частично | Однокомандный `secretary.ps1 verify-isolation`, 135 тестов, `vet`, `analyze`, Linux `-race`, Web build, native/Edge/Compose smoke пройдены; удалённый CI и чистая установка на другом узле не выполнялись. |
| **AC02** | **Пройден (для Core v0→v7 / v6→v7 и Calendar v0→v2 / v1→v2)** | Проверены синтетические и read-only копии, двукратный `migrate-db`, `adopt-legacy` × 2, `transfer backup`/`restore`, `integrity_check=ok`, `foreign_key_check=[]`, неизменный SHA-256. |
| **AC03** | **Пройден для локального контура без Telegram (3 независимых пользователя)** | Сквозная конкурентная и adversarial изоляция 3 пользователей подтверждена для аккаунтов, писем, черновиков, настроек, Calendar MCP, событий, сессий, фоновых операций, перезапусков и Docker-сетей; Telegram остаётся выключенным до этапа 4. |
| AC04 | Частично | Синтетическая мультипочта 3 пользователей, эпохи, отмена sync при disable/archive, выбор отправителя подтверждены; живые тестовые почтовые серверы не подключались. |
| AC05 | Частично (усилен) | Подтверждены `auth_version`, отмена всех операций с `401`, анти-IDOR, replay-защита после рестарта, zero-egress `calendar`, отсутствие утечек секретов. Открыты HTTPS/хранилище сессий (`R33-R03`), ротация ключей (`R33-R04`) и `orjson` (`R33-R09`). |
| AC06 | Частично | Запись до ИИ и транзакционное восстановление после рестарта есть; долговечная очередь заданий и 15-минутный прогон на 100 письмах — v0.4.0. |
| AC07 | Частично | Signed `preview_token`, конкурентная отправка, `send_unknown`, конкурентная запись email→calendar, защита от TCP-обрыва (`R35-03`) и `unknown` подтверждены; второй канал и сверка с внешним провайдером открыты. |
| AC08 | Не проверен | Регламентные модельные eval на `evals/cases.json` не запускались. |
| AC09 | Частично | Атомарные receipt, календарные ссылки и `message.received`; долговечный outbox на 500 событий и восстановление после рестарта — v0.4.0. |
| AC10 | Не пройден | Требует UI-мастера подключения и пользовательского теста (этап 3). |
| AC11 | Частично | Сохранение состояния при рестарте, переключение пользователей без утечки во Flutter, защита локального черновика при конфликте подтверждены; UI настроек и персистентный черновик при закрытии экрана открыты. |
| **AC12** | **Пройден на локальном SQLite и синтетических сценариях** | Проверены 3 пользователя с разными зонами, полночь, DST gaps/folds, пересечение DST в Agent (`tzdata`), 409-конфликт, перезапуск Calendar MCP, `unknown` при TCP-разрыве и идемпотентность. Внешний Google Calendar не подключался. |
| AC13 | Частично | Web в Edge и 17 Flutter тестов пройдены; физический Android и полный набор клавиатурных/фоновых проверок не выполнялись. |
| AC14 | Не проверен | Telegram-адаптер не входит в v0.3.5. |
| AC15 | Частично | Независимая работа при отказе/перезапуске Calendar MCP, локальная Ollama в native/Compose, синтетические отказы IMAP/AI проверены; живые внешние провайдеры не подключались. |
| AC16 | Не проверен | 30-минутное нагрузочное тестирование — этап 5. |
| AC17 | Не проверен | 24-часовой прогон и алертинг — этап 5. |
| AC18 | Не проверен | Боевой узел, HTTPS, автозапуск ОС и релизная подпись Android — этап 5. |

---

## 8. Статусы рисков `R33-R01–R33-R09` и новые риски

| Риск | Статус в v0.3.5 | Фактическое состояние |
|---|---|---|
| R33-R01 | **Открыт** | UNSEEN-политика импорта прочитанных писем не изменялась; требует контракта импорта до включения реальных ящиков. |
| R33-R02 | **Закрыт** | Подтверждено 17 тестами Flutter и Go-тестами (включая переключение пользователей). |
| R33-R03 | **Открыт** | HTTPS-вход, cookie `HttpOnly`/`Secure` и Android Keystore не входили в v0.3.5; эксплуатация ограничена loopback. |
| R33-R04 | **Открыт** | ОС-ACL, отдельное резервное копирование и ротация `MAIL_CREDENTIALS_KEY` остаются обязательными до пилота. |
| R33-R05 | **Открыт (с явным ограничением)** | Очереди, `ScopedEventHub` (`durable: false`) и блокировки остаются в памяти одного процесса Core; долговечные очереди и outbox — v0.4.0. |
| R33-R06 | **Открыт** | Локальные правки черновика хранятся только в контроллере открытого экрана Flutter. |
| R33-R07 | **Открыт** | `expected_version` в `PATCH /api/settings` остаётся опциональным. |
| R33-R08 | **Открыт** | `Guard` в памяти и эвристика знакомых отправителей без криптографической аутентификации источника (SPF/DKIM/DMARC). |
| R33-R09 | **Открыт (блокирует production)** | `orjson 3.13.0` по-прежнему имеет 4 уязвимости (`PYSEC-2026-4403..4406`), fix на PyPI отсутствует. Промышленное развёртывание запрещено до патча/удаления зависимости. |
| **R35-R01 (новый, P2)** | **Открыт** | Текущий нативный/Compose запуск Core по-прежнему ограничен одним подтверждённым `OWNER_LOGIN` в `validateServiceConfig` (`operations.go:25`) и `startScopedSyncLoop` (`imap_sync.go:601`). Многопользовательская изоляция полностью подтверждена в API/БД/тестах, но для одновременного фонового планировщика нескольких владельцев в одном процессе (и тем более в нескольких репликах) требуются долговечные очереди и многопользовательский scheduler (v0.4.0). |
| **R35-R02 (новый, P2)** | **Открыт** | Почтовые вложения (attachments) на данном этапе не хранятся и не извлекаются из MIME (`extractPlainText` сохраняет только текстовое тело до 4000 символов). Когда вложения будут добавлены, для них потребуется отдельное owner-scoped хранилище и квоты. |
| **R35-R03 (новый, P3)** | **Открыт** | В локальном `ops/verify_isolation.py` при запуске с `--smoke` без `--port` на Windows при работающем Hyper-V/Docker Desktop случайные порты в диапазоне `50000–60000` могут пересекаться с системными исключениями Windows; раннер фиксирует безопасный порт `18080`, однако `ops/smoke.py` по умолчанию стоит дополнительно защитить проверкой всех 3 портов в `available_ports`. |

---

## 9. Непроверенные сценарии и ограничения системы

Явно не проверялись в рамках v0.3.5 (вне области этапа или требуют живой внешней инфраструктуры):
- реальные внешние IMAP/SMTP провайдеры, Gmail OAuth и внешние календари (Google Calendar);
- Telegram-адаптер (намеренно выключен до этапа 4);
- физическое устройство Android, системные push-уведомления Android и релизная подпись APK;
- хранение и изоляция бинарных вложений писем (функциональность вложений ещё не реализована);
- длительное нагрузочное тестирование (30 мин / 24 ч, `AC16`/`AC17`) и многорепличный запуск Core (требует долговечных очередей и outbox в v0.4.0);
- регламентный прогон качества LLM на `evals/cases.json` (`AC08`).

**Итог этапа изоляции (v0.3.5):** изоляция **3 независимых пользователей** во всех реализованных контурах (`Core`, почтовые аккаунты/секреты, письма, черновики, настройки, `Calendar MCP`, `Agent`, `ScopedEventHub`, сессии, аварийное восстановление, `Flutter` и Docker-сети) подтверждена сквозными конкурентными и adversarial сценариями, 135 автоматическими тестами, Linux `-race` (0 data races), однокомандным раннером `./secretary.ps1 verify-isolation`, smoke-проверками и read-only миграциями. Неустранённых дефектов P0/P1 в проверенном контуре нет; **промышленное развёртывание остаётся запрещённым** до закрытия открытых эксплуатационных блокеров (`R33-R09`, `R33-R01`, `R33-R03`, `R33-R04`, `R33-R05`) и перехода к этапу долговечных очередей/outbox (`v0.4.0`).
