# Независимая техническая приёмка AI Secretary v0.3.4

## 1. Резюме и границы проверки

- **Проверяемый выпуск:** коммит `cc44098a4877f120f9073b3a74dd40e0e8970fc3` (`feature/v0.3.4-calendar-isolation`).
- **База сравнения:** проверенный коммит `4efa28f7bc09024be4076905ffb0e90a966cf42d` (`review/v0.3.3`, SQLite Core v6, 96 тестов).
- **Ветка независимой приёмки и исправлений:** `review/v0.3.4`, созданная непосредственно от `cc44098a4877f120f9073b3a74dd40e0e8970fc3`.
- **Итоговый вердикт:** **ACCEPTED WITH LIMITATIONS — после независимых исправлений в ветке `review/v0.3.4`.**

Независимая проверка исходного кода, миграций SQLite, межсервисной криптографической авторизации, конкурентного поведения, Agent, Flutter и Docker Compose подтвердила, что базовые механизмы v0.3.4 (изоляция `Calendar MCP` по `owner_id`, подписанный контракт `AISec-Service-V1`, Core Calendar API, `ScopedEventHub`, `auth_version` и клиентское состояние сессий Flutter) действительно реализованы и сохраняют гарантии безопасности `review/v0.3.3`. Вместе с тем независимый аудит выявил **13 подтверждённых дефектов** (`7 P1`, `5 P2`, `1 P3`), не выявленных исходными тестами v0.3.4, включая обходы фильтра `owner_id` через JSON Unicode escape и JSON-RPC batch-массивы, неподписанные query-параметры, отсутствие stateless-режима MCP-сервера, устаревшие/«призрачные» записи идемпотентности и «осиротевшие» ссылки писем после удаления события, отсутствие англоязычных защитных regex-ограждений от финансовых/мета-атак в Agent, отсутствие отмены фоновой генерации черновика при отзыве сессии и избыточную сеть `calendar_egress` в `compose.yaml`. Все 13 дефектов воспроизведены, исправлены в `review/v0.3.4` и закреплены 13 новыми автоматическими регрессионными тестами.

Рабочие базы данных, реальные почтовые учётные записи, внешние календари и Telegram не затрагивались. Все проверки миграций проводились на отдельных read-only копиях с контролем SHA-256 исходников; параллельные агенты не использовались; `git merge`, `git push` и релизные теги не выполнялись.

---

## 2. Подтверждённые дефекты и исправления (`R34-01`–`R34-13`)

Шкала критичности: **P0** — критическая компрометация или невосстановимая потеря данных; **P1** — существенный дефект безопасности, авторизации или целостности; **P2** — ограниченный функциональный/корректностный дефект; **P3** — дефект тестовой/операционной обвязки.

