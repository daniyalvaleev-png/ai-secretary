import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/entities/telegram/telegram.dart';
import 'package:secretary_app/features/link_telegram/link_telegram.dart';

import '../support/fakes.dart';

void main() {
  late FakeTelegram telegram;
  late TelegramLinkController controller;
  late List<String> notices;

  setUp(() {
    telegram = FakeTelegram();
    notices = [];
    controller = TelegramLinkController(
      telegram,
      onNotice: (n) => notices.add(n.ru),
    );
  });

  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });

  test('код остаётся на экране, пока он действует', () async {
    telegram.current = TelegramStatus(activeTokenExpiresAt: DateTime(2027));
    await controller.createLink();
    expect(controller.pendingLink!.code, 'ABC');
    await controller.load();
    expect(controller.pendingLink, isNotNull);
    telegram.current = TelegramStatus(linked: true);
    await controller.load();
    expect(controller.pendingLink, isNull);
    expect(controller.status!.linked, isTrue);
  });

  test('отвязка убирает код', () async {
    await controller.createLink();
    telegram.current = null;
    await controller.unlink();
    expect(controller.pendingLink, isNull);
    expect(notices.last, 'Telegram отключён');
  });

  test('отказ виден, непонятный ответ настройкам не мешает', () async {
    telegram.fail('createLink');
    await controller.createLink();
    expect(controller.error, 'отказ');
    telegram.fail('status', const FormatException());
    await controller.load();
    telegram.fail('status', const Refusal('нет связи'));
    await controller.load();
    expect(controller.error, 'нет связи');
    telegram.fail('status', const Refusal('чужое', isSessionChanged: true));
    await controller.load();
    expect(controller.error, 'нет связи');
  });

  test('ответ, начатый до выдачи кода, его не прячет', () async {
    final slow = telegram.hold('status');
    final loading = controller.load();
    await controller.createLink();
    slow.complete();
    await loading;
    expect(controller.pendingLink, isNotNull);
  });

  test('повторное нажатие ждёт ответа, закрытый экран молчит', () async {
    final slow = telegram.hold('createLink');
    final first = controller.createLink();
    expect(controller.busy, isTrue);
    await controller.createLink();
    controller.dispose();
    slow.complete();
    await first;
    expect(telegram.calls.where((c) => c == 'createLink'), hasLength(1));
    expect(notices, isEmpty);
  });
}
