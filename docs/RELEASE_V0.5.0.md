# AI Secretary v0.5.0 — User Flow & Product Experience

> Исторический отчёт для b80e2d9. Уточнения по первому запуску, совместимости API, сессиям Web, проверкам и критериям приведены в [независимой приёмке](REVIEW_V0.5.0.md). Для ручной сверки в review-ветке передавайте `expected_revision` вместе с `resolution`.


- **Дата выпуска:** 2026-12-21
- **Рабочая ветка:** `feature/v0.5.0-user-flow-settings`
- **Базовая проверенная ветка / коммит:** `review/v0.4.0` (`6df0a2e`)
- **Схемы SQLite:** Core `v9` (`go-gateway/v9_user_experience.go`), Calendar MCP `v2`
- **Автоматические тесты:** **179** (`go-gateway`: 103, `calendar-mcp`: 18, `agent`: 31, `ops`: 2, `app`: 25)
- **Статус готовности:** Продуктовый UX и пользовательские потоки реализованы и подтверждены в локальном контуре (Windows Native + Edge Web + Docker Compose + Ollama); промышленное развёртывание остаётся заблокированным открытыми рисками инфраструктуры (`R33-R03`, `R33-R04`, `AC16–AC18`).

---

## 1. Цель выпуска и ключевые изменения

Выпуск `v0.5.0` превращает проверенный в `review/v0.4.0` серверный контур (owner-scoped изоляция, SQLite Durable Jobs, Transactional Outbox, многопользовательский планировщик) в целостный пользовательский продукт без ослабления границ доверия:

1. **Последовательный User Flow (первый запуск → ежедневная работа):**
   - Первый запуск без CLI: на экране входа доступно создание первичного владельца (`GET /api/setup/status`, `POST /api/setup/owner`, защищено проверкой пустой таблицы `users`).
   - 5-шаговый мастер настройки (`OnboardingScreen`):
     1. Профиль владельца (`display_name`).
     2. Язык интерфейса/ИИ (`ru`/`en`), IANA часовой пояс и тема (`system`/`light`/`dark`).
     3. Подключение первого почтового аккаунта с пресетами (`Яндекс`, `Mail.ru`, `Gmail IMAP`, `Custom IMAP/SMTP`) и живой проверкой соединения (`POST /api/accounts/{id}/test`).
     4. Интервал синхронизации, ИИ-предпочтения (`auto_analyze`, `reply_tone`, `extract_meetings`) и тихие часы.
     5. Запуск первичной синхронизации (`POST /api/accounts/{id}/sync`) и переход в рабочее пространство.
   - Адаптивная оболочка (`WorkspaceShell`): на широких экранах (`>= 840px`) — постоянная левая панель навигации с бейджами непрочитанных решений и активных/DLQ задач; на компактных экранах (`< 840px`) — нижняя `NavigationBar` из 5 разделов (`Почта`, `Календарь`, `Аккаунты`, `Задачи`, `Настройки`).

2. **14 функциональных категорий настроек (`SettingsScreen` — без декоративных переключателей):**
   - *Профиль пользователя* (`display_name`, повторный запуск мастера настройки).
   - *Внешний вид* (`system` / `light` / `dark` — живое переключение `MaterialApp.themeMode`).
   - *Язык и регион* (`ru` / `en` — живое переключение `MaterialApp.locale` + применение в Core, Agent и Calendar MCP).
   - *Часовой пояс* (быстрый выбор популярных IANA-зон + произвольная IANA-строка с серверной валидацией).
   - *Почтовые аккаунты* (сводка активных/подключённых аккаунтов и переход в менеджер).
   - *Синхронизация* (`sync.default_interval_seconds` — 60..3600 с).
   - *AI-параметры* (`auto_analyze`, `reply_tone`: `neutral`/`formal`/`friendly`/`concise`, `signature` — реально применяются при генерации черновика в Core и Agent).
   - *Автоматизация* (`auto_sync_enabled` реально управляет планировщиком `scheduleMail`, `extract_meetings` управляет извлечением встреч в Agent, `require_send_confirmation` зафиксирован как неизменяемое `true` на сервере).
   - *Уведомления* (`notifications.enabled`, `urgent_only` — реально фильтруют `important` в `durableOutbox.read`).
   - *Тихие часы* (`quiet_hours_enabled`, `quiet_hours_start`, `quiet_hours_end` — реально подавляют `important` с учётом IANA часового пояса владельца, включая переход через полночь).
   - *Безопасность* (`POST /api/security/change-password` — смена пароля с ротацией токена и отзывом остальных сессий).
   - *Сессии и устройства* (`GET /api/sessions`, `DELETE /api/sessions/{id}`, «Выйти со всех устройств» `/api/logout-all`).
   - *Резервное копирование* (`GET /api/backup/status` — версия схемы/WAL/счётчики; `GET /api/backup/export` — экспорт конфигурации и метаданных аккаунтов в JSON **без секретов**).
   - *Информация о приложении и здоровье системы* (живой статус `GET /api/status`: Core, SQLite, Agent, Ollama, Calendar MCP, Durable Outbox).

