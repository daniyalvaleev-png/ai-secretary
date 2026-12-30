import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/entities/calendar_event/calendar_event.dart';
import 'package:secretary_app/features/edit_calendar_event/model/event_editor_controller.dart';
import 'package:secretary_app/features/edit_calendar_event/model/event_form.dart';

import '../support/fakes.dart';

void main() {
  final now = DateTime(2026, 12, 31, 12);

  group('поля', () {
    test('новое событие — на завтра, даже через границу года', () {
      final form = EventForm.blank(now);
      expect(form.start, '2027-01-01 10:00');
      expect(form.end, '2027-01-01 11:00');
    });

    test('существующее событие разбирается на дату и время', () {
      final form = EventForm.of(
        anEvent(
          start: '2026-11-16 22:00',
          end: '2026-11-17 01:30',
          description: 'в баре',
        ),
        now,
      );
      expect(form.start, '2026-11-16 22:00');
      expect(form.end, '2026-11-17 01:30');
      expect(form.description, 'в баре');
    });

    test('неполные данные сервера не ломают форму', () {
      final form = EventForm.of(anEvent(start: '2026-11-16', end: ''), now);
      expect(form.start, '2026-11-16 10:00');
      expect(form.end, '2026-11-16 11:00');
    });

    test('без даты окончания событие заканчивается в тот же день', () {
      const form = EventForm(
        title: '',
        startDate: ' 2026-11-16 ',
        endDate: ' ',
        startTime: '10:00',
        endTime: '12:00',
      );
      expect(form.end, '2026-11-16 12:00');
    });
  });

  group('сохранение', () {
    late FakeCalendar calendar;
    late EventEditorController controller;
    const form = EventForm(
      title: ' Обед ',
      startDate: '2026-11-16',
      endDate: '2026-11-16',
      startTime: '13:00',
      endTime: '14:00',
      description: ' кафе ',
    );

    setUp(() {
      calendar = FakeCalendar();
      controller = EventEditorController(calendar, timezone: 'Europe/Moscow');
    });

    tearDown(() => controller.dispose());

    test('новое событие уходит с часовым поясом', () async {
      expect(await controller.submit(form), isTrue);
      expect(calendar.calls, ['create Europe/Moscow']);
      expect(calendar.saved!.title, 'Обед');
      expect(calendar.saved!.description, 'кафе');
      expect(calendar.saved!.allowConflicts, isFalse);
    });

    test('правка уходит с версией, которую видел пользователь', () async {
      final editor = EventEditorController(
        calendar,
        timezone: '',
        existing: anEvent(revision: 4),
      );
      expect(await editor.submit(form), isTrue);
      expect(calendar.calls, ['update e1@4']);
      editor.dispose();
    });

    test('без названия не сохраняется', () async {
      final saved = await controller.submit(EventForm.blank(now));
      expect(saved, isFalse);
      expect(controller.error!.ru, 'Укажите название события');
      expect(calendar.calls, isEmpty);
    });

    test('согласие на пересечение сгорает, если время сменили', () async {
      calendar
        ..overlapping = [anEvent()]
        ..slots = [
          for (var i = 0; i < 6; i++) FreeSlot(start: '$i', end: '$i'),
        ];
      await controller.findConflicts(form);
      expect(controller.conflicts, hasLength(1));
      expect(controller.freeSlots, hasLength(4));

      controller.setAllowConflicts(true);
      expect(controller.allowConflicts, isTrue);
      controller.intervalChanged();
      expect(controller.allowConflicts, isFalse);
      expect(controller.conflicts, isEmpty);
      expect(controller.freeSlots, isEmpty);
    });

    test(
      'согласие уходит на сервер, а новое пересечение его отменяет',
      () async {
        controller.setAllowConflicts(true);
        calendar.fail('create', const Refusal('занято', isConflict: true));
        expect(await controller.submit(form), isFalse);
        expect(calendar.saved!.allowConflicts, isTrue);
        expect(controller.error!.ru, 'занято');
        expect(controller.allowConflicts, isFalse);
      },
    );

    for (final step in ['conflicts', 'freeSlots']) {
      test('ответ $step для прошлого времени не показывается', () async {
        calendar.overlapping = [anEvent()];
        final slow = calendar.hold(step);
        final checking = controller.findConflicts(form);
        await pumpEventQueue();
        controller.intervalChanged();
        slow.complete();
        await checking;
        expect(controller.conflicts, isEmpty);
        expect(controller.busy, isFalse);
      });
    }

    test('ошибка проверки видна', () async {
      calendar.fail('conflicts');
      await controller.findConflicts(form);
      expect(controller.error!.ru, 'отказ');
    });

    test('пока идёт сохранение, кнопки не действуют', () async {
      final slow = calendar.hold('create');
      final first = controller.submit(form);
      expect(await controller.submit(form), isFalse);
      await controller.findConflicts(form);
      slow.complete();
      await first;
      expect(calendar.calls, hasLength(1));
    });
  });
}
