import 'calendar_event.dart';

/// Поля события, которые вводит пользователь.
class CalendarEventDraft {
  const CalendarEventDraft({
    required this.title,
    required this.start,
    required this.end,
    this.description = '',
    this.allowConflicts = false,
  });

  final String title;

  /// Дата и время в виде «ГГГГ-ММ-ДД ЧЧ:ММ», в часовом поясе пользователя.
  final String start;
  final String end;
  final String description;

  /// Пользователь видел пересечения и согласился с ними.
  final bool allowConflicts;
}

/// Чем закончилась операция, ответ на которую потерялся.
enum OperationCheck { verify, confirmApplied, confirmNotApplied }

abstract interface class CalendarRepository {
  /// Без границ сервер отдаёт ближайшую неделю. Даты — «ГГГГ-ММ-ДД».
  Future<List<CalendarEvent>> events({String? from, String? to});

  Future<CalendarEvent> create(
    CalendarEventDraft draft, {
    required String timezone,
  });

  Future<CalendarEvent> update(
    String id,
    CalendarEventDraft draft, {
    required int expectedRevision,
  });

  Future<void> delete(String id);

  Future<CalendarConflictResult> conflicts({
    required String start,
    required String end,
    String? excludeEventId,
  });

  Future<List<FreeSlot>> freeSlots({
    required String date,
    int durationMinutes = 60,
  });

  Future<List<CalendarUnknownOp>> unknownOperations();

  /// `true`, если исход операции теперь известен.
  Future<bool> checkOperation(
    CalendarUnknownOp operation,
    OperationCheck check,
  );
}
