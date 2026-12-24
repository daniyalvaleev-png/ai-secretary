# AI Secretary v0.5.2 — Отчёт независимой технической приёмки

- **Дата приёмки:** 2026-12-24
- **Ветка приёмки:** `review/v0.5.2`
- **Исходная ветка / коммит:** `feature/v0.5.2-infrastructure-security` (`da4600b05bb8169e7b6262955d7d2311b52cefe9`)
- **Базовый коммит сравнения:** `feature/v0.5.1-security-reliability` (`2e44db4e0eadc9ced7d5e001044dcac8e22b05ed`)
- **Схемы SQLite:** Core `v10`, Calendar MCP `v2`
- **Итоговый вердикт:** **`ACCEPTED WITH LIMITATIONS`** (локальный и контейнерный TLS-контур, Web-сессии по HTTPS в Edge, версионированный keyring/ротация и защищённое резервирование приняты после исправления 7 подтверждённых дефектов; промышленное развёртывание и живые внешние интеграции остаются заблокированными до закрытия эксплуатационных критериев `AC04`, `AC08`, `AC13–AC18`).

---

## 1. Инвентаризация диска и окружения

- Свободное место на диске `C:` до проверок: **15,18 ГБ** (порог `verify-durable --full` — 5 GiB; после полного прогона и сборок Docker/race свободно **8,30 ГБ**).
- Инвентаризация `.local/` показала ~560 МБ временных окружений, сборок и журналов. Пользовательские файлы, рабочие БД (`go-gateway/secretary.db*`, `calendar-mcp/calendar.db*`, `.local/default/`), Docker volumes и существующие окружения не удалялись и не изменялись.
- При старте аудита служба Docker Desktop (`com.docker.service`) была остановлена; для выполнения контейнерных проверок и Linux Go `-race` запущен Docker Engine `29.9.1`.

---

## 2. Реестр обнаруженных и исправленных дефектов

