import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/pages/login/model/login_controller.dart';

import '../support/fakes.dart';

void main() {
  late FakeAuth auth;
  late LoginController controller;
  late List<String> signedIn;
  Object? storageError;

  setUp(() {
    auth = FakeAuth();
    signedIn = [];
    storageError = null;
    controller = LoginController(
      auth,
      onSignedIn: (login) async {
        if (storageError != null) throw storageError!;
        signedIn.add(login);
      },
    );
  });

  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });

  Future<void> submit({
    String login = ' daniyal ',
    String password = 'secret-password',
    String repeated = 'secret-password',
    String code = ' 123 ',
  }) => controller.submit(
    login: login,
    password: password,
    server: 'https://new',
    repeatedPassword: repeated,
    setupCode: code,
  );

  test('вход на указанный сервер', () async {
    await submit();
    expect(controller.serverAddress, 'https://new');
    expect(signedIn, ['daniyal']);
    expect(controller.error, isNull);
  });

  test('пустые поля на сервер не уходят', () async {
    await submit(login: '  ');
    await submit(password: '');
    expect(controller.error!.ru, 'Введи логин и пароль');
    expect(auth.calls, isEmpty);
  });

  test('отказ сервера и закрытое хранилище объясняются по-разному', () async {
    auth.fail('signIn', const Refusal('неверный логин или пароль'));
    await submit();
    expect(controller.error!.ru, 'неверный логин или пароль');
    auth.recover('signIn');
    storageError = StateError('ключ');
    await submit();
    expect(controller.error!.ru, 'Не удалось открыть защищённое хранилище');
    expect(controller.loading, isFalse);
  });

  test('повторное нажатие ждёт ответа', () async {
    final slow = auth.hold('signIn');
    final first = submit();
    await submit();
    await controller.startRegistration(server: '');
    controller.cancelRegistration();
    slow.complete();
    await first;
    expect(auth.calls, ['signIn daniyal']);
  });

  test('если форму закрыли, вход не завершается', () async {
    final slow = auth.hold('signIn');
    final first = submit();
    controller.dispose();
    slow.complete();
    await first;
    expect(signedIn, isEmpty);
  });

  test('второго владельца создать нельзя', () async {
    await controller.startRegistration(server: 'https://new');
    expect(controller.registering, isFalse);
    expect(
      controller.error!.ru,
      'Владелец уже создан на этом сервере — выполните вход',
    );
  });

  group('создание владельца', () {
    setUp(() async {
      auth.initialized = false;
      await controller.startRegistration(server: 'https://new');
      auth.calls.clear();
    });

    test('проверяет пароль до отправки', () async {
      await submit(password: '123456789', repeated: '123456789');
      expect(controller.error!.ru, 'Пароль должен быть не короче 10 символов');
      await submit(repeated: 'другой-пароль');
      expect(controller.error!.ru, 'Пароли не совпадают');
      expect(auth.calls, isEmpty);
    });

    test('отправляет код настройки и сразу входит', () async {
      await submit();
      expect(auth.calls, ['createOwner daniyal 123']);
      expect(signedIn, ['daniyal']);
    });

    test('можно передумать', () {
      controller.cancelRegistration();
      expect(controller.registering, isFalse);
      expect(controller.canRegister, isTrue);
    });
  });
}
