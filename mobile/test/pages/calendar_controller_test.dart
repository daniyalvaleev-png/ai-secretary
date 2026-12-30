import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/entities/calendar_event/calendar_event.dart';
import 'package:secretary_app/pages/calendar/model/calendar_controller.dart';

import '../support/fakes.dart';

void main() {
  late FakeCalendar calendar;
  late CalendarController controller;
  late List<String> notices;

  setUp(() {
    calendar = FakeCalendar();
    notices = [];
    controller = CalendarController(
      calendar,
      onNotice: (n) => notices.add(n.ru),
      now: () => DateTime(2026, 11, 16, 9),
    );
  });

  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });

  final lost = CalendarUnknownOp(id: 4, operation: 'create');

  test('неделю отдаёт сам сервер, остальные периоды — по датам', () async {
    await controller.load();
    for (final days in [1, 14, 30]) {
      controller.selectRange(days);
    }
    expect(calendar.calls, [
      'events null..null',
      'events 2026-11-16..2026-11-16',
      'events 2026-11-16..2026-11-30',
      'events 2026-11-16..2026-12-16',
    ]);
    expect(controller.rangeDays, 30);
  });

  test('до первого ответа списка нет, поиск отбирает по словам', () async {
    expect(controller.visible, isNull);
    expect(controller.todayCount, 0);
    calendar.items = [
      anEvent(),
      anEvent(id: 'e2', title: 'Врач', start: '2026-11-17 18:00'),
    ];
    await controller.load();
    expect(controller.visible, hasLength(2));
    expect(controller.todayCount, 1);
    controller.search('врач');
    expect(controller.visible!.single.id, 'e2');
  });

  test('ошибка видна, ответ на прошлый запрос не учитывается', () async {
    calendar.fail('events');
    await controller.load();
    expect(controller.error, 'отказ');
    calendar.recover('events');

    final slow = calendar.hold('events');
    calendar.items = [anEvent(id: 'старое')];
    final first = controller.load();
    calendar.items = [anEvent(id: 'новое')];
    await controller.load();
    calendar.fail('events');
    slow.complete();
    await first;
    expect(controller.visible!.single.id, 'новое');
    expect(controller.error, isNull);
  });

  test('запоздавший успешный ответ тоже не учитывается', () async {
    final slow = calendar.hold('events');
    final first = controller.load();
    calendar.items = [anEvent(id: 'новое')];
    await controller.load();
    calendar.items = [];
    slow.complete();
    await first;
    expect(controller.visible!.single.id, 'новое');
  });

  test('удаление сообщает об итоге и обновляет список', () async {
    await controller.delete(anEvent());
    expect(notices, ['Событие удалено']);
    expect(calendar.calls, ['delete e1', 'events null..null']);
  });

  test('отказ удалить виден', () async {
    calendar.fail('delete');
    await controller.delete(anEvent());
    expect(notices, ['отказ']);
  });

  test('сверка неясной операции', () async {
    await controller.checkOperation(lost, OperationCheck.verify);
    calendar.resolved = false;
    await controller.checkOperation(lost, OperationCheck.confirmApplied);
    expect(notices, [
      'Операция календаря сверена',
      'Результат не подтверждён. Проверьте календарь вручную.',
    ]);
  });

  test('одну операцию нельзя сверять дважды одновременно', () async {
    final slow = calendar.hold('checkOperation');
    final first = controller.checkOperation(lost, OperationCheck.verify);
    expect(controller.isChecking(lost), isTrue);
    await controller.checkOperation(lost, OperationCheck.verify);
    slow.complete();
    await first;
    expect(controller.isChecking(lost), isFalse);
    expect(calendar.calls.where((c) => c.startsWith('check')), hasLength(1));
  });

  test('закрытый экран сообщений не показывает', () async {
    final slow = calendar.hold('delete');
    final deleting = controller.delete(anEvent());
    controller.dispose();
    slow.complete();
    await deleting;
    expect(notices, isEmpty);
  });
}