| ID | Критичность | Область и файлы | Первопричина и воспроизведение | Исправление | Подтверждающий тест |
|---|---|---|---|---|---|
| **`R52-01`** | **P1** | **HTTPS / Причина сброса TLS (`WinError 10054`)**<br>`go-gateway/secure_transport.go`, `operations.go`, `auth.go`, `protect.go`, `ops/smoke_tls.py`, `ops/manage.py` | **Расследование сброса из `RELEASE_V0.5.2.md`:** воспроизведено стабильно (**17/50 сбросов на TLS 1.2 и 22/50 на TLS 1.3** на `POST /api/logout` с телом `{}` и неверным `Origin`). Ранние обработчики `403`/`401`/`429` (`checkWebRequest`, `operationalHandler`, `runTLSProxy`, `requireSession`, `rateLimiter`) и `logout`/`logoutAll` возвращали ответ без дочитывания `r.Body`. Для клиентов с `Connection: close` (`urllib.request`) `net/http` пропускает post-handler drain (`!w.closeAfterReply`) и закрывает сокет при прибывающих байтах тела, из-за чего Windows Winsock отправляет **TCP RST (`WinError 10054`)**, уничтожая ответ `403`. Симптом был ошибочно списан на TLS 1.3 и замаскирован ограничением `maximum_version=TLSv1_2`. | Добавлена ограниченная функция `drainBody(r)` (до 4 КиБ) перед ранними отказами и в `logout`/`logoutAll`. Снято искусственное ограничение `maximum_version=TLSv1_2` в `ops/smoke_tls.py` и `ops/manage.py` (зафиксировано `minimum_version=TLSv1_2`, TLS 1.3 работает штатно). | `TestReviewV052Early403ConnectionCloseNoReset` (25/25 `403`, 0 сбросов); повтор `repro_tls_reset.py` (**50/50 `403` TLS 1.2 и 50/50 `403` TLS 1.3, 0 сбросов**); `ops/smoke_tls.py --browser` и `--compose` (5× CSRF `403`, 0 сбросов). |
| **`R52-02`** | **P1** | **Go ReverseProxy и валидация TLS**<br>`go-gateway/secure_transport.go`, `go-gateway/v5_user_flow_api.go` | 1) `runTLSProxy` не обрабатывал `SIGTERM`/`SIGINT` (нет graceful shutdown).<br>2) Блокировался только точный путь `/api/setup/owner` без нормализации (`//api/setup/owner`, `/api/./setup/owner`, `/api/setup/status`).<br>3) Ответы самого proxy (`403`, `/tls-status`, `502`) не выставляли `Strict-Transport-Security`/`X-Frame-Options`/`X-Content-Type-Options`/`Referrer-Policy` и не имели безопасного `ErrorHandler`.<br>4) `validateTLSConfig` не запрещал одновременное задание `TLS_CERT_FILE` и `TRUSTED_PROXY_IP` (оставляя `secureRequest` с непроверенным `TRUSTED_PROXY_IP`).<br>5) `setupOwner` использовал `net.SplitHostPort(r.Host)` без fallback на `r.Host` при отсутствии порта (ломало нативный HTTPS на порту 443, например `https://localhost`). | Вынесен тестируемый `newTLSProxyHandler` с нормализацией `path.Clean` (блокировка всех `/api/setup` и `/api/setup/*`), заголовками безопасности, безопасным `ErrorHandler` и graceful `stopServer` по `SIGTERM`/`SIGINT`. `validateTLSConfig` отклоняет конфликт `TLS_CERT_FILE` + `TRUSTED_PROXY_IP`. В `setupOwner` добавлен fallback `host = r.Host`. | `TestReviewV052ProxySecurityBoundaries`, `TestReviewV052TLSConfigValidationEdgeCases`, `ops/smoke_tls.py --compose` (проверка `403` на `/api/setup/status` и `//api/setup/owner` + штатная остановка `proxy-1`). |
| **`R52-03`** | **P1** | **Web-сессии и HttpOnly cookie**<br>`go-gateway/secure_transport.go`, `go-gateway/v5_user_flow_api.go` | 1) `checkWebRequest` требовал `X-Session-Context` на публичных read-only маршрутах (`/api/setup/status`, `/api/health`, `/livez`, `/readyz`, `/tls-status`): при наличии cookie в браузере вкладка на `LoginScreen` получала `401 browser session changed` на `GET /api/setup/status`.<br>2) `DELETE /api/sessions/{id}` при отзыве текущей сессии не вызывал `clearSessionCookie(w, r)`, оставляя отозванную `HttpOnly` cookie в браузере. | Вынесена `isContextExemptWebRequest` для публичных read-only маршрутов; в `handleRevokeSessionByID` добавлен вызов `clearSessionCookie(w, r)` при отзыве активной сессии. | `TestReviewV052WebCookieSetupStatusAndSessionRevokeClearsCookie`, `ops/smoke_tls.py --browser` (реальный Edge по HTTPS). |
| **`R52-04`** | **P1** | **Защита от одновременного запуска Core при ротации/бэкапе**<br>`go-gateway/db_lock_windows.go`, `go-gateway/db_lock_unix.go`, `go-gateway/main.go`, `go-gateway/keyring.go`, `ops/file_security.py`, `ops/protected_backup.py` | `rotate-credentials` и `protected_backup.py` проверяли только файл `supervisor.pid`, которого нет в Docker Compose и при прямом запуске Core; возможен конкурентный доступ к активной WAL-БД. | Добавлена межпроцессная эксклюзивная блокировка ОС на `<db>.lock` (`LockFileEx` на Windows, `syscall.Flock` на Unix, `msvcrt.locking`/`fcntl.flock` в Python). Core удерживает блокировку на всё время работы; `rotate-credentials` (дополнительно `PRAGMA locking_mode = EXCLUSIVE`) и `protected_backup.py` немедленно отклоняют запуск при занятой блокировке. | `TestReviewV052KeyringValidationAndProcessLock`, `ProtectedBackupTests.test_backup_refuses_locked_db_and_restore_cleans_up_on_failure`. |
| **`R52-05`** | **P2** | **Валидация keyring**<br>`go-gateway/keyring.go`, `ops/keyring.py` | `loadKeyring` не отклонял дублирование одинакового ключевого материала между версиями и неизвестные JSON-поля; `ops/keyring.py` не проверял корректность и уникальность существующих версий ключей при не-legacy ротации. | В `loadKeyring` добавлены `DisallowUnknownFields`, проверка trailing-данных и запрет дублей ключевого материала; в `ops/keyring.py` добавлена полная валидация версий, 32-байтового hex и уникальности ключей. | `TestReviewV052KeyringValidationAndProcessLock` (включая `v1→v2→v3`, отказ downgrade и AAD cross-owner), `ProtectedBackupTests.test_backup_refuses_locked_db_and_restore_cleans_up_on_failure`. |
| **`R52-06`** | **P1** | **Атомарность, лимиты, независимость ключей и пути в `protected_backup.py`**<br>`ops/protected_backup.py` | 1) `save_new` писал напрямую в целевой файл (при сбое оставался битый файл).<br>2) `restore` не проверял свободное место и создавал `destination` до завершения копирования всех файлов (при сбое оставался полувосстановленный каталог).<br>3) Проверка `MAX_BYTES` в `restore` доверяла только полю `ZipInfo.file_size`, а не фактическому объёму распакованных байт.<br>4) Не проверялась независимость backup-ключа от `AGENT_API_KEY` и `CALENDAR_API_KEY`.<br>5) Восстановленный `instance.env` сохранял старые абсолютные пути `MAIL_KEYRING_FILE`/`TLS_*` от исходного экземпляра. | `save_new` переведён на атомарную запись через защищённый временный файл + `fsync` + `os.link`/`os.rename`. В `restore` добавлены `require_space`, фактический подсчёт распакованных байт и явная проверка путей ZIP, сборка в защищённом staging-каталоге с атомарным `os.rename` и удалением staging при ошибке, а также автоматическая перезапись `MAIL_KEYRING_FILE`/`TLS_*` в восстановленном `instance.env` на новые пути внутри `destination`. Усилена проверка независимости backup-ключа от всех сервисных ключей. | `ProtectedBackupTests` (3/3 теста, включая `test_restored_instance_boots_with_preserved_identity_and_keyring`: удаление исходного экземпляра, восстановление в новый каталог, запуск реального Core по TLS из восстановленного `instance.env` и проверка `instance_id` и `owner_client_keys`). |
| **`R52-07`** | **P2** | **Совместимость Windows ACL с PowerShell 5.1**<br>`ops/file_security.py` | При отсутствии `pwsh` fallback на `powershell.exe` (Windows PowerShell 5.1) падал из-за отсутствия типа `[System.IO.FileSystemAclExtensions]` в .NET Framework 4.8. | Добавлена проверка наличия `System.IO.FileSystemAclExtensions` с автоматическим переключением на `$info.SetAccessControl($acl)` на PowerShell 5.1 и сохранением верификации единственного SID и защищённого DACL. | `ProtectedBackupTests` и `ops/smoke_tls.py` на Windows. |

