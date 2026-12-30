import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/entities/user_settings/user_settings.dart';
import 'package:secretary_app/pages/settings/model/settings_controller.dart';
import 'package:secretary_app/shared/i18n/l10n.dart';

import '../support/fakes.dart';

void main() {
  late FakeSettings settings;
  late FakeAuth auth;
  late FakeSystem system;
  late SettingsController controller;
  late UserSettings current;
  late List<String> notices;

  setUp(() {
    settings = FakeSettings();
    auth = FakeAuth();
    system = FakeSystem();
    current = UserSettings(version: 3);
    notices = [];
    controller = SettingsController(
      settings: settings,
      auth: auth,
      system: system,
      current: () => current,
      onSettingsChanged: (s) => current = s,
      onNotice: (n) => notices.add(n.ru),
    );
  });

  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });

  test('загружает всё, что показывает экран', () async {
    await controller.load();
    expect(controller.sessions, hasLength(1));
    expect(controller.backup!.schemaVersion, 1);
    expect(controller.systemStatus, {'core': 'ok'});
    expect(controller.loadError, isNull);
    expect(current, settings.current);
  });

  test('сбой одного раздела не прячет остальные', () async {
    system.fail('backup');
    auth.fail('sessions');
    await controller.load();
    expect(controller.systemStatus, isNotEmpty);
    expect(
      controller.loadError!.ru,
      'Не удалось обновить — сессии, резервное копирование',
    );
    expect(controller.loadError!.en, 'Failed to refresh — sessions, backup');
  });

  test('ответы прошлой сессии не показываются', () async {
    settings.fail('load', const Refusal('', isSessionChanged: true));
    await controller.load();
    expect(controller.loadError, isNull);
  });

  test('сохраняет с версией, которую видел пользователь', () async {
    await controller.save(
      const SettingsPatch(signature: 'Павел'),
      done: const Phrase('Готово', 'Done'),
    );
    expect(settings.calls, ['save 3']);
    expect(settings.patch!.signature, 'Павел');
    expect(current.version, 4);
    expect(notices, ['Готово']);
  });

  test('если настройки изменили на другом устройстве, показывает их', () async {
    settings.fail('save', const Refusal('устарело', isConflict: true));
    settings.current = UserSettings(version: 8);
    await controller.save(const SettingsPatch(language: 'en'));
    expect(controller.error, 'устарело');
    expect(current.version, 8);
    expect(notices, ['устарело']);
  });

  test('вторая правка ждёт первую', () async {
    final slow = settings.hold('save');
    final first = controller.save(const SettingsPatch(language: 'en'));
    expect(controller.saving, isTrue);
    await controller.save(const SettingsPatch(language: 'ru'));
    expect(await controller.changePassword('a', 'b'), isFalse);
    slow.complete();
    await first;
    expect(settings.calls, ['save 3']);
  });

  test('интервал вне пределов не сохраняется', () async {
    for (final text in ['', 'час', '29', '86401']) {
      await controller.saveSyncInterval(text);
    }
    expect(settings.calls, isEmpty);
    expect(notices.toSet(), {'Укажите целое число от 30 до 86400 секунд'});
    await controller.saveSyncInterval(' 30 ');
    expect(settings.patch!.defaultSyncIntervalSeconds, 30);
  });

  test('тихие часы принимают только время суток', () async {
    await controller.saveQuietHours('25:00', '08:00');
    await controller.saveQuietHours('22:00', '8:00');
    expect(settings.calls, isEmpty);
    await controller.saveQuietHours(' 22:00', '08:00 ');
    expect(settings.patch!.quietHoursStart, '22:00');
    expect(settings.patch!.quietHoursEnd, '08:00');
  });

  test('короткий пароль на сервер не уходит', () async {
    expect(await controller.changePassword('старый', 'короткий'), isFalse);
    expect(await controller.changePassword('', 'длинный-пароль'), isFalse);
    expect(auth.calls, isEmpty);
    expect(await controller.changePassword('старый', '1234567890'), isTrue);
    expect(notices.last, 'Пароль обновлён. Остальные сессии отозваны.');
    expect(auth.calls, contains('sessions'));
  });

  test('неверный текущий пароль', () async {
    auth.fail('changePassword', const Refusal('неверный пароль'));
    expect(await controller.changePassword('нет', '1234567890'), isFalse);
    expect(notices, ['неверный пароль']);
    expect(controller.saving, isFalse);
  });

  test('отзыв чужой сессии', () async {
    final session = aSession(id: 9);
    final slow = auth.hold('revokeSession');
    final first = controller.revoke(session);
    expect(controller.isRevoking(session), isTrue);
    await controller.revoke(session);
    slow.complete();
    await first;
    expect(auth.calls.where((c) => c.startsWith('revoke')), hasLength(1));
    auth.fail('revokeSession');
    await controller.revoke(session);
    expect(notices, ['Сессия отозвана', 'отказ']);
  });

  test('выгрузка сведений', () async {
    expect(await controller.exportMetadata(), {'version': 1});
    system.fail('export');
    expect(await controller.exportMetadata(), isNull);
    expect(notices, ['отказ']);
  });

  test('закрытый экран настройки не меняет', () async {
    final slow = settings.hold('save');
    final saving = controller.save(const SettingsPatch(language: 'en'));
    controller.dispose();
    slow.complete();
    await saving;
    expect(current.version, 3);
    expect(notices, isEmpty);
  });
}
