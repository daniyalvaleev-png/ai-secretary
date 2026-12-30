import '../model/calendar_event.dart';

CalendarUnknownOp calendarUnknownOpFromJson(Map<String, dynamic> j) =>
    CalendarUnknownOp(
      id: (j['id'] as num).toInt(),
      operation: j['operation'] as String? ?? '',
      eventId: j['event_id'] as String? ?? '',
      title: j['title'] as String? ?? '',
      startRfc3339: j['start_rfc3339'] as String? ?? '',
      endRfc3339: j['end_rfc3339'] as String? ?? '',
      status: j['status'] as String? ?? 'unknown',
      lastErrorCode: j['last_error_code'] as String? ?? '',
      revision: (j['revision'] as num?)?.toInt() ?? 1,
    );

CalendarEvent calendarEventFromJson(Map<String, dynamic> j) => CalendarEvent(
  id: j['id'] as String? ?? '',
  title: j['title'] as String? ?? '',
  start: j['start'] as String? ?? '',
  end: j['end'] as String? ?? '',
  weekday: j['weekday'] as String? ?? '',
  description: j['description'] as String? ?? '',
  timezone: j['timezone'] as String? ?? '',
  source: j['source'] as String? ?? '',
  sourceRef: j['source_ref'] as String? ?? '',
  revision: (j['revision'] as num?)?.toInt() ?? 1,
  free: j['free'] as bool? ?? false,
);

CalendarConflictResult calendarConflictResultFromJson(Map<String, dynamic> j) =>
    CalendarConflictResult(
      hasConflicts: j['has_conflicts'] as bool? ?? false,
      conflicts: ((j['conflicts'] as List?) ?? const [])
          .map((e) => calendarEventFromJson(e as Map<String, dynamic>))
          .toList(),
    );

FreeSlot freeSlotFromJson(Map<String, dynamic> j) => FreeSlot(
  start: j['start'] as String? ?? '',
  end: j['end'] as String? ?? '',
);
