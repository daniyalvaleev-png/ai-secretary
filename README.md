# ИИ-секретарь

AI Secretary использует Core Go, SQLite, изолированный Calendar MCP, Agent FastAPI с локальной Ollama и адаптивный клиент Flutter (Web / Desktop / Android). В v0.5.0 добавлен полный продуктовый пользовательский путь: создание первого владельца из интерфейса, 5-шаговый мастер настройки, адаптивная навигация со светлой/тёмной темой и переключением RU/EN, 14 функциональных категорий настроек, менеджер нескольких почтовых аккаунтов, устойчивое локальное автосохранение черновиков и сверка `send_unknown`, интерактивный календарь с проверкой конфликтов и свободных окон, а также монитор Durable Jobs и Transactional Outbox. Закрытый однопользовательский режим сохранён по умолчанию; для multi-user предусмотрен `MULTI_USER_ENABLED=1`. Внешние почтовые транспорты, внешние календари и Telegram остаются выключенными по умолчанию.

[Выпуск v0.5.2](docs/RELEASE_V0.5.2.md) · [TLS и сессии](docs/SECURITY_DEPLOYMENT.md) · [Ключи и защищённые копии](docs/KEY_MANAGEMENT.md) · [Выпуск v0.5.1](docs/RELEASE_V0.5.1.md) · [Независимая приёмка v0.5.0](docs/REVIEW_V0.5.0.md) · [Выпуск v0.5.0](docs/RELEASE_V0.5.0.md) · [Проверка v0.4.0](docs/REVIEW_V0.4.0.md) · [Выпуск v0.4.0](docs/RELEASE_V0.4.0.md) · [Архитектура очередей](docs/ARCHITECTURE_DURABLE_JOBS.md) · [Эксплуатация](docs/OPERATIONS_QUEUE.md) · [Текущая архитектура](docs/ARCHITECTURE_CURRENT.md).

## Запуск на Windows

Требуются PowerShell 7, Python 3.13, Go 1.27.5, Flutter 3.50.0 с Dart 3.14.0 и установленная Ollama с моделью granite4.2:3b. В чистом checkout, если требуется Web из Flutter, один раз выполнить `flutter pub get --enforce-lockfile` из `app`. Для нативных Flutter-плагинов Windows может понадобиться поддержка символьных ссылок.

```powershell
./secretary.ps1 doctor
./secretary.ps1 init my-owner
./secretary.ps1 setup
./secretary.ps1 owner
./secretary.ps1 start
./secretary.ps1 status
./secretary.ps1 logs --tail 25
./secretary.ps1 stop
```

На новом однопользовательском экземпляре Windows можно пропустить команду `owner` и после `start` создать владельца через локальный интерфейс. Команда start сообщает путь к защищённому файлу `setup.code`. Введите код и логин, заданный при init. Код действителен 15 минут. Если срок истёк или настройка прервалась, выполните stop и start для получения нового кода. До регистрации /readyz возвращает 503. В Compose и multi-user используется CLI. В HTTP Web после перезагрузки требуется повторный вход. В same-origin HTTPS Web серверная cookie-сессия восстанавливается автоматически.

`init` создаёт новый .env с независимыми случайными ключами. `owner` спрашивает пароль и добавляет владельца в пустую локальную БД. Откройте [локальное приложение](http://127.0.0.1:8080). Команда `start` поднимает Core, Agent и календарь, использует установку Ollama на хосте. Нативные данные находятся в `.local/default/{core,calendar}`, журналы — в `.local/default`. Для экземпляра с другими тестовыми портами передавайте `--instance` и `--config` перед именем команды.

## Запуск через Docker Desktop

Включите Linux Engine. Подготовьте тот же .env и соберите Web. Владелец Compose создаётся на отдельном томе.

```powershell
./secretary.ps1 build-web
docker compose config --quiet
docker compose build
docker compose run --rm --no-deps core create-user my-owner
docker compose up -d --wait
docker compose ps
docker compose logs --tail 25
docker compose stop
```

Локальный вход доступен по тому же адресу. Останавливайте нативный экземпляр перед запуском Compose на том же порту. Локальная Ollama продолжает использовать GPU Windows. Контейнеры обращаются к ней через `host.docker.internal`. [Подробности настройки, хранения, копирования и восстановления](docs/OPERATIONS.md).

## Тесты

```powershell
./secretary.ps1 test
py -3.13 ops/compose_smoke.py
py -3.13 ops/smoke.py
```

Последняя команда использует установленную модель и отдельную временную БД. Для браузерного воспроизведения установите Playwright в отдельное Python-окружение и вызовите `python ops/smoke.py --browser`. На Windows используется Microsoft Edge, на Linux потребуется установленный браузер Playwright Chromium. Результаты проверок, ограничения и связь с этапом 1 приведены в [отчёте v0.2.0](docs/RELEASE_V0.2.0.md).

### Хранение данных клиента

Windows использует DPAPI, Android использует Android Keystore. HTTP Web хранит Bearer только в памяти страницы. HTTPS Web использует HttpOnly Secure SameSite cookie. Ключ черновиков хранится только в памяти страницы. Шифротекст черновиков сохраняется локально и доступен после повторного входа в тот же экземпляр и владельца. При первом открытии исторического черновика подтвердите соответствие сервера, ящика и письма. Выход удаляет сессию, но сохраняет зашифрованные несохранённые правки. Для миграции и восстановления защищайте резервные копии Core, включая ключи черновиков.


## Инфраструктура v0.5.2

Для защищённого локального стенда используйте `compose.tls.yaml` вместе с `compose.yaml` либо нативный TLS с сертификатами оператора. Core v10 сохраняет совместимость данных. Настройка кольца ключей, ротация, резервирование и восстановление описаны в KEY_MANAGEMENT. Включение публичных портов и реальных почтовых интеграций требует отдельной приёмки.