3. **Менеджер почтовых аккаунтов (`AccountsScreen`):**
   - Добавление и редактирование нескольких IMAP/SMTP-аккаунтов с пресетами провайдеров.
   - Проверка подключения (`POST /api/accounts/{id}/test`) с раздельной диагностикой IMAP/SMTP.
   - Ручной запуск синхронизации (`POST /api/accounts/{id}/sync`), включение/отключение, выбор основного аккаунта (`is_default`), настройка интервала синхронизации.
   - Отображение состояния синхронизации, счётчиков и последней безопасной ошибки (`last_error`).
   - Архивирование (`POST /api/accounts/{id}/archive`) и безопасное безвозвратное удаление архивного аккаунта (`POST /api/accounts/{id}/purge` — требует `confirm: true`, архивного статуса и отсутствия активных/отправляемых задач).
   - Секреты строго write-only: пароли никогда не возвращаются API и не отображаются после сохранения.

4. **Почта, ИИ-анализ, устойчивые черновики и сверка отправки (`EmailsScreen`, `EmailScreen`, `DraftStore`):**
   - Категории (`Ждут решения`, `Все`, `Черновики`, `Срочные`, `Отправленные`, `Спам`), поиск, фильтр по почтовым аккаунтам, skeleton loading, empty/error states.
   - Индикаторы аккаунта, ревизии (`vN`), статуса ИИ-анализа, извлечённых встреч и подозрительности.
   - Персистентное локальное автосохранение черновиков (`DraftStore` в `SharedPreferences` с изоляцией по `(baseUrl, login, uid)` и очисткой при сохранении/отправке/перегенерации/выходе) — **закрывает риск `R33-R06`**.
   - Явное сохранение с оптимистичным контролем версий (`expected_revision`), возможность ручного черновика, предпросмотр с подписанным `preview_token` и обязательным подтверждением отправки.
   - Панель ручной сверки для писем в статусе `send_unknown` (`POST /api/emails/{id}/reconcile`: подтвердить как `sent` или вернуть в `draft_ready` после проверки папки «Отправленные»).

5. **Интерактивный календарь (`CalendarScreen`):**
   - Просмотр на 7 / 14 / 30 дней, поиск по событиям, отображение IANA часового пояса владельца.
   - Создание, редактирование и удаление событий (`POST /api/calendar/events`, `PATCH /api/calendar/events/{id}`, `DELETE /api/calendar/events/{id}`).
   - Живая проверка календарных конфликтов (`POST /api/calendar/conflicts`) и подбор свободных окон (`POST /api/calendar/free-slots`) прямо в диалоге события.

6. **Мониторинг Durable Jobs и Outbox (`JobsScreen`):**
   - Карточки сводки (активные, в очереди, повторы, завершённые, ошибки, DLQ), список активных воркеров с heartbeat.
   - Фильтрация по статусам, просмотр истории попыток (`GET /api/jobs/{id}`), понятные русские/английские объяснения кодов ошибок (`humanErrorCode`, включая `send_unknown`, `calendar_unavailable`, `agent_unavailable` и др.), безопасная отмена (`POST /api/jobs/{id}/cancel`).
   - Вкладка доставок Transactional Outbox (`GET /api/events/deliveries`).
   - Внутренние `lease_token`, секреты и приватные payload не передаются и не отображаются.

---

## 2. Изменения схемы SQLite и API

