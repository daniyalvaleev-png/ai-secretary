import '../../../entities/calendar_event/calendar_event.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/i18n/l10n.dart';

/// События за выбранный период и операции, исход которых неизвестен.
class CalendarController extends Controller {
  CalendarController(
    this._calendar, {
    required this.onNotice,
    this._now = DateTime.now,
  });

  static const ranges = [1, 7, 14, 30];

  /// Этот период сервер отдаёт сам, без указания дат.
  static const _defaultRange = 7;

  final CalendarRepository _calendar;
  final void Function(Phrase notice) onNotice;
  final DateTime Function() _now;

  List<CalendarEvent>? _events;
  List<CalendarUnknownOp> _unknown = const [];
  String? _error;
  String _query = '';
  int _rangeDays = _defaultRange;
  int _request = 0;
  final Set<int> _busyOperations = {};
  final Set<String> _busyEvents = {};

  /// `null` — ещё ни разу не загрузились.
  List<CalendarEvent>? get visible {
    final events = _events;
    return events == null ? null : searchEvents(events, _query);
  }

  List<CalendarUnknownOp> get unknownOperations => _unknown;
  String? get error => _error;
  int get rangeDays => _rangeDays;

  bool isChecking(CalendarUnknownOp operation) =>
      _busyOperations.contains(operation.id);

  int get todayCount {
    final today = isoDate(_now());
    return (_events ?? const []).where((e) => dayOf(e.start) == today).length;
  }

  void search(String text) => update(() => _query = text);

  void selectRange(int days) {
    update(() => _rangeDays = days);
    load();
  }

  Future<void> load() async {
    final request = ++_request;
    try {
      final events = await _loadRange();
      final unknown = await _calendar.unknownOperations();
      if (request != _request) return;
      update(() {
        _events = events;
        _unknown = unknown;
        _error = null;
      });
    } on AppFailure catch (e) {
      if (request == _request) update(() => _error = e.message);
    }
  }

  Future<List<CalendarEvent>> _loadRange() {
    if (_rangeDays == _defaultRange) return _calendar.events();
    final today = _now();
    final last = _rangeDays == 1
        ? today
        : today.add(Duration(days: _rangeDays));
    return _calendar.events(from: isoDate(today), to: isoDate(last));
  }

  Future<void> checkOperation(
    CalendarUnknownOp operation,
    OperationCheck check,
  ) => _guard(_busyOperations, operation.id, () async {
    final resolved = await _calendar.checkOperation(operation, check);
    return resolved
        ? const Phrase(
            'Операция календаря сверена',
            'Calendar operation reconciled',
          )
        : const Phrase(
            'Результат не подтверждён. Проверьте календарь вручную.',
            'Outcome unconfirmed. Check the calendar manually.',
          );
  });

  Future<void> delete(CalendarEvent event) =>
      _guard(_busyEvents, event.id, () async {
        await _calendar.delete(event.id);
        return const Phrase('Событие удалено', 'Event deleted');
      });

  /// Не даёт запустить одно и то же действие дважды.
  Future<void> _guard<K>(
    Set<K> busy,
    K key,
    Future<Phrase> Function() action,
  ) async {
    if (busy.contains(key)) return;
    update(() => busy.add(key));
    try {
      final notice = await action();
      if (isDisposed) return;
      onNotice(notice);
      load();
    } on AppFailure catch (e) {
      if (!isDisposed) onNotice(Phrase.plain(e.message));
    } finally {
      update(() => busy.remove(key));
    }
  }
}