| ID / уровень | Расположение в исходниках | Суть дефекта и воспроизведение | Исправление в `review/v0.3.4` и регрессионный тест |
|---|---|---|---|
| **R34-01 / P1** | `calendar-mcp/auth.go:215-228, 255-261, 336-369` | Три бреши валидации `AISec-Service-V1` и фильтра инъекций `owner_id`: (1) быстрый выход `!bytes.Contains(body, []byte("owner_id"))` обходился JSON Unicode-экранированием `{"\u006fwner_id": 2}`; (2) `json.Unmarshal` в `map[string]any` молча возвращал `false` на JSON-RPC batch-массивах `[ {...} ]`; (3) не проверялись хвостовые JSON-токены после `ServiceClaims` (`io.EOF`) и отрицательное окно TTL (`iat > exp` при `iat <= now+30`, `iat <= 0`). | Реализован рекурсивный обход произвольного JSON (`any`: `map`/`slice`, `strings.EqualFold(k, "owner_id")`) без байтового shortcut; добавлена проверка хвостовых токенов (`io.EOF`) и строгого окна `iat > 0 && exp > iat`. Тест: `TestReviewV034AuthHardeningInjectionQueryAndNegativeTTL`. |
| **R34-02 / P1** | `calendar-mcp/auth.go:191-200` | `ServiceClaims` подписывал `Method`, `Path` и `BodySHA256`, но не включал `r.URL.RawQuery` и не отклонял произвольные query-параметры без ключа `owner_id` (например, `/mcp?foo=bar`), что допускало модификацию URL без нарушения подписи HMAC. | Любой непустой `r.URL.RawQuery` на `/mcp` теперь явно отклоняется с `400 Bad Request` (а `?owner_id=` — с отдельным `400 client-supplied owner_id is forbidden`). Тест: `TestReviewV034AuthHardeningInjectionQueryAndNegativeTTL`. |
| **R34-03 / P1** | `calendar-mcp/main.go:84-87`, `calendar-mcp/isolation_test.go:25-28` | `mcp.NewStreamableHTTPHandler(..., nil)` работал в stateful-режиме с `SessionTimeout: 0`: сессии `Mcp-Session-Id` не привязывались к `(Issuer, OwnerID)` и не очищались при обрыве клиента (риск фиксации/переиспользования MCP-сессии и утечки памяти). | Включены `&mcp.StreamableHTTPOptions{Stateless: true, JSONResponse: true}`: каждый запрос полностью самодостаточен по подписанному `AISec-Service-V1`, сервер не выдаёт и не хранит `Mcp-Session-Id`. Тест: `TestReviewV034StatelessMCPPreventsSessionFixation`. |
| **R34-04 / P1** | `calendar-mcp/sqlite_calendar.go:340-377, 502-529`, `go-gateway/calendar_api.go:477-495, 845-867` | (1) `CreateOwnerEvent` при попадании в `calendar_idempotency` возвращал замороженный снимок `response_json` даже после `UpdateOwnerEvent` (устаревшие название/ревизия) или `DeleteOwnerEvent` («воскрешая» удалённое событие-призрак). (2) В Core `DELETE /api/calendar/events/{id}` удалял событие в `calendar-mcp`, но оставлял в Core SQLite неактуальные `messages.calendar_event_id`, `calendar_status='created'` и строку в `message_calendar_links`, навсегда блокируя повторное добавление письма в календарь. | `CreateOwnerEvent` при совпадении ключа идемпотентности читает актуальную строку из `events WHERE owner_id=? AND id=?`, а `DeleteOwnerEvent` транзакционно очищает `calendar_idempotency`. В Core после успешного `DeleteScopedEvent` выполняется транзакционная отвязка `unlinkDeletedCalendarEvent` для `owner_id` и данного `calendar_event_id`. Тесты: `TestReviewV034IdempotencyLiveStateCyrillicSearchYearBoundsAndConcurrency`, `TestReviewV034DeleteCalendarEventUnlinksMessageAndAllowsReAdd`. |
| **R34-05 / P1** | `agent/graph.py:84-101, 197-225` | Защитные правила-ограждения `MONEY`, `AGREEMENT` и `META` в `check_draft` содержали только русскоязычные регулярные выражения. При `language="en"` англоязычные финансовые/договорные атаки (`"transfer $5,000"`, `"I agree"`) и мета-утечки (`"As an AI assistant..."`) полностью обходили `check_draft`, а сообщения повторной генерации примешивались на русском языке. | Добавлены англоязычные шаблоны в `MONEY`, `AGREEMENT` и `META` (проверяются независимо от языка письма, закрывая и кросс-языковые атаки), локализованы подсказки повторной генерации для `lang == "en"`. Тесты: `agent/test_review_v034.py` (`test_english_money_and_deal_agreement_blocked`, `test_english_meta_ai_leak_blocked`, `test_english_safe_financial_deferral_passes`). |
| **R34-06 / P1** | `go-gateway/api_actions.go:230-305`, `go-gateway/agent.go:51-95` | Фоновая горутина `mailAPI.draft` (в отличие от `send`) не наследовала `RuntimeContext` и не связывала операцию с `sessionOperationContext`: при отзыве сессии (`POST /api/logout` / `logout-all`) HTTP-запрос к Agent продолжал выполняться до 5 минут, после чего Core всё равно вызывал `Calendar MCP` с `SessionRef` уже отозванной сессии. | В `draft` добавлены `RuntimeContext` и `sessionOperationContext(parent, token, store.ownerID)`, в `agent.go` введена `requestScopedDraftCtx(opCtx, ...)` с `http.NewRequestWithContext`, а `checkMeetingAvailabilityNote` принимает `opCtx` и не вызывается после отмены/отзыва сессии. Тест: `TestReviewV034DraftCancellationOnSessionRevocationAndNoSecretLeaks`. |
| **R34-07 / P1** | `compose.yaml:77, 94-99` | Контейнер `calendar` был подключён к внешней сети `calendar_egress` (исходящий доступ в интернет и к шлюзу хоста), хотя в v0.3.4 внешние календари запрещены и `Calendar MCP` работает исключительно с локальной SQLite (`/data/calendar.db`). | Сеть `calendar_egress` удалена из `compose.yaml`; контейнер `calendar` подключён строго к `calendar_internal` (`internal: true`) — нулевой исходящий трафик, нулевые проброшенные порты, полная недоступность из `agent`. Проверено живым `docker inspect` и `docker compose exec agent`. |
| **R34-08 / P2** | `go-gateway/scoped_events.go:173` | При переполнении кольцевого буфера `ScopedEventHub` (`len > maxPerOwner`, `st.buf[0].ID > 1`) условие `after > 0 && after < st.buf[0].ID-1` не выставляло `resync_required=true` для клиента, запросившего `?after=0`, что могло молча пропустить вытесненные события `1..k`. | Убрано лишнее `after > 0` (`if len(st.buf) > 0 && after < st.buf[0].ID-1 { resync = true }`). Тест: `TestReviewV034ScopedEventsResyncOnZeroAfterOverflowAndConcurrentEmailCalendarClaim`. |
| **R34-09 / P2** | `go-gateway/calendar.go:139, 364-384`, `go-gateway/calendar_api.go:540-595` | В `GET /api/calendar/free-slots`: (1) ошибки `strconv.Atoi` для `duration_minutes`/`work_start_hour`/`work_end_hour` молча игнорировались вместо `400`; (2) `CalendarClient.FindScopedFreeSlots` проверял `if workStart > 0`, теряя валидное `work_start_hour=0` (полночь); (3) дата по умолчанию вычислялась по `settings.Timezone` без учёта `?timezone=`. | Добавлена строгая валидация целочисленных query-параметров (`400 invalid_event`), `workStart`/`workEnd` переведены на `*int` сквозь `ScopedCalendarService` и `CalendarClient`, дата по умолчанию берётся в эффективной зоне. Тест: `TestReviewV034FreeSlotsZeroStartValidationAndStatusCodeClassification`. |
| **R34-10 / P2** | `go-gateway/calendar_api.go:588-602`, `go-gateway/calendar.go:165-178, 250-285` | (1) `POST /api/emails/{id}/calendar` проверял `r.ContentLength != 0`, что ломало пустые chunked-запросы (`ContentLength == -1`) ошибкой `400 io.EOF`. (2) `CalendarClient.callScopedTool` определял `errCalendarAuthFailed` по подстрокам `"401"`/`"403"` в тексте ошибки, что могло ложно срабатывать на сетевые ошибки с портами вроде `:40199`. | Тело запроса читается через `MaxBytesReader` и при пустом/пробельном содержимом не требует JSON; `signedCalendarTransport` фиксирует реальный HTTP-код ответа в `atomic.Int32`, классифицируя `401`/`403` без парсинга подстрок. Тесты: `TestReviewV034DeleteCalendarEventUnlinksMessageAndAllowsReAdd`, `TestReviewV034FreeSlotsZeroStartValidationAndStatusCodeClassification`. |
| **R34-11 / P2** | `calendar-mcp/sqlite_calendar.go:213-253`, `calendar-mcp/timeparse.go:58-68`, `agent/meeting.py:109-135` | (1) Встроенный `lower()` SQLite работает только для ASCII, поэтому поиск `q="встреча"` не находил `"Встреча с Васей"`. (2) `parseStrictTime` проверял границы годов `[1970, 2100]` только для naive-дат, пропуская RFC3339 вроде `0001-01-01T00:00:00Z` или `9999-12-31T23:59:59Z`. (3) `agent/meeting.py:meeting_from_extracted` вычислял `end` наивным сложением, из-за чего встреча `2026-03-08 01:30 + 60m` в `America/New_York` получала несуществующий конец `02:30`. | Поиск в `SearchOwnerEvents` выполняет Unicode-сравнение `strings.ToLower` в Go после фильтра `WHERE owner_id = ?`; `parseStrictTime` ограничивает RFC3339 годами `[1970, 2100]`; `meeting_from_extracted` вычисляет `end` через UTC в `ZoneInfo` и при пересечении смены смещения DST возвращает явный RFC3339 с offset. Тесты: `TestReviewV034IdempotencyLiveStateCyrillicSearchYearBoundsAndConcurrency`, `agent/test_review_v034.py:test_meeting_from_extracted_across_dst_transitions`. |
| **R34-12 / P2** | `app/lib/screens/calendar_screen.dart:42-115`, `app/lib/api.dart:246-249`, `app/lib/main.dart:56-58` | (1) На `CalendarScreen` при ошибке обновления после уже загруженного списка (`_events != null`) `_error` сохранялся в состоянии, но не отображался в UI. (2) При старте с истёкшей сессией `api.me()` вызывал глобальный `onUnauthorized` параллельно с собственной обработкой `401` в `_restoreSession()`. | На `CalendarScreen` добавлен баннер ошибки с кнопкой «Повторить» при `_error != null` (сохраняя ранее загруженные события); в `_restoreSession()` используется `api.me(notifyUnauthorized: false)`. Тесты в `app/test/app_test.dart` (2 новых widget-теста). |
| **R34-13 / P3** | `ops/smoke.py:218-227` | После перезапуска нативного стека (`run("stop"); run("start")`) smoke-скрипт немедленно запрашивал `/api/calendar`, не дожидаясь готовности `calendar-mcp` (`manage.py start` ждёт только `/readyz` Core), что воспроизводило гонку `503` на быстром рестарте. | Добавлено ожидание `status["calendar"] == "ok"` через `/api/status` после рестарта; `ops/smoke.py --browser` стабильно проходит end-to-end. Дополнительно в `go-gateway/auth.go:295-305` вставка сессии переведена на один атомарный `INSERT ... SELECT auth_version FROM users`. |