---

## 3. Результаты проверок на финальном дереве `review/v0.5.2`

### Автоматические тесты (205 тестов — 100% PASS)

| Модуль | Кол-во | Обычный прогон | Дополнительно |
|---|---|---|---|
| `go-gateway` | **117** (112 + 5 новых `TestReviewV052*`) | **PASS** (`79.669s`) | `go vet` PASS; Linux `-race` (`730.931s`, **0 гонок**) |
| `calendar-mcp` | **18** | **PASS** (`1.109s`) | `go vet` PASS; Linux `-race` (`3.794s`, **0 гонок**) |
| `agent` | **31** | **PASS** (30 ok + 1 skip `tzdata` на Windows) | **31 / 31 PASS** в Linux-контейнере с `tzdata` (`0.179s`); `pip check` PASS |
| `ops` | **5** (`2 snapshot` + `3 protected_backup`) | **PASS** (`snapshot` + `protected_backup` 3/3 в `.local/venv-v040`, `48.513s`) | Включая запуск восстановленного Core по TLS после удаления исходников |
| `app` (Flutter) | **34** | **PASS** (`17s`) | `flutter analyze --no-pub`: **0 issues**; Flutter Web build `.local/web`: **PASS** |

### Интеграционные, браузерные и инфраструктурные проверки