### Миграция Core SQLite `v8 → v9` (`go-gateway/v9_user_experience.go`)
- Добавлены колонки в `user_settings`:
  - `display_name TEXT NOT NULL DEFAULT ''`
  - `theme_mode TEXT NOT NULL DEFAULT 'system'`
  - `onboarding_completed INTEGER NOT NULL DEFAULT 0`
  - `automation_json TEXT NOT NULL DEFAULT '{}'`
- Добавлена колонка в `sessions`:
  - `device_label TEXT NOT NULL DEFAULT ''`
- Миграция полностью транзакционная, идемпотентная, сохраняет все существующие пользовательские и исторические данные (проверено на `v0→v9`, `v6→v9` и `v8→v9` с откатом).

### Новые и расширенные эндпоинты Core
| Метод и путь | Назначение и безопасность |
|---|---|
| `GET /api/setup/status` | Публичный статус инициализации (`initialized`, `multi_user_enabled`, `version`) без раскрытия логинов/секретов. |
| `POST /api/setup/owner` | Создание первого владельца **только** при пустой таблице `users` (иначе `409 setup_already_initialized`). |
| `GET /api/sessions` | Список активных (неистёкших) сессий текущего владельца с меткой устройства и флагом `current` (без `token_hash`). |
| `DELETE /api/sessions/{id}` | Отзыв конкретной сессии текущего владельца (чужая сессия → `404`). |
| `POST /api/security/change-password` | Смена пароля после проверки текущего, ротация токена текущей сессии и отзыв всех остальных сессий владельца. |
| `PATCH /api/settings` | Расширено секциями `profile`, `appearance`, `onboarding_completed`, `automation`; отклоняет `require_send_confirmation: false` (`400`). |
| `POST /api/accounts/{id}/purge` | Безопасное удаление архивного аккаунта (`confirm: true`, запрещено при активных задачах или статусах `sending`/`send_unknown`). |
| `POST /api/emails/{id}/reconcile` | Ручное разрешение `send_unknown` → `sent` или `draft_ready` владельцем письма с записью в Outbox. |
| `GET /api/backup/status` | Диагностика БД владельца (schema version, WAL mode, integrity, счётчики ресурсов). |
| `GET /api/backup/export` | Безопасный экспорт настроек и метаданных аккаунтов владельца (без `imap_password_enc` / `smtp_password_enc` / `token_hash`). |

### Контракт Core → Agent (`POST /draft/scoped`)
- Добавлены опциональные поля `reply_tone` (`neutral`/`formal`/`friendly`/`concise`) и `extract_meetings` (`bool`, default `true`).
- `extra="forbid"` сохранён: любые посторонние поля (`owner_id`, секреты) по-прежнему отклоняются с `422 Unprocessable Entity`.

---

## 3. Перечень изменённых и добавленных файлов

### Backend Core (`go-gateway/`)
- **Новые:** `v9_user_experience.go`, `v5_user_flow_api.go`, `v5_user_flow_test.go`
- **Изменённые:** `migrations.go`, `settings.go`, `auth.go`, `api.go`, `api_actions.go`, `agent.go`, `durable_outbox.go`, `durable_runtime.go`, `durable_test.go`

### Python Agent (`agent/`)
- **Новые:** `test_v050_preferences.py`
- **Изменённые:** `server.py`, `graph.py`

### Flutter Client (`app/`)
- **Новые:** `lib/l10n.dart`, `lib/draft_store.dart`, `lib/screens/workspace_shell.dart`, `lib/screens/onboarding_screen.dart`, `lib/screens/accounts_screen.dart`, `lib/screens/jobs_screen.dart`, `lib/screens/settings_screen.dart`, `test/v050_user_flow_test.dart`
- **Изменённые:** `lib/main.dart`, `lib/ui.dart`, `lib/models.dart`, `lib/api.dart`, `lib/screens/login_screen.dart`, `lib/screens/emails_screen.dart`, `lib/screens/email_screen.dart`, `lib/screens/calendar_screen.dart`

### Инфраструктура и документация (`ops/`, `docs/`, `README.md`)
- **Изменённые:** `ops/verify_isolation.py`, `README.md`, `docs/ARCHITECTURE_CURRENT.md`
- **Новые:** `docs/RELEASE_V0.5.0.md`

---

## 4. Результаты проверок и тестирования

Проверки выполнены через `pwsh -File .\secretary.ps1 verify-durable --full` и финальный контрольный прогон `pwsh -File .\secretary.ps1 verify-durable` (после обновления ожидаемой версии схемы `8 → 9` и закрытия SQLite-дескриптора в `ops/verify_isolation.py`):