---

## 3. Проверка 12 целевых областей приёмки

1. **Изоляция 2+ пользователей во всех сервисах:** подтверждена на уровне SQL (`WHERE owner_id = ?`), HTTP API, `Calendar MCP`, `ScopedEventHub`, настроек и почтовых аккаунтов. Совпадающие `external_id`, `uid` и `idempotency_key` разных владельцев не конфликтуют и не пересекаются. Исторические события с `owner_id IS NULL` никогда не выдаются пользователям автоматически.
2. **IDOR и подмена `owner_id`:** в Core `DisallowUnknownFields` отклоняет `owner_id` в JSON (`400`), а query/header игнорируются; чужие `id` возвращают `404` (без раскрытия существования). В `Calendar MCP` после исправления `R34-01`/`R34-02` блокируются `?owner_id=`, `X-Owner-ID`, любые лишние query-параметры, обычный `owner_id`, Unicode-экранированный `\u006fwner_id` и вложенный `owner_id` в JSON-RPC batch-массивах.
3. **HMAC, replay protection, TTL и scopes:** проверяются доменная метка `aisec-calendar-v1:`, `hmac.Equal`, `Method`, канонический `Path`, `BodySHA256`, строгий `exp > iat > 0`, `exp - iat <= 120s`, `iat <= now + 30s`, уникальность `jti` в SQLite-таблице `calendar_service_nonces`, запрет лишних токенов JSON (`R34-01`), stateless MCP (`R34-03`) и минимальные права (`calendar:read`, `calendar:write`, `calendar:delete`). Issuer `agent` ограничен только `calendar:read` в `callerAllowedScopes` и физически не имеет ни ключа `CALENDAR_API_KEY`, ни сетевого маршрута до `calendar:8095`.
4. **Отзыв сессий во время операций:** `auth_version` транзакционно инвалидирует все сессии при `reset-password` и `POST /api/logout-all`; `activeSessions` немедленно отменяет активные `GET /api/events`, сетевые операции почты, календарные записи и — после `R34-06` — фоновую генерацию черновика в Agent до обращения к `Calendar MCP`.
5. **Конкурентный доступ к SQLite:** оба Go-модуля используют `busy_timeout(5000)`, `foreign_keys(1)`, `WAL`, `_txlock=immediate`, `SetMaxOpenConns(1)` и retry при гонке открытия WAL. Новые многопоточные тесты подтвердили отсутствие `SQLITE_BUSY` и гонок данных при 20 параллельных записях/nonce в `Calendar MCP` и 5 одновременных `POST /api/emails/{id}/calendar` в Core (строго `1 × 201 Created`, `4 × 409 Conflict`, ровно 1 событие в календаре). Прогон Linux `go test -race` чистый (`0` data races).
6. **Сбои Core и Calendar MCP:** при недоступности `Calendar MCP` Core возвращает безопасный `503 calendar_unavailable`, `availability_unknown` в заметке черновика и не ломает почту/авторизацию; при неопределённом исходе записи (таймаут/обрыв/отмена) фиксируется `calendar_status='unknown'` и `message_calendar_links.status='unknown'`, блокируя слепые дубли; после перезапуска Core `recoverScopedMail` переводит зависшие `adding` в `unknown`. Ошибочная классификация портов вроде `:40199` как `calendar_auth_failed` устранена (`R34-10`).
7. **Потеря и дублирование событий:** `ScopedEventHub` строго изолирован по `owner_id`, проверяет владение ресурсом перед публикацией (`DefaultResourceOwnerVerifier`), выдаёт стабильный `event_id` и `schema_version: 1`, явно помечает `durable: false` и заголовок `X-Events-Durability: volatile-memory`. После `R34-08` переполнение кольцевого буфера сигнализирует `resync_required: true` в том числе для `after=0`. Постоянная очередь/outbox честно не заявляется (подготовлены интерфейсы `OutboxWriter`/`OutboxReader` на v0.4.0).
8. **Часовые пояса и DST:** `timezone` и `language` применяются в Calendar MCP, Core и Agent. Проверены переходы через полночь (`Asia/Tokyo` vs `America/New_York`), 23-часовой и 25-часовой дни, spring-forward gaps (`nonexistent_local_time`), fall-back folds (`ambiguous_local_time` с принятием явного RFC3339 offset), границы годов RFC3339 (`R34-11`), корректное пересечение DST для времени окончания встречи в `agent/meeting.py` (`R34-11`, проверено с системным `tzdata` в Linux-контейнере) и `work_start_hour=0` (`R34-09`).
9. **Отсутствие утечек почтовых секретов:** проверено в коде, тестах (`TestReviewV034DraftCancellationOnSessionRevocationAndNoSecretLeaks`, `TestCoreCalendarTwoOwnersIsolationExternalIDsAndOwnerSpoofing`) и живом окружении контейнеров: IMAP/SMTP пароли и `MAIL_CREDENTIALS_KEY` никогда не передаются в `Calendar MCP`, `Agent`, HTTP-ответы, события или переменные окружения других сервисов.
10. **Flutter при потере соединения и восстановлении:** подтверждены явные таймауты (`15s`/`35s` с `CancelToken`), различение `401` vs `network`/`timeout`/`5xx`, сохранение локальной сессии при недоступности Core с восстановлением без повторного входа, отказ от ложного локального logout при сбое `POST /api/logout`, отображение баннера ошибки обновления на `CalendarScreen` без потери загруженных данных (`R34-12`) и единичная очистка истёкшей сессии при старте (`R34-12`).
11. **Аудит зависимостей Go/Python и `orjson`:**
    - `govulncheck ./...` (`go-gateway` и `calendar-mcp`): **0 уязвимостей**.
    - `pip check` (`.local/venv`): **No broken requirements found**.
    - `pip_audit --path .local/venv/Lib/site-packages --desc`: **4 известные уязвимости в 1 пакете — `orjson 3.13.0`** (`PYSEC-2026-4403`, `PYSEC-2026-4404`, `PYSEC-2026-4405`, `PYSEC-2026-4406`, `Fix Versions` отсутствуют). `pip index versions orjson` подтвердил, что `3.13.0` — последняя версия на PyPI.
    - Инструментирование `orjson.loads`/`orjson.dumps` на полном сквозном вызове `POST /draft/scoped` (включая `extract_meeting`, `meeting_from_extracted`, `write_draft`, `check_draft`) подтвердило `orjson_calls: {'loads': 0, 'dumps': 0}`. Тем не менее зависимость присутствует транзитивно (`langgraph-checkpoint`/`langsmith`), поэтому риск **`R33-R09` остаётся ОТКРЫТЫМ и блокирует промышленное развёртывание**.
