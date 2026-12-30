import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/app/session/session_controller.dart';
import 'package:secretary_app/entities/session/session.dart';
import 'package:secretary_app/entities/user_settings/user_settings.dart';

import '../support/fakes.dart';

void main() {
  late FakeAuth auth;
  late FakeSettings settings;
  late SessionController session;
  late int ended;

  setUp(() {
    auth = FakeAuth();
    settings = FakeSettings()..current = UserSettings(version: 2);
    ended = 0;
    session = SessionController(
      auth: auth,
      settingsRepository: settings,
      onSessionEnded: () => ended++,
    );
  });

  tearDown(() => session.dispose());

  String unavailable() => (session.state as SessionUnavailable).reason.ru;

  group('запуск', () {
    test('сохранённая сессия открывает почту', () async {
      expect(session.state, isA<SessionRestoring>());
      await session.restore();
      expect((session.state as SignedIn).login, 'daniyal');
      expect(session.settings.version, 2);
    });

    test('без сессии — форма входа', () async {
      auth.savedLogin = null;
      await session.restore();
      expect(session.state, isA<SignedOut>());
    });

    test('сбой сети сессию не стирает', () async {
      settings.fail('load', const Refusal('нет связи'));
      await session.restore();
      expect(unavailable(), 'нет связи');
      expect(auth.calls, isNot(contains('forget')));

      settings.fail('load', const FormatException());
      await session.restore();
      expect(unavailable(), contains('https://gw'));

      settings.recover('load');
      await session.restore();
      expect(session.state, isA<SignedIn>());
    });

    test('отозванная сессия ведёт к форме входа', () async {
      settings.fail('load', const Refusal('', isUnauthorized: true));
      await session.restore();
      expect(session.state, isA<SignedOut>());
    });

    test('закрытое хранилище — не выход', () async {
      auth.fail('restore', const SessionStorageFailure());
      await session.restore();
      expect(unavailable(), startsWith('Защищённое хранилище недоступно'));
    });

    test('ответ прошлого запуска не учитывается', () async {
      final slow = auth.hold('restore');
      final first = session.restore();
      auth.savedLogin = null;
      await session.restore();
      auth.savedLogin = 'другой';
      slow.complete();
      await first;
      expect(session.state, isA<SignedOut>());
    });
  });

  group('вход', () {
    test('сначала запоминает сессию, потом открывает почту', () async {
      await session.completeSignIn('daniyal');
      expect(auth.calls, ['remember', 'identify']);
      expect(session.state, isA<SignedIn>());
    });

    test('без настроек почта не открывается', () async {
      settings.fail('load');
      await session.completeSignIn('daniyal');
      expect(unavailable(), 'Не удалось загрузить настройки');
    });

    test('сессию успели отозвать — вход не завершается', () async {
      for (final fails in [false, true]) {
        final slow = settings.hold('load');
        if (fails) settings.fail('load');
        final signingIn = session.completeSignIn('daniyal');
        await pumpEventQueue();
        auth.lost!();
        slow.complete();
        await signingIn;
        expect(session.state, isA<SignedOut>());
      }
    });
  });

  group('настройки', () {
    test('старая версия не вытесняет новую', () async {
      session.applySettings(UserSettings(version: 9));
      expect(session.settings.version, 1);
      await session.restore();
      session.applySettings(UserSettings(version: 5, language: 'en'));
      session.applySettings(UserSettings(version: 4));
      expect(session.settings.version, 5);
    });
  });

  group('выход', () {
    setUp(() => session.restore());

    test('после ответа сервера стирает сессию и настройки', () async {
      expect(await session.signOut(), isNull);
      expect(session.state, isA<SignedOut>());
      expect(session.settings.version, 1);
      expect(auth.calls, ['restore', 'signOut', 'forget']);
      expect(ended, 1);
    });

    test('без подтверждения сервера сессия остаётся', () async {
      auth.fail('signOut', const Refusal('нет связи'));
      expect(await session.signOut(), 'нет связи');
      auth.fail('signOutEverywhere', StateError('разбор'));
      expect(await session.signOutEverywhere(), contains('https://gw'));
      expect(session.state, isA<SignedIn>());
      expect(ended, 0);
    });

    test('стереть только на устройстве', () async {
      await session.signOutLocally();
      expect(auth.calls, ['restore', 'forget']);
      expect(session.state, isA<SignedOut>());
    });

    test('сессию в cookie может стереть только сервер', () async {
      auth
        ..sessionBelongsToServer = true
        ..fail('signOut', const Refusal('нет связи'));
      await session.signOutLocally();
      expect(unavailable(), 'нет связи');
      auth.recover('signOut');
      await session.signOutLocally();
      expect(session.state, isA<SignedOut>());
    });

    test('если хранилище не очистилось, об этом видно', () async {
      auth.fail('forget', const SessionStorageFailure());
      await session.signOutLocally();
      expect(unavailable(), 'Не удалось очистить защищённую сессию');
    });
  });
}
