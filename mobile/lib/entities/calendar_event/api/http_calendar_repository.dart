import '../../../shared/api/api_client.dart';
import '../../../shared/api/api_exception.dart';
import '../model/calendar_event.dart';
import '../model/calendar_repository.dart';
import 'calendar_event_dto.dart';

class HttpCalendarRepository implements CalendarRepository {
  HttpCalendarRepository(this._api);

  /// Запись в календарь идёт через отдельный сервис и бывает долгой.
  static const _writeTimeout = Duration(seconds: 25);

  final ApiClient _api;

  @override
  Future<List<CalendarEvent>> events({String? from, String? to}) async {
    final query = [
      if (from != null) 'from=$from',
      if (to != null) 'to=$to',
    ].join('&');
    final data = await _api.sendForMap(
      'GET',
      query.isEmpty ? '/api/calendar' : '/api/calendar?$query',
    );
    return _list(data['events'], calendarEventFromJson);
  }

  @override
  Future<CalendarEvent> create(
    CalendarEventDraft draft, {
    required String timezone,
  }) async => _saved(
    await _api.sendForMap(
      'POST',
      '/api/calendar/events',
      timeout: _writeTimeout,
      body: {
        'title': draft.title,
        'start': draft.start,
        'end': draft.end,
        if (draft.description.isNotEmpty) 'description': draft.description,
        if (draft.allowConflicts) 'allow_conflicts': true,
        if (timezone.isNotEmpty) 'timezone': timezone,
      },
    ),
  );

  @override
  Future<CalendarEvent> update(
    String id,
    CalendarEventDraft draft, {
    required int expectedRevision,
  }) async => _saved(
    await _api.sendForMap(
      'PATCH',
      '/api/calendar/events/${Uri.encodeComponent(id)}',
      timeout: _writeTimeout,
      body: {
        'title': draft.title,
        'start': draft.start,
        'end': draft.end,
        'description': draft.description,
        'expected_revision': expectedRevision,
        if (draft.allowConflicts) 'allow_conflicts': true,
      },
    ),
  );

  CalendarEvent _saved(Map<String, dynamic> data) =>
      calendarEventFromJson((data['event'] as Map<String, dynamic>?) ?? data);

  @override
  Future<void> delete(String id) async {
    await _api.send(
      'DELETE',
      '/api/calendar/events/${Uri.encodeComponent(id)}',
      timeout: _writeTimeout,
    );
  }

  @override
  Future<CalendarConflictResult> conflicts({
    required String start,
    required String end,
    String? excludeEventId,
  }) async => calendarConflictResultFromJson(
    await _api.sendForMap(
      'POST',
      '/api/calendar/conflicts',
      body: {
        'start': start,
        'end': end,
        if (excludeEventId != null && excludeEventId.isNotEmpty)
          'exclude_event_id': excludeEventId,
      },
    ),
  );

  @override
  Future<List<FreeSlot>> freeSlots({
    required String date,
    int durationMinutes = 60,
  }) async {
    final data = await _api.sendForMap(
      'GET',
      '/api/calendar/free-slots?date=$date&duration_minutes=$durationMinutes',
    );
    return _list(data['slots'], freeSlotFromJson);
  }

  @override
  Future<List<CalendarUnknownOp>> unknownOperations() async {
    try {
      final data = await _api.sendForMap(
        'GET',
        '/api/calendar/operations/unknown',
      );
      return _list(data['operations'], calendarUnknownOpFromJson);
    } on ApiException catch (e) {
      // Старые серверы такие операции не ведут.
      if (e.isNotFound) return const [];
      rethrow;
    }
  }

  @override
  Future<bool> checkOperation(
    CalendarUnknownOp operation,
    OperationCheck check,
  ) async {
    final data = await _api.sendForMap(
      'POST',
      '/api/calendar/operations/${operation.id}/reconcile',
      body: {
        'action': switch (check) {
          OperationCheck.verify => 'verify',
          OperationCheck.confirmApplied => 'confirm_applied',
          OperationCheck.confirmNotApplied => 'confirm_not_applied',
        },
        'apply': check == OperationCheck.verify,
        'expected_revision': operation.revision,
      },
    );
    return data['resolved'] == true;
  }

  static List<T> _list<T>(
    Object? items,
    T Function(Map<String, dynamic>) parse,
  ) => ((items as List?) ?? const [])
      .whereType<Map<String, dynamic>>()
      .map(parse)
      .toList();
}
