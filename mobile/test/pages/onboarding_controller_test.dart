import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/entities/user_settings/user_settings.dart';
import 'package:secretary_app/pages/onboarding/model/onboarding_controller.dart';

import '../support/fakes.dart';

void main() {
  late FakeSettings settings;
  late FakeAccounts accounts;
  late OnboardingController controller;
  late List<UserSettings> updates;
  late int completed;
  const answers = SettingsPatch(displayName: 'Павел');

  setUp(() {
    settings = FakeSettings();
    accounts = FakeAccounts();
    updates = [];
    completed = 0;
    controller = OnboardingController(
      settingsRepository: settings,
      accounts: accounts,
      initial: UserSettings(version: 1),
      onSettingsUpdated: updates.add,
      onCompleted: () => completed++,
    );
  });

  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });

  Future<void> goTo(OnboardingStep step) async {
    while (controller.step != step) {
      await controller.next(answers);
    }
  }

  test('каждый шаг сохраняется, шаг с ящиком можно пропустить', () async {
    await goTo(OnboardingStep.finish);
    expect(settings.calls, ['save 1', 'save 2', 'save 3']);
    expect(accounts.calls, isEmpty);
    await controller.next(answers);
    expect(settings.patch!.onboardingCompleted, isTrue);
    expect(completed, 1);
    expect(updates, hasLength(4));
  });

  test('назад — без сохранения и не дальше первого шага', () async {
    controller.back();
    expect(controller.step, OnboardingStep.profile);
    await goTo(OnboardingStep.region);
    controller.back();
    expect(controller.step, OnboardingStep.profile);
  });

  test('без сохранения дальше не пускает', () async {
    settings.fail('save');
    await controller.next(answers);
    expect(controller.step, OnboardingStep.profile);
    expect(controller.error!.ru, 'отказ');
    expect(controller.busy, isFalse);
  });

  test('после чужой правки повтор идёт с новой версией', () async {
    settings
      ..fail('save', const Refusal('устарело', isConflict: true))
      ..current = UserSettings(version: 6);
    await controller.next(answers);
    settings.recover('save');
    await controller.next(answers);
    expect(settings.calls, ['save 1', 'load', 'save 6']);
    expect(controller.step, OnboardingStep.region);
  });

  test('если и перечитать не вышло, ответы остаются на экране', () async {
    settings
      ..fail('save', const Refusal('устарело', isConflict: true))
      ..fail('load');
    await controller.next(answers);
    expect(controller.error!.ru, 'устарело');
    expect(updates, isEmpty);
  });

  test('пропуск закрывает мастер, только если это удалось запомнить', () async {
    settings.fail('save');
    await controller.skip();
    expect(completed, 0);
    settings.recover('save');
    await controller.skip();
    expect(completed, 1);
  });

  test('пока идёт сохранение, кнопки не действуют', () async {
    final slow = settings.hold('save');
    final first = controller.next(answers);
    await controller.next(answers);
    await controller.finish();
    await controller.skip();
    await controller.connectAccount(anAccountDraft());
    controller.back();
    slow.complete();
    await first;
    expect(settings.calls, ['save 1']);
  });

  test('после закрытия мастера ничего не меняется', () async {
    final slow = settings.hold('save');
    final first = controller.next(answers);
    controller.dispose();
    slow.complete();
    await first;
    expect(updates, isEmpty);
    expect(controller.step, OnboardingStep.profile);
  });

  group('первый ящик', () {
    setUp(() => goTo(OnboardingStep.account));

    test('сохраняется, проверяется и начинает синхронизацию', () async {
      await controller.connectAccount(anAccountDraft());
      expect(controller.test!.ok, isTrue);
      await controller.connectAccount(anAccountDraft());
      expect(accounts.calls, [
        'create me@mail.ru',
        'testConnection 5',
        'update 5',
        'testConnection 5',
      ]);
      await goTo(OnboardingStep.finish);
      expect(accounts.calls.last, 'requestSync 5');
      expect(controller.syncNote!.ru, startsWith('Синхронизация поставлена'));
    });

    test('адрес без собаки на сервер не уходит', () async {
      await controller.connectAccount(anAccountDraft(sender: 'почта'));
      expect(
        controller.error!.ru,
        'Укажите корректный email-адрес отправителя',
      );
      expect(accounts.calls, isEmpty);
    });

    test('отказ сохранить', () async {
      accounts.fail('create');
      await controller.connectAccount(anAccountDraft());
      expect(controller.error!.ru, 'отказ');
      expect(controller.account, isNull);
    });

    test('ящик сохранён, даже если проверка не удалась', () async {
      accounts.fail('testConnection');
      await controller.connectAccount(anAccountDraft());
      expect(controller.account!.id, 5);
      expect(controller.error!.ru, startsWith('Аккаунт сохранён, но'));
    });

    test('выключенная синхронизация не мешает закончить', () async {
      await controller.connectAccount(anAccountDraft());
      accounts.fail('requestSync');
      await goTo(OnboardingStep.finish);
      expect(controller.syncNote!.ru, contains('(отказ)'));
    });
  });
}