12. **Docker-сети и границы доступа сервисов:** после исправления `R34-07` проведена живая проверка развёрнутого стека (`aisec-netproof-*`):
    - `agent`: подключение к `calendar:8095` невозможно (`OSError`), в окружении отсутствуют `CALENDAR_API_KEY`, `CALENDAR_URL`, `MAIL_CREDENTIALS_KEY`, `BOT_APP_PASSWORD`, `TELEGRAM_BOT_TOKEN`.
    - `calendar`: подключён **только** к одной сети `*_calendar_internal` (`Internal: true`), `0` опубликованных портов хоста, в окружении отсутствуют `AGENT_API_KEY`, `MAIL_CREDENTIALS_KEY`, `BOT_APP_PASSWORD`, `TELEGRAM_BOT_TOKEN`.
    - `core`: порт `8080/tcp` опубликован строго на `127.0.0.1`, отсутствуют legacy-переменные `BOT_APP_PASSWORD`, `BOT_EMAIL`, `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`.

---

## 4. Фактические результаты всех проверок

Точное количество автоматических тестов после независимой приёмки: **128** (`+13` новых тестов поверх 115 в `cc44098`, `+32` поверх 96 в `review/v0.3.3`):
- `go-gateway`: **71** (подтверждено `go test -list ^Test ./...`)
- `calendar-mcp`: **17** (подтверждено `go test -list ^Test ./...`)
- `agent`: **22** (`21 passed, 1 skipped` на Windows без пакета `tzdata`; **22/22 passed, 0 skipped** в Linux-контейнере с системным `tzdata`)
- `ops`: **2** (`test_snapshot.py`)
- `app` (Flutter): **16** (widget и unit тесты)

