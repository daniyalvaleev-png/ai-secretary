# Клиент ИИ-секретаря

Один Flutter-клиент для Web, Android и Windows. Локальный Web в v0.2.0 собирается с пустым `API_URL` и обращается к Core по тому же адресу. Нативные клиенты по умолчанию используют `http://127.0.0.1:8080`. Для Android при локальной разработке доступен `adb reverse tcp:8080 tcp:8080` и проверка на физическом устройстве. Подробности запуска всей системы приведены в [README проекта](../README.md).

```powershell
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub --target-platform android-arm64
```

Release-конфигурация пока использует отладочную подпись. Публикация Android остаётся задачей последующего этапа.