| Проверка | Статус | Фактические результаты |
|---|---|---|
| `secretary.ps1 verify-durable --full` (14/15 + финальный `Compose TLS`) | **PASS (после уточнения ожидания `Compose TLS`)** | В едином прогоне (`21m46s`) 14 из 15 стадий прошли с кодом 0; единственным падением была новая строка `assert request("/api/setup/status")[0] == 200` в `ops/smoke_tls.py` на `Compose TLS`, подтвердившая, что усиленный reverse proxy (`R52-02`) блокирует `/api/setup/*` кодом `403`. После обновления ожидания (`403` для proxy / `200` для native) `ops/smoke_tls.py --compose` пройден на финальном дереве с кодом 0 (`47s`). |
| Миграции SQLite + Backup/Restore | **PASS** | Core `v10`, Calendar `v2`, синтетика и восстановленные копии, `integrity_check=ok`, `foreign_key_check=[]`. |
| Принудительный `SIGKILL` Core + 3-owner изоляция | **PASS** | Reclaim lease, 1 durable job / 2 attempts, Outbox replay/ACK, изоляция 3 нативных владельцев, WAL/integrity OK. |
| Аудит зависимостей (`govulncheck`, `pip-audit`) | **PASS** | **0 уязвимостей** в `go-gateway`, `calendar-mcp` и `.local/venv-v040`; `orjson` отсутствует. |
| Первичная регистрация + рестарт (`ops/smoke_setup.py`) | **PASS** | Новый нативный экземпляр, onboarding, web storage, рестарт и вход. |
| Native + Edge HTTP + локальная Ollama (`ops/smoke.py --browser`) | **PASS** | Вход, карточка, signed preview, отмена, шифротекст черновика и восстановление после reload, рестарт. |
| **Native HTTPS + реальный Microsoft Edge по HTTPS** (`ops/smoke_tls.py --browser`) | **PASS** | `ignore_https_errors=False`, SPKI-доверие изолированному сертификату без правки системного хранилища: 1) недоверенный сертификат отклонён Edge (`ERR_CERT_AUTHORITY_INVALID`); 2) вход по HTTPS 1.3, `__Host-aisec-*` (`HttpOnly`, `Secure`, `SameSite=Strict`), `document.cookie == ""`, нет `session_token` в `localStorage`; 3) перезагрузка (`F5`) восстанавливает сессию через `GET /api/me?draft_key=1` и точный зашифрованный черновик; 4) вход 2-го владельца в Tab 2 немедленно вытесняет Tab 1 на `LoginScreen` и возвращает `401` на старый `X-Session-Context`; 5) logout очищает cookie и отзывает сессию. |
| **Docker Compose HTTPS на финальном дереве** (`ops/smoke_tls.py --compose`) | **PASS** (`47s`) | Пересборка финальных образов (`core`, `proxy`, `agent`, `calendar`), единственный опубликованный порт `127.0.0.1:<port>->8443` у `proxy` (Core не имеет PortBindings), TLS 1.3, `HttpOnly` cookie, 25-секундный Outbox long-poll, блокировка `/api/setup/status` и `//api/setup/owner` (`403`), смена пароля, 5× CSRF `403` с 0 сбросами, logout, штатная остановка `proxy-1`. |
| Docker Compose + локальная Ollama (`ops/compose_smoke.py --with-ollama`) | **PASS** | Сквозной прогон с Ollama через `host.docker.internal`. |
| Docker сетевые и секретные границы + Linux Agent | **PASS** | `AGENT_ISOLATION_OK`, `CALENDAR_ISOLATION_OK`, `CORE_BOUNDARY_OK`, `AGENT_LINUX_TZDATA_TESTS_OK` (`31/31`). |
| Linux Go Race Detector (`-timeout=30m`) | **PASS** | `go-gateway` (`730.931s`) + `calendar-mcp` (`3.794s`) — **0 data races**. |

