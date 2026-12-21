# ИИ-секретарь

AI Secretary использует Core Go, SQLite, изолированный Calendar MCP, Agent FastAPI с локальной Ollama и Flutter. В v0.4.0 сообщения, анализ, черновики, отправка и календарные изменения обрабатываются долговечной очередью SQLite; клиент получает owner-scoped события из transactional outbox с курсором и ACK. Закрытый однопользовательский режим сохранён по умолчанию, для явного multi-user mode предусмотрен MULTI_USER_ENABLED=1. Внешние почтовые транспорты, внешние календари и Telegram остаются выключенными по умолчанию.

[Выпуск v0.4.0](docs/RELEASE_V0.4.0.md) · [Архитектура очередей](docs/ARCHITECTURE_DURABLE_JOBS.md) · [Эксплуатация](docs/OPERATIONS_QUEUE.md) · [Выпуск v0.3.5](docs/RELEASE_V0.3.5.md) · [Проверка v0.3.4](docs/REVIEW_V0.3.4.md).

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
