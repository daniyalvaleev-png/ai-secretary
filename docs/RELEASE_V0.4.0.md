# AI Secretary v0.4.0 — Durable Jobs, Outbox & Multi-User Scheduler

## Исходное состояние и объём

База выпуска — commit `16405fd` ветки `feature/v0.3.5-isolation-acceptance`. Работа выполнена в отдельной ветке `feature/v0.4.0-durable-jobs-outbox`. Исходная ветка, master и предыдущие версии сохранены. Core использует SQLite schema v8, Calendar MCP schema v2.

Цель выпуска — перейти от памяти одного процесса к восстанавливаемым заданиям и истории событий. Технологические границы Core/Calendar/Agent остаются прежними. Реальные отправки почты, реальные аккаунты и Telegram при проверке не включались.

[Архитектура](ARCHITECTURE_DURABLE_JOBS.md) · [Эксплуатация](OPERATIONS_QUEUE.md).

## Реализованные изменения

| Область | Результат |
|---|---|
| Durable queue | `durable_jobs`, `job_attempts`, атомарный claim, lease/heartbeat и fencing, ограниченный exponential backoff с jitter, приоритеты и per-owner/per-account изоляция, idempotency, отмена, статусы completed/failed/dead. |
| Scheduler | Явный multi-user mode, 4 воркера, независимые интервалы, справедливый выбор владельца, очередь с backpressure. Просроченный sync после перезапуска объединяется в текущую синхронизацию. |
| IMAP/ИИ | Sync и анализ являются отдельными заданиями. При сохранении письма и receipt в одной транзакции работает outbox; отдельный планировщик находит ещё не проанализированные письма, включая ситуацию переполнения очереди. |
| Черновик/отправка | Durable claim сообщений. Сохраняется signed preview, привязка к ревизии и конфигурации аккаунта. Ошибки до известного эффекта безопасно завершаются; после неопределённого SMTP-результата job становится dead, письмо send_unknown. Автоматического повторного отправления нет. |
| Calendar | Создание из письма, ручное создание/изменение/удаление исполняются через queue. Core сохраняет подтверждённый результат и событие в локальной транзакции; ошибка после возможного внешнего коммита остаётся неизвестной. |
| Transactional outbox | SQLite-триггеры для изменений сообщений/аккаунтов, явный AppendTx для результата календаря, owner-local cursor, ACK, delivery attempts/dead-letter и retention. Flutter возобновляет курсор, подавляет повтор в текущей последовательности и отправляет ACK. |
| Monitoring | `GET /api/jobs`, фильтр статуса, собственная история, счётчики, последний запуск, `GET /api/jobs/workers`, cancel, `GET /api/events/deliveries`. |
| Security | Составные FK, проверка owner/session/lease на границах, отсечение устаревших ревизий и конфигураций, минимум метаданных событий, скрытие payload/result, session hash и lease token в API. Миграция транзакционна. |

Гарантии доставки и пределы повторов подробно описаны в ARCHITECTURE_DURABLE_JOBS.md. Предыдущий volatile hub остаётся доступен старым тестовым фикстурам без durableApp. При обычном запуске Core используется SQLite-outbox и durable job workers.

## R33-R09 — уязвимая транзитивная зависимость

Проверка PyPI показала, что последняя доступная версия orjson 3.13.0 оставалась затронутой четырьмя опубликованными находками (PYSEC-2026-4403–4406). Зависимость использовалась транзитивно через LangGraph/LangChain, LangSmith и LangGraph SDK, хотя на ранее проверенном пути scoped Agent обращения к orjson не наблюдались.

Решение — исключить эту цепочку зависимостей. Существующая последовательность узлов extract meeting → draft → validation → ограниченный retry реализована явным Python-кодом с теми же prompts и правилами. Agent вызывает существующую локальную Ollama официальным Python SDK `ollama==0.6.3`; для MCP оставлен официальный клиент. HTTP-контракты Agent, Calendar MCP, Core и Flutter сохранены. Диагностика check_calendar.py переведена на официальный MCP client с чтением списка инструментов, без создания тестового события в календаре. Уязвимый пакет удалён из lock-файла, создана чистая .local/venv-v040, прежняя среда пользователя сохранена. При проверке новой среды дополнительно найдены уязвимости предустановленного pip 24.2, инструмент обновлён до 26.3.1 с зафиксированным SHA-256 wheel. Предупреждения scanner не подавлялись. В тестах есть явная проверка отсутствия orjson и проверка контракта прямого SDK. Dockerfile использует тот же lock.