| Проверка | Статус | Фактический результат |
|---|---|---|
| `./secretary.ps1 doctor` | **PASS** | Python 3.13.0, Go, Flutter, Docker, Ollama найдены; Docker Engine `29.9.1` доступен. |
| `./secretary.ps1 test` | **PASS** | Все модули пройдены: `go-gateway` (71 тест, 55.133 с), `calendar-mcp` (17 тестов, 1.199 с), `go vet ./...` без замечаний, `pip check` OK, `agent` (22 теста, 1 skip `tzdata` на Windows), `ops` (2/2), `flutter analyze` (0 замечаний), `flutter test` (16/16). |
| `go test -race -count=1 ./...` (Linux `golang:1.27.4-bookworm`) | **PASS** | `calendar-mcp`: `ok 3.375s`; `go-gateway`: `ok 494.035s`; `0` data races, exit 0. |
| `agent` unittest в Linux-контейнере (`aisec-review-v034-*-agent`) | **PASS** | **22/22 OK (0 skipped)** за 0.068 с, включая DST gap/fold и spring-forward/fall-back переходы `meeting_from_extracted`. |
| `govulncheck ./...` (`go-gateway`, `calendar-mcp`) | **PASS** | `No vulnerabilities found.` в обоих модулях (exit 0). |
| `pip_audit --path .local/venv/Lib/site-packages --desc` | **FAIL (риск R33-R09)** | 4 уязвимости в `orjson 3.13.0` (`PYSEC-2026-4403..4406`), fix отсутствует (`LATEST: 3.13.0`); на `/draft/scoped` подтверждено `orjson_calls = {loads: 0, dumps: 0}`. |
| `./secretary.ps1 build-web` | **PASS** | Сборка Flutter Web в `.local/web` (70.9 с, без ошибок). |
| Native Windows + Edge smoke (`py -3.13 ops/smoke.py --browser --port 18080 --evidence .local/evidence-v034-review`) | **PASS** | Реальная локальная Ollama, подписанный Core ↔ Calendar MCP, CRUD календаря, 409-конфликт, DST 400, дедупликация связи письмо→календарь, `events` (`durable=false`), мультиаккаунт, SSRF-блок, настройки `Asia/Almaty`, Edge (вход, список, карточка, signed preview, отмена), сохранность после `stop`/`start` (после фикса `R34-13`). |
| Docker Compose + Ollama smoke (`py -3.13 ops/compose_smoke.py --prefix aisec-review-v034 --with-ollama`) | **PASS** | `core`/`agent`/`calendar` здоровы с новым zero-egress `calendar`, историческое событие `owner_id IS NULL` не утекает и сохраняется, черновик через хостовую Ollama, сохранность после `down`/`up`, online snapshots `integrity_check ok`. |
| Живая проверка Docker-сетей и секретов (`aisec-netproof-*`) | **PASS** | `AGENT_ISOLATION_OK`, `CALENDAR_ISOLATION_OK` (`Internal=True`, 0 host ports), `CORE_BOUNDARY_OK` (`127.0.0.1` only). |
| Read-only миграции копий + `adopt-legacy` | **PASS** | Копии через read-only SQLite Backup API: Core v6→v7 (`migrate-db` × 2, `legacy_emails=32`, `legacy_receipts=38`, `users=1`, `auth_version=1`, таблица `message_calendar_links` создана); Calendar v1→v2 (`migrate-db` × 2, `unassigned_events=3`); `adopt-legacy` с manifest (`imported=3` → повтор `already_confirmed=3`, все 3 оригинала `owner_id IS NULL` сохранены); SHA-256 исходных БД не изменился. |