> [!NOTE]
> В ходе приёмки **не проверялись** (не заявляются как `PASS`): физическое Android-устройство (`AC13`, `AC18`), реальные внешние IMAP/SMTP/Google Calendar аккаунты (`AC04`, `AC12`, `AC15`), Telegram-адаптер (`AC14`), модельный eval `evals/cases.json` (`AC08`), 30-минутный нагрузочный профиль (`AC16`), 24-часовой soak-тест (`AC17`), Linux ACL на отдельном целевом Linux-хосте и эксплуатационный RPO/RTO/reboot-прогон (`AC18`).

---

## 4. Обновлённые статусы рисков

| Риск | Статус после `review/v0.5.2` | Фактическое состояние |
|---|---|---|
| **`R33-R03`** | **Закрыт для локального/Compose HTTPS-контура (открыт для удалённого production и Android)** | Подтверждены Native TLS 1.3, Compose ReverseProxy (`compose.tls.yaml`), `HttpOnly`/`Secure`/`SameSite=Strict` `__Host-` cookie, привязка контекста вкладки, CSRF, устранение сброса TLS (`R52-01`) и реальный Edge по HTTPS с проверкой TLS. Удалённый публичный домен, автоматическая ротация TLS-сертификатов и физический Android остаются открыты. |
| **`R33-R04`** | **Закрыт для локального keyring/ACL/encrypted backup (открыт для production-операций)** | Подтверждены версионированный keyring (`v1→v2→v3`), запрет дублей/downgrade (`R52-05`), блокировка конкурентного Core через `<db>.lock` (`R52-04`), Windows ACL (pwsh и PS 5.1, `R52-07`), Linux `0700`/`0600` + `umask 077`, атомарный `protected_backup.py` с перезаписью путей и реальным запуском восстановленного Core (`R52-06`). Автоматическая ротация межсервисных/TLS ключей и проверка на целевом Linux-сервере открыты. |
| **`R50-L1`** | **Закрыт** | Одноразовый локальный setup-код, атомарность, блокировка `/api/setup/*` на proxy (`R52-02`), поддержка порта 443 (`R52-02`) и `setup_smoke`. |
| **`R50-L2`** | **Закрыт для Web/Windows (открыт для физического Android)** | Windows DPAPI + Web AES-GCM с `owner_client_keys`, подтверждены в Edge HTTP и Edge HTTPS после reload. Физический Android и отключение питания при записи на клиенте не проверялись. |
| **`R33-R06`** | **Закрыт** | Зашифрованный персистентный `DraftStore` с восстановлением после reload. |
| **`R33-R07`** | **Закрыт** | Обязательный `expected_version` в `PATCH/PUT /api/settings`. |
| **`R33-R09`** | **Закрыт** | `orjson` удалён, `govulncheck` и `pip-audit` = 0 уязвимостей. |
| `R33-R01`, `R33-R08`, `R35-R02` | **Открыты** | Политика UNSEEN, SPF/DKIM/DMARC, вложения писем (вне объёма v0.5.2). |
| `R40-R01`–`R40-R04`, `R50-L3`, `R50-L4` | **Открыты** | Одноузловой SQLite, сверка `calendar_status='unknown'`, пагинация и серверные счётчики почты, fault-injection `ENOSPC` на БД. |

---

## 5. Обновлённые статусы критериев приёмки (`AC01–AC18`)