| Проверка | Результат | Детали |
|---|---|---|
| `secretary.ps1 doctor` | **PASS** | Python 3.13.0, Go 1.27.5, Flutter 3.50.0, Docker Engine, Ollama |
| `go-gateway` unit & integration tests | **PASS** | **103 / 103** (вкл. 7 новых `TestV050*`) |
| `calendar-mcp` tests | **PASS** | **18 / 18** |
| `agent` Python tests (`pip check` + unittest) | **PASS** | **31 / 31** в Linux-контейнере с `tzdata`; на Windows 30 ok + 1 skipped `tzdata` |
| `ops` snapshot tests | **PASS** | **2 / 2** |
| Flutter analyze (`--no-pub`) | **PASS** | **0 issues** |
| Flutter widget tests (`--no-pub`) | **PASS** | **25 / 25** (19 регрессионных + 6 новых сквозных сценариев `v050_user_flow_test.dart`) |
| `go vet` (`go-gateway`, `calendar-mcp`) | **PASS** | 0 предупреждений |
| Миграции SQLite + Backup/Restore | **PASS** | Core `v9` (`v0→v9`, `v6→v9`, `v8→v9`), Calendar `v2`, `integrity_check=ok`, `foreign_key_check=[]`, исторические копии не изменены |
| Принудительное аварийное завершение Core (`SIGKILL`) | **PASS** | Reclaim lease, 1 job / 2 attempts, Outbox replay/ACK, изоляция 3 нативных владельцев, WAL/integrity OK |
| Аудит зависимостей (`govulncheck`, `pip-audit`) | **PASS** | **0 уязвимостей** в Go (`go-gateway`, `calendar-mcp`) и Python (`.local/venv-v040`), `orjson` отсутствует |
| Сборка Flutter Web (`.local/web`) | **PASS** | Успешная сборка без новых внешних пакетов (`--offline --enforce-lockfile`) |
| Windows Native + Edge Browser + локальная Ollama | **PASS** | Вход, список писем, карточка, подписанный предпросмотр, отмена, рестарт, сохранность настроек/сессии |
| Docker Compose + локальная Ollama | **PASS** | Полный цикл сборки и проверки через `host.docker.internal` |
| Docker сетевые и секретные границы + Linux Agent | **PASS** | `AGENT_ISOLATION_OK`, `CALENDAR_ISOLATION_OK`, `CORE_BOUNDARY_OK`, `AGENT_LINUX_TZDATA_TESTS_OK` (31/31) |
| Go Race Detector (Linux `golang:1.27.4-bookworm`) | **PASS** | `go-gateway` (`570.9s`, 0 races) + `calendar-mcp` (`3.8s`, 0 races) |

---

## 5. Статусы критериев приёмки (`AC01–AC18`) и рисков

### Обновлённые статусы `AC01–AC18`
- **AC02:** **Пройден** (расширен до Core `v9` и Calendar `v2`, проверены `v0→v9`, `v6→v9`, `v8→v9`, backup/restore).
- **AC03:** **Пройден** (локальный multi-user контур без Telegram; 3 владельца изолированы во всех новых v0.5.0 API: `/api/sessions`, `/api/accounts/*/purge`, `/api/emails/*/reconcile`, `/api/backup/export`).
- **AC07:** **Усилен (частично)** — добавлен UI и серверный API ручной сверки `send_unknown` (`/api/emails/{id}/reconcile`) с сохранением обязательного подписанного `preview_token`; второй канал (Telegram) открыт.
- **AC09:** **Пройден** (одноузловой Core + Flutter; добавлен UI просмотра доставок Outbox и принудительное применение `quiet_hours`/`urgent_only` в IANA TZ).
- **AC10:** **Частично (значительно продвинут)** — реализован 5-шаговый мастер первого запуска (`OnboardingScreen`) и первичное создание владельца из UI; живое тестирование с реальным внешним пользователем и реальным IMAP/SMTP провайдером ещё не проводилось.
- **AC11:** **Пройден для Web/Desktop на синтетике** — добавлены 14 функциональных категорий настроек, живая тема/локаль и персистентный локальный черновик (`DraftStore`), переживающий закрытие экрана и перезагрузку.
- **AC12:** **Пройден на локальном SQLite** — добавлен полноценный интерактивный Calendar CRUD с проверкой конфликтов и свободных окон в UI.
- **AC13:** **Частично** — Flutter Web (Edge) и 25 виджет-тестов пройдены; физическое Android-устройство не тестировалось.
- **AC01, AC04, AC05, AC06, AC15:** Без регрессий (частично пройдены в локальном контуре).
- **AC08, AC14, AC16, AC17, AC18:** Не проверялись в рамках v0.5.0 (eval модели, Telegram-адаптер, 30-минутная/24-часовая нагрузка, production HTTPS/установка).