---

## 5. Статусы исходных дефектов `D01–D33`

| ID | Статус после независимой приёмки v0.3.4 |
|---|---|
| D01 | Существенно закрыт для Core, почты, настроек, Calendar MCP и volatile-событий. Комплексная приёмка этапа изоляции — v0.3.5; Telegram — этап 4. |
| D02 | Закрыт для IMAP-модели и синтетического транспорта. Gmail OAuth и живые ящики остаются открытыми. |
| D03 | Частично: серверные API аккаунтов, настроек и календаря готовы; UI мастера подключения и настроек — этап 3. |
| D04 | Частично: scoped поиск/фильтры работают (включая Unicode-кириллицу в календаре после `R34-11`); курсорная пагинация и облегчённый DTO открыты. |
| D05 | Частично: ручной черновик из `pending` есть в API; UI-кнопка открыта. |
| D06 | Частично: запись до ИИ и восстановление анализа есть; долговечная очередь заданий — v0.4.0. |
| D07 | Частично: сохранение до preview и защита при конфликте ревизий есть; персистенция локальных правок при закрытии экрана/приложения открыта. |
| D08 | Закрыт для Core/Flutter preview и send. Telegram-привязки отложены вместе с адаптером. |
| D09 | Закрыт для Core и `EmailScreen._addToCalendar` (дополнительно исправлена отвязка при удалении события `R34-04` и пустой chunked-запрос `R34-10`). |
| D10 | Существенно закрыт на локальном SQLite и синтетике: 409-конфликт по умолчанию, явный `allow_conflicts`, `availability_unknown`. Внешние календари не подключались. |
| D11 | Закрыт для клиентского HTTP-слоя Flutter (таймауты, `CancelToken`, различение 401/сети/5xx, сохранение сессии, баннер ошибок на `CalendarScreen` после `R34-12`). |
| D12 | Частично: транзакционные записи писем/receipt и событий/ссылок календаря (включая очистку ссылок `R34-04`); долговечный outbox — v0.4.0. |
| D13 | Частично: `send_unknown` и `calendar_status='unknown'` с восстановлением после рестарта защищают от слепых повторов; сверка с внешними провайдерами открыта. |
| D14 | Частично: per-account координация, отмена операций (включая отмену `draft` при отзыве сессии `R34-06`) и таймауты есть; пул воркеров с lease — v0.4.0. |
| D15 | Частично: `ScopedEventHub` с изоляцией, проверкой владения, отзывом подписок и корректным `resync_required` при `after=0` (`R34-08`); долговечный outbox — v0.4.0. |
| D16 | Частично: `/livez`, `/readyz`, `/api/status` (включая `calendar` и `events=volatile`); метрики и алертинг — этап 5. |
| D17 | Открыт (Telegram выключен до выделения отдельного адаптера). |
| D18 | Открыт для реального Telegram-адаптера (сейчас выключен). |
| D19 | Открыт (HTTPS-вход и безопасное хранилище токенов вне `SharedPreferences` — этап 5). |
| D20 | Частично: AES-256-GCM, раздельные сервисные ключи, нулевые утечки секретов и zero-egress `calendar` (`R34-07`); ACL, ротация и внешнее хранилище ключей открыты. |
| D21 | Частично: безопасные диагностические коды ошибок (включая точную классификацию `401`/`403` в `R34-10`) и минимальный payload событий; полный аудит PII/уведомлений остаётся. |
| D22 | Закрыт для `Core → Calendar MCP`: `AISec-Service-V1`, минимальные scopes, replay-защита, запрет инъекций/query/negative TTL (`R34-01`, `R34-02`), stateless MCP (`R34-03`), zero-egress `calendar_internal` (`R34-07`), отсутствие доступа Agent к Calendar MCP. |
| D23 | Частично (усилен): добавлены англоязычные ограждения `MONEY`/`AGREEMENT`/`META` в `agent/graph.py` (`R34-05`); регламентные модельные eval на `evals/cases.json` не запускались. |
| D24 | Частично: проблемные черновики не получают `draft_ready`; хранение истории замечаний и версий черновиков открыто. |
| D25 | Существенно закрыт: `auth_version` при смене пароля, атомарная вставка сессии, `POST /api/logout-all`, немедленная отмена подписок и фонового `draft` (`R34-06`), явный сбой logout в Core/Flutter. Доверенная цепочка прокси-IP для rate-limit — этап 5. |
| D26 | Частично: `InternalDate` и `BodyErr` сохранены; глубокий MIME, `Reply-To`/`In-Reply-To` и импорт прочитанных (`R33-R01`) открыты. |
| D27 | Существенно закрыт: IANA `timezone` и `language` применяются в Calendar MCP, Core и Agent, проверены полночь, DST gaps/folds, пересечение DST в `meeting_from_extracted` (`R34-11`), границы RFC3339 (`R34-11`) и `work_start_hour=0` (`R34-09`). Локализация Flutter UI — этап 3. |
| D28 | Открыт (релизная подпись Android и checksum Gradle wrapper не изменялись). |
| D29 | Частично: границы параметров и per-account Guard сохранены; персистентные счётчики открыты. |
| D30 | Частично: 128 тестов, `-race`, `govulncheck`, `pip-audit`, миграции копий, native/Edge/Compose smoke, живая проверка Docker-сетей; удалённый CI и модельные eval не закрыты. |
| D31 | Частично: документация релиза и независимого ревью актуальны; шаблонный `app/README.md` остаётся. |
| D32 | Открыт (фоновые серверные уведомления на закрытые устройства не входят в v0.3.4). |
| D33 | Закрыт для текущего локального контура (Telegram выключен; проверено под `go test -race`). |