| AC | Статус после `review/v0.5.2` | Основание |
|---|---|---|
| AC01 | Частично | 205 тестов, `go vet`, `flutter analyze`, Web build, Linux `-race`, аудит зависимостей пройдены; две чистые установки на отдельном хосте и удалённый CI не выполнялись. |
| **AC02** | **Пройден (на синтетике и восстановленных копиях)** | Core `v10`, Calendar `v2`, миграции, online snapshot + зашифрованный `protected_backup.py` с запуском восстановленного экземпляра и проверкой `integrity_check`/`foreign_key_check`. |
| **AC03** | **Пройден (без Telegram)** | 3 владельца изолированы в API, durable jobs, outbox, Calendar MCP, Agent, multi-tab HTTPS Edge и Docker-сетях; Telegram отключён. |
| AC04 | Частично | Регрессии модели и планировщика пройдены; реальные IMAP/SMTP провайдеры не подключались. |
| AC05 | Частично (значительно усилен) | Подтверждены HTTPS TLS 1.3, Edge HTTPS (`HttpOnly` cookie, CSRF, отзыв текущей сессии, multi-tab 401), смена пароля, 0 сбросов, ACL/keyring и 0 CVEs; физический Android и реальные провайдеры не проверялись. |
| AC06 | Частично | `SIGKILL` recovery и Durable Jobs подтверждены; 15-минутный прогон на 100 реальных письмах не выполнялся. |
| AC07 | Частично | Подписанный `preview_token`, `send_unknown` reconcile, отмена; живой SMTP и второй канал не проверялись. |
| AC08 | Не проверен | 3 прогона `evals/cases.json` не выполнялись. |
| **AC09** | **Пройден для одноузлового Core + Flutter** | Outbox long-poll (вкл. 25 с по HTTPS/Proxy), курсоры, replay, ACK и дедупликация подтверждены. |
| AC10 | Частично | `smoke_setup.py`, 5-шаговый мастер и локальный UX подтверждены; пользовательское испытание 5 участников без подсказок не проводилось. |
| AC11 | Частично | Edge HTTP и HTTPS reload-восстановление черновика, настройки с `expected_version` и рестарт подтверждены; серверная пагинация >100 писем (`R50-L4`) открыта. |
| **AC12** | **Пройден на локальном SQLite** | Локальные сценарии, TZ/DST (Linux `tzdata`), конфликты и CRUD подтверждены; внешние календари не подключались. |
| AC13 | Частично | Flutter Web (Edge HTTP и Edge HTTPS) и 34 теста пройдены; физический Android не проверялся. |
| AC14 | Не проверен | Telegram-адаптер не входит в v0.5.2. |
| AC15 | Частично | Native/Compose отказы и восстановление проверены; живые почтовые/календарные провайдеры не включались. |
| AC16 | Не проверен | 30-минутный нагрузочный тест не проводился. |
| AC17 | Не проверен | 24-часовой soak-тест не проводился. |
| AC18 | Частично | Атомарное зашифрованное резервирование и запуск восстановленного экземпляра подтверждены на синтетике; автозапуск после reboot, production RPO/RTO и релизная подпись Android не проверялись. |

---

## 6. Обоснование вердикта и рекомендации перед v0.5.3

- **Вердикт: `ACCEPTED WITH LIMITATIONS`.**
- Все 7 обнаруженных дефектов (`R52-01`–`R52-07`, включая точную причину сброса TLS `WinError 10054`) устранены, покрыты регрессионными тестами и проверены полным набором испытаний (205 автотестов, Linux Go `-race`, Edge HTTPS с активной проверкой TLS, Compose HTTPS на финальном дереве и сквозной запуск восстановленного зашифрованного бэкапа).
- Перед расширением пилота и переходом к следующим этапам:
  1. Провести испытания на физическом Android-устройстве (`AC13`, `AC18`) и на целевом Linux-хосте (проверка `compose.keyring.yaml` и файловых прав).
  2. Закрыть сверку `calendar_status='unknown'` (`R50-L3`) и пагинацию/серверные счётчики писем (`R50-L4`).
  3. Выполнить модельный eval (`AC08`), 30-минутный нагрузочный тест (`AC16`), 24-часовой soak (`AC17`) и регламентный тест RPO/RTO с перезагрузкой узла (`AC18`).