Источники сведений о прежних уязвимостях: [PYSEC-2026-4403](https://osv.dev/vulnerability/PYSEC-2026-4403), [PYSEC-2026-4404](https://osv.dev/vulnerability/PYSEC-2026-4404), [PYSEC-2026-4405](https://osv.dev/vulnerability/PYSEC-2026-4405), [PYSEC-2026-4406](https://osv.dev/vulnerability/PYSEC-2026-4406).

## Обязательные испытания

Все сетевые отказы смоделированы на изолированных фикстурах. Принудительное завершение Core выполняется на отдельном реальном процессе и отдельной SQLite с искусственным Agent. В native/Compose smoke используется уже установленная локальная Ollama и локальный Calendar MCP.

| Сценарий | Испытание |
|---|---|
| 1. Корректная остановка/возобновление | TestDurableGracefulWorkerRestartResumesDraft — остановка runtime во время запроса Agent, повторная инициализация воркеров с той же БД, один job, две попытки. |
| 2. Принудительное завершение процесса | verify_core_crash запускает настоящий Core в multi-user mode, убивает его после claim черновика, повторно запускает бинарник и проверяет изоляцию трёх сессий. В Go отдельный дочерний процесс в TestDurableCrashProcessRecoveryFencesExternalWrite проверяет lease recovery и защиту неизвестной внешней операции. |
| 3. Недоступность AI/Ollama | TestDurableThreeOwnersTenAccountsAndAnalysisRecovery — синтетический analyzer выдаёт отказ, затем восстанавливается. TestDurableDraftAPIQueueRevokeAndOwnerMonitoring проверяет отказ и восстановление Agent. |
| 4–5. Недоступность IMAP и Calendar MCP | TestDurableThreeOwnersTenAccountsAndAnalysisRecovery — один аккаунт постоянно ошибается, остальные продолжают работу. TestDurableCalendarOutageRetryAndIdempotentDelivery — локальный подписанный MCP тестовый сервер возвращает недоступность и восстанавливается. |
| 6–7. 3 владельца, 10 аккаунтов одновременно | TestDurableThreeOwnersTenAccountsAndAnalysisRecovery проверяет все 10 настроек/владельцев, максимальную фактическую параллельность от 2 до 4, 9 полученных и проанализированных писем, отсутствие дубликатов receipt/пересечения данных. Десятый аккаунт намеренно недоступен. |
| 8. Replay/ACK и DLQ outbox | TestDurableOutboxAtomicCursorAckAndDLQ — откат бизнес-транзакции, отдельные курсоры, replay, 10 попыток, dead, ACK/retention без межвладельческого доступа. Flutter-тест durable cursor resumes per owner and acknowledges events проверяет отдельные курсоры и ACK. |
| 9–10. Истечение и восстановление lease | TestDurableQueueLeaseDedupPriorityCapacity, TestDurableCrashProcessRecoveryFencesExternalWrite, verify_core_crash — истёкшая попытка не может коммитить, безопасное задание возобновляется. |
| 11. Переполнение | TestDurableQueueLeaseDedupPriorityCapacity и TestDurableAccountGenerationCancellationAndAtomicBackpressure, owner/global capacity и откат status/outbox при непринятой команде. |
| 12–13. Отмена/отзыв | TestDurableSendNeverRetriesAfterDispatchAndExplicitCancellation, TestDurableDraftAPIQueueRevokeAndOwnerMonitoring, TestDurableAccountGenerationCancellationAndAtomicBackpressure. Отмена чужой задачи запрещена, изменение аккаунта отменяет старый job, аннулированная сессия прерывает вычисление. |
| 14. Дедупликация | TestDurableQueueLeaseDedupPriorityCapacity, TestDurableCalendarOutageRetryAndIdempotentDelivery, TestDurableSendNeverRetriesAfterDispatchAndExplicitCancellation. |
| 15. Отсутствие утечек между владельцами | Новые тесты очереди/outbox/API, прежний комплекс изоляции v0.3.5, сетевой тест Compose. |

TestDurableMigrationV7RollbackPreservation дополнительно проверяет откат v8 при искусственной DDL-ошибке, повторное применение, сохранение старой строки и foreign keys. TestDurableCalendarUnknownAndMessageLink проверяет неизвестный исход календарной операции и запрет её повторного выполнения.

## Фактические проверки

| Проверка | Результат | Локальный журнал |
|---|---|---|
| `./secretary.ps1 test` | PASS после исправления Flutter lint. Нативный Go Core и Calendar, Python, ops, Flutter. | v040-suite-resume-final.log |
| Финальные Go тесты Core и vet | PASS на окончательном Go-коде, Core 63.399 с, vet без замечаний. | v040-go-final.log, v040-vet-final.log |
| Go vet Calendar MCP | PASS. | v040-verify-resume.log |
| Go race detector, оба модуля | PASS, Core 531.479 с, Calendar MCP 3.912 с. Оба go test -race -count=1 ./... завершились без data race. | v040-verify-resume.log |
| Python Agent | 26 тестов, Windows 25 успешно + 1 skipped по tzdata; Linux 26/26 в изолированной Agent-среде. | v040-suite-resume-final.log, v040-verify-resume.log |
| Ops | 2/2, backup/restore и WAL. | v040-suite-resume-final.log |
| Flutter analyze и tests | PASS, No issues found, 18/18 (включая durable cursor + ACK). | v040-suite-resume-final.log |
| Flutter Web | PASS, локальная сборка .local/web. | v040-verify-resume.log |
| Native Windows, Edge, локальная Ollama | PASS, вход, список, черновик, signed preview и отмена, календарь, рестарт и durable events. | v040-verify-resume.log, .local/evidence-v040 |
| Docker Compose и локальная Ollama | PASS, healthchecks, черновик, scoped calendar, restart и snapshots. | v040-verify-resume.log |
| Сетевые/секретные границы Compose | PASS, внешние интеграции отключены; Agent не получает календарный или почтовый ключ и не имеет маршрута к Calendar MCP. | v040-verify-resume.log |
| Миграция/backup/restore | PASS, Core schema 8, Calendar schema 2. Восстановленная Core-копия сохранила 32 исторических письма и 38 receipt, Calendar 3 неназначенных события. Повтор миграции, legacy-preservation, foreign keys, integrity и snapshot. | v040-verify-resume.log |
| Принудительное завершение Core | PASS, после фактического kill/restart восстановлена просроченная задача, ровно один job, две попытки, письмо draft_ready, replay/ACK, WAL/integrity OK. | v040-verify-resume.log |
| Multi-user native | PASS, фактический Core в MULTI_USER_ENABLED=1, три созданных в fixture пользователя и сессии восстановлены после kill/restart. Чужие письмо и job возвращают 404; у владельцев без данных отдельная пустая лента. | v040-native-crash-multi-final.log |
| govulncheck | PASS, оба Go-модуля, No vulnerabilities found. | v040-verify-resume.log |
| pip check + pip-audit | PASS, No broken requirements / No known vulnerabilities found. orjson отсутствует в чистой закреплённой среде. | v040-suite-resume-final.log, v040-verify-resume.log |

Количество верхнеуровневых тестовых функций на окончательном дереве — 86 Core (включая специальную дочернюю функцию crash-harness, запускаемую родительским тестом), 18 Calendar MCP, 26 Agent, 2 ops, 18 Flutter. Итого 150 записей тестов, из которых 149 самостоятельных проверок. Один timezone-тест пропущен на Windows и пройден в Linux. Предупреждение неинициализированного Flutter-плагина уведомлений в widget test существовало ранее: реальный Android push не проверялся.

Единая команда `./secretary.ps1 verify-durable --full` добавлена. Первая независимая попытка обнаружила уязвимость pip 24.2 в новой venv, устранённую обновлением и pin; при возобновлении общий запуск обнаружил один информационный lint Flutter, после исправления обычный набор запущен повторно и прошёл целиком. Дополнительный native multi-user crash-тест сначала встретил зарезервированный Windows-порт и затем лимит частоты API при слишком частом опросе. Исправлены тестовый динамический порт и интервал ожидания, после чего проверка прошла без изменения production rate limit. Остальные проверки выполнялись общим раннером и отдельно на окончательном коде, так что успешность отдельных обязательных проверок не означает нулевой exit code у первоначальной попытки. Docker Engine запускался в ходе работы, последующие Compose/race-проверки выполнены через его Linux-контур. Данные из журналов с паролями и токенами не публиковались.

Git diff проверен, `git diff --check` без ошибок. .gitignore исключает .env, OAuth, SQLite/WAL/SHM, .local, виртуальные окружения, логи и build outputs; в перечне tracked-файлов таких артефактов нет. Подготовленные исходники, тесты и документы дополнительно проверены на характерные паттерны приватных ключей/API-токенов/JWT.

## Оставшиеся ограничения и решение о продолжении

- AC03 прежних этапов требует полной межсервисной приёмки при подключении будущих каналов. Текущие owner-scoped пути проверяются на нескольких владельцах в синтетическом контуре, включая Calendar MCP и outbox. Рабочий пользовательский контур и прямые внешние аккаунты не используются в проверке.
- Неопределённые SMTP/Calendar результаты требуют сверки. Общая транзакция между SQLite Core и SQLite Calendar MCP отсутствует. Exactly-once внешний эффект или доставка не заявляются.
- Активная очередь ограничена, история событий имеет retention, старые безопасные jobs очищаются. Неопределённые внешние write и часть dedupe tombstones сохраняются. Понадобится отдельная политика архивирования истории, приватных calendar-result и dead-строк перед длительным промышленным использованием.
- Нагрузка на несколько реплик Core, десятки тысяч аккаунтов, физический Android, настоящий SMTP/IMAP и Telegram не принимались. Не реализована серверная доставка push на закрытые устройства. Тихие часы и urgent-only настройки оставлены последующей работе.
- Текущий интерфейс мониторинга — REST API. Экран управления очередями и средств сверки неизвестных операций ещё нет.

**Итог — v0.4.0 реализована и прошла независимые локальные функциональные проверки с ограничениями, описанными выше.** Все обязательные проверки имеют успешный результат по завершённым прогонам; исходный общий runner завершился с кодом 1 из-за первого Flutter lint, отдельный финальный suite после его исправления завершился с кодом 0. Переход к следующим подэтапам возможен с учётом перечисленных ограничений. Выпуск v0.4.0 не означает подтверждённой промышленной готовности.

## Git

Все исходники, тесты, конфигурационные шаблоны и документация подготовлены для локального коммита после проверки diff и отсутствия секретов. Рабочие БД и кэши не включаются. Ветку master и базовую feature-ветку не изменять, push, merge и релизный тег не выполнять.
