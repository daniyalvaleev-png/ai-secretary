import '../../../entities/calendar_event/calendar_event.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';
import 'event_form.dart';

/// Создание и правка события: проверка пересечений, подбор окна, сохранение.
class EventEditorController extends Controller {
  EventEditorController(
    this._calendar, {
    required this.timezone,
    this.existing,
  });

  static const _suggestedSlots = 4;

  final CalendarRepository _calendar;
  final String timezone;

  /// `null` — создаём новое событие.
  final CalendarEvent? existing;

  bool _busy = false;
  bool _allowConflicts = false;
  Phrase? _error;
  List<CalendarEvent> _conflicts = const [];
  List<FreeSlot> _freeSlots = const [];
  int _interval = 0;

  bool get busy => _busy;
  bool get allowConflicts => _allowConflicts;
  Phrase? get error => _error;
  List<CalendarEvent> get conflicts => _conflicts;
  List<FreeSlot> get freeSlots => _freeSlots;

  /// Согласие на пересечение действует только для времени, на котором его дали.
  void intervalChanged() => update(() {
    _interval++;
    _allowConflicts = false;
    _conflicts = const [];
    _freeSlots = const [];
  });

  void setAllowConflicts(bool value) => update(() => _allowConflicts = value);

  Future<void> findConflicts(EventForm form) async {
    if (!_begin()) return;
    final interval = _interval;
    try {
      final result = await _calendar.conflicts(
        start: form.start,
        end: form.end,
        excludeEventId: existing?.id,
      );
      if (interval != _interval) return;
      final slots = await _calendar.freeSlots(date: form.startDate.trim());
      if (interval != _interval) return;
      _allowConflicts = false;
      _conflicts = result.conflicts;
      _freeSlots = slots.take(_suggestedSlots).toList();
    } on AppFailure catch (e) {
      _error = Phrase.plain(e.message);
    } finally {
      _end();
    }
  }

  /// `true`, если событие сохранено.
  Future<bool> submit(EventForm form) async {
    if (_busy) return false;
    if (form.title.trim().isEmpty) {
      update(
        () => _error = const Phrase(
          'Укажите название события',
          'Title is required',
        ),
      );
      return false;
    }
    _begin();
    try {
      await _save(
        CalendarEventDraft(
          title: form.title.trim(),
          start: form.start,
          end: form.end,
          description: form.description.trim(),
          allowConflicts: _allowConflicts,
        ),
      );
      return true;
    } on AppFailure catch (e) {
      _error = Phrase.plain(e.message);
      // Пока окно было открыто, в календаре появилось новое пересечение.
      if (e.isConflict) _allowConflicts = false;
      return false;
    } finally {
      _end();
    }
  }

  Future<void> _save(CalendarEventDraft draft) {
    final event = existing;
    return event == null
        ? _calendar.create(draft, timezone: timezone)
        : _calendar.update(event.id, draft, expectedRevision: event.revision);
  }

  bool _begin() {
    if (_busy) return false;
    update(() {
      _busy = true;
      _error = null;
    });
    return true;
  }

  void _end() => update(() => _busy = false);
}