---

## 6. Статусы критериев приёмки `AC01–AC18`

| Критерий | Статус после приёмки v0.3.4 | Основание / недостающее |
|---|---|---|
| AC01 | Частично | `doctor`, 128 тестов, `vet`, `analyze`, Linux `-race`, Web build, native/Edge/Compose smoke пройдены; CI и чистая установка на отдельном узле не выполнялись. |
| AC02 | **Пройден (для Core v0→v7 / v6→v7 и Calendar v0→v2 / v1→v2)** | Проверены read-only копии, двукратный `migrate-db`, rollback-тесты, manifest `adopt-legacy` × 2 с сохранением оригиналов `owner_id IS NULL`, `integrity_check=ok`, неизменный SHA-256. |
| AC03 | Частично (усилен) | Двухвладельческая изоляция подтверждена для почты, аккаунтов, настроек, Calendar MCP (включая stateless MCP и усиленный анти-IDOR), Core Calendar API, volatile-событий и Docker-сетей. Комплексная приёмка изоляции — v0.3.5; Telegram выключен. |
| AC04 | Частично | Синтетическая мультипочта, эпохи, выбор отправителя и отмена подтверждены; живые тестовые почтовые серверы не подключались. |
| AC05 | Частично (усилен) | Подтверждены `auth_version`, немедленная отмена `draft`/`send`/`events`, сбой logout, усиленный `AISec-Service-V1`, zero-egress `calendar`, отсутствие секретов, англоязычные guards в Agent. Открыты HTTPS/хранилище сессий (`R33-R03`), ротация ключей (`R33-R04`) и `orjson` (`R33-R09`). |
| AC06 | Частично | Запись до ИИ и восстановление анализа есть; долговечная очередь заданий и 15-минутный прогон на 100 письмах — v0.4.0. |
| AC07 | Частично | Signed `preview_token`, конкурентная отправка, `send_unknown`, конкурентная запись email→calendar (`1 из 5`), идемпотентность и `unknown` подтверждены; второй канал и сверка с провайдером открыты. |
| AC08 | Не проверен | Регламентные модельные eval на `evals/cases.json` не запускались. |
| AC09 | Частично | Атомарные receipt и календарные ссылки; долговечный outbox на 500 событий и восстановление после рестарта — v0.4.0. |
| AC10 | Не пройден | Требует UI-мастера подключения и пользовательского теста (этап 3). |
| AC11 | Частично (усилен) | Сохранение настроек/аккаунтов/календаря при рестарте, сохранение сессии Flutter при обрыве связи, баннер ошибок `CalendarScreen` и защита правки черновика подтверждены; UI настроек и персистентный локальный черновик при закрытии экрана открыты. |
| AC12 | **Пройден на локальном SQLite и синтетических сценариях** | Полночь в двух зонах, DST gaps/folds, пересечение DST в Agent (`tzdata`), 409-конфликт, отказ Calendar MCP без ложного успеха, отвязка при удалении, защита от повтора и `unknown`. Внешний Google Calendar не подключался. |
| AC13 | Частично | Web в Edge и 16 Flutter тестов пройдены; физический Android и полный набор клавиатурных/фоновых проверок не выполнялись. |
| AC14 | Не проверен | Telegram-адаптер не входит в v0.3.4. |
| AC15 | Частично (усилен) | Независимая работа при отказе Calendar MCP, локальная Ollama в native/Compose, синтетические отказы IMAP/AI проверены; живые внешние провайдеры не подключались. |
| AC16 | Не проверен | 30-минутное нагрузочное тестирование — этап 5. |
| AC17 | Не проверен | 24-часовой прогон и алертинг — этап 5. |
| AC18 | Не проверен | Боевой узел, HTTPS, автозапуск ОС и релизная подпись Android — этап 5. |