### Обновлённые статусы рисков (`R33-*`, `R35-*`, `R40-*`)
| Риск | Статус в v0.5.0 | Комментарий |
|---|---|---|
| `R33-R01` | **Открыт** | Политика UNSEEN-импорта прочитанных писем требует контракта до живого IMAP. |
| `R33-R02` | **Закрыт** | Подтверждено тестами сессий и сетевых отказов. |
| `R33-R03` | **Открыт (блокирует production)** | Нет HTTPS/TLS termination и защищённого OS-keychain/Android Keystore для токенов сессии. |
| `R33-R04` | **Открыт (блокирует production)** | Нет ОС-ACL и ротации `MAIL_CREDENTIALS_KEY`. |
| `R33-R05` | **Закрыт (одноузловой Core)** | SQLite Durable Jobs + Transactional Outbox. |
| **`R33-R06`** | **ЗАКРЫТ** | Реализован `DraftStore` (`SharedPreferences`, ключ `(baseUrl, login, uid)`): локальные правки автосохраняются, восстанавливаются при повторном открытии и очищаются при сохранении/отправке/перегенерации/выходе. |
| `R33-R07` | **Смягчён (открыт для прямых API-клиентов)** | Flutter UI всегда отправляет `expected_version` при `PATCH /api/settings`; на сервере поле остаётся опциональным для обратной совместимости. |
| `R33-R08` | **Открыт** | `Guard` в памяти без криптографической проверки SPF/DKIM/DMARC. |
| `R33-R09` | **Закрыт** | `orjson` удалён; `pip-audit` и `govulncheck` = 0 уязвимостей. |
| `R35-R01` | **Закрыт (одноузловой Core)** | `MULTI_USER_ENABLED=1` + планировщик. |
| `R35-R02` | **Открыт** | Вложения писем пока не извлекаются и не хранятся. |
| `R35-R03` | **Закрыт** | Проверка всех 3 портов в `ops/smoke.py`. |
| `R40-R01` | **Открыт (архитектурное ограничение)** | Одноузловой SQLite (`MaxOpenConns(1)`). |
| **`R40-R02`** | **Частично закрыт** | Добавлен UI мониторинга Durable Jobs/DLQ с объяснениями ошибок и отменой, а также UI+API ручной сверки `send_unknown`; остаётся ручная сверка `calendar_status='unknown'` и политика архивирования старых DLQ-записей. |
| `R40-R03` | **Открыт (P3)** | Общий индекс `durable_account_running` сериализует `sync`/`send`/`draft`/`calendar_message` в пределах одного аккаунта. |
| `R40-R04` | **Открыт (P3)** | Отдельный fault-injection тест на физическое переполнение диска (`ENOSPC`/`SQLITE_FULL`) не выполнялся. |

---

## 6. Ограничения и честная оценка готовности

1. **Продуктовая готовность (локальный/пилотный стенд):** пользовательский путь v0.5.0 полностью связный — от первого запуска и 5-шагового мастера до многоаккаунтной почты, ИИ-черновиков с локальным автосохранением, интерактивного календаря, мониторинга очередей и 14 реальных разделов настроек.
2. **Что НЕ готово к промышленной эксплуатации:**
   - Эксплуатация ограничена `127.0.0.1` (нет HTTPS/TLS и безопасного хранилища токенов на клиентах — `R33-R03`).
   - Нет ротации/ACL для `MAIL_CREDENTIALS_KEY` (`R33-R04`).
   - Не выполнялись тесты с живыми IMAP/SMTP/Google Calendar аккаунтами и физическим Android-клиентом.
   - Telegram-адаптер сознательно оставлен отключённым до отдельного этапа.
   - Не проведены длительные нагрузочные/soak-прогоны (`AC16`/`AC17`) и регламентный eval модели (`AC08`).
