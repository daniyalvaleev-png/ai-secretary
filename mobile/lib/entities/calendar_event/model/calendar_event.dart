class CalendarUnknownOp {
  CalendarUnknownOp({
    required this.id,
    required this.operation,
    this.eventId = '',
    this.title = '',
    this.startRfc3339 = '',
    this.endRfc3339 = '',
    this.status = 'unknown',
    this.lastErrorCode = '',
    this.revision = 1,
  });

  final int id;
  final String operation;
  final String eventId;
  final String title;
  final String startRfc3339;
  final String endRfc3339;
  final String status;
  final String lastErrorCode;
  final int revision;
}

/// Событие календаря из GET /api/calendar или /api/calendar/events
class CalendarEvent {
  CalendarEvent({
    this.id = '',
    required this.title,
    required this.start,
    required this.end,
    required this.weekday,
    this.description = '',
    this.timezone = '',
    this.source = '',
    this.sourceRef = '',
    this.revision = 1,
    this.free = false,
  });

  final String id;
  final String title;
  final String start;
  final String end;
  final String weekday;
  final String description;
  final String timezone;
  final String source;
  final String sourceRef;
  final int revision;
  final bool free;
}

class CalendarConflictResult {
  CalendarConflictResult({required this.hasConflicts, required this.conflicts});

  final bool hasConflicts;
  final List<CalendarEvent> conflicts;
}

class FreeSlot {
  FreeSlot({required this.start, required this.end});

  final String start;
  final String end;
}