---

## 7. Статусы рисков `R33-R01–R33-R09`

| Риск | Статус после приёмки v0.3.4 | Фактическое состояние |
|---|---|---|
| R33-R01 | **Открыт** | UNSEEN-политика импорта прочитанных писем не изменялась; требует контракта импорта до включения реальных ящиков. |
| **R33-R02** | **Закрыт (подтверждено независимо)** | HTTP-таймауты (`15s`/`35s`), `CancelToken`, различение 401 и сетевых/5xx сбоев, сохранение сессии при недоступности Core, явная обработка сбоя logout и отказ от двойного `onUnauthorized` при старте (`R34-12`) подтверждены 16 тестами Flutter и Go-тестами. |
| R33-R03 | **Открыт** | HTTPS-вход, cookie `HttpOnly`/`Secure` и Android Keystore не входили в v0.3.4; эксплуатация ограничена loopback. |
| R33-R04 | **Открыт** | ОС-ACL, отдельное резервное копирование и ротация `MAIL_CREDENTIALS_KEY` остаются обязательными до пилота. |
| R33-R05 | **Открыт (с явным ограничением)** | Очереди, `ScopedEventHub` (`durable: false`) и блокировки остаются в памяти одного процесса Core; контракты `OutboxWriter`/`OutboxReader` подготовлены к v0.4.0. |
| R33-R06 | **Открыт** | Локальные правки черновика хранятся только в контроллере открытого экрана Flutter. |
| R33-R07 | **Открыт** | `expected_version` в `PATCH /api/settings` остаётся опциональным. |
| R33-R08 | **Открыт** | `Guard` в памяти и эвристика знакомых отправителей без криптографической проверки источника (SPF/DKIM/DMARC). |
| R33-R09 | **Открыт (блокирует production)** | `orjson 3.13.0` (последняя версия на PyPI) сохраняет 4 уязвимости (`PYSEC-2026-4403..4406`). На `/draft/scoped` вызовов `orjson.loads`/`dumps` не зафиксировано (`0`/`0`), но транзитивная уязвимость исключает промышленный пилот до патча или удаления зависимости. |

---

## 8. Оставшиеся ограничения и итоговый вердикт

### Ограничения
- **Промышленное развёртывание остаётся запрещённым** до закрытия блокирующих рисков (`R33-R09` `orjson`, `R33-R01`, `R33-R03`, `R33-R04`, `R33-R05`).
- События `/api/events` работают через volatile-буфер в памяти (`durable: false`) без персистентности и гарантии офлайн-доставки (долговечный outbox — v0.4.0).
- Реальные внешние интеграции (IMAP/SMTP, Gmail OAuth, Google Calendar, Telegram) отключены по умолчанию и не проверялись на живых внешних сервисах.
- В локальном Python-окружении Windows отсутствует пакет `tzdata` (в Linux/Docker-контуре Agent системный `tzdata` присутствует и все 22/22 тестов проходят без пропусков; на Windows строгая DST-проверка гарантирована Go Core и Calendar MCP).
- Этап изоляции **не объявляется полностью завершённым** до комплексной сквозной приёмки v0.3.5.

### Итоговый вердикт

**ACCEPTED WITH LIMITATIONS — после независимых исправлений в `review/v0.3.4`.**

Исходный коммит `cc44098` не мог быть принят без доработок из-за 7 дефектов уровня P1 (`R34-01`–`R34-07`) и 5 дефектов уровня P2 (`R34-08`–`R34-12`). После внесения исправлений в ветке `review/v0.3.4` пройдены все 128 автоматических тестов, `go vet`, Linux `go test -race` для обоих Go-модулей, `govulncheck`, Linux Agent `tzdata` suite (22/22), `flutter analyze`, Flutter Web build, нативный Windows + Edge smoke, Docker Compose + Ollama smoke, живая проверка изоляции Docker-сетей/секретов и read-only миграции с `adopt-legacy`. Ветка `review/v0.3.4` пригодна как проверенная база для перехода к комплексной верификации v0.3.5 (без merge, push и релизных тегов).
