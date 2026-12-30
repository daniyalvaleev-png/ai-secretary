import '../../../entities/calendar_event/calendar_event.dart';
import '../../../shared/i18n/dates.dart';

/// Поля окна события в том виде, как их вводит человек.
class EventForm {
  const EventForm({
    required this.title,
    required this.startDate,
    required this.endDate,
    required this.startTime,
    required this.endTime,
    this.description = '',
  });

  /// Новое событие предлагаем на завтра, с 10 до 11.
  factory EventForm.blank(DateTime now) {
    final tomorrow = isoDate(now.add(const Duration(days: 1)));
    return EventForm(
      title: '',
      startDate: tomorrow,
      endDate: tomorrow,
      startTime: _defaultStart,
      endTime: _defaultEnd,
    );
  }

  factory EventForm.of(CalendarEvent event, DateTime now) {
    final blank = EventForm.blank(now);
    String orElse(String text, String fallback) =>
        text.isEmpty ? fallback : text;
    final startDate = orElse(dayOf(event.start), blank.startDate);
    return EventForm(
      title: event.title,
      startDate: startDate,
      endDate: orElse(dayOf(event.end), startDate),
      startTime: orElse(clockOf(event.start), _defaultStart),
      endTime: orElse(clockOf(event.end), _defaultEnd),
      description: event.description,
    );
  }

  static const _defaultStart = '10:00';
  static const _defaultEnd = '11:00';

  final String title;
  final String startDate;
  final String endDate;
  final String startTime;
  final String endTime;
  final String description;

  String get start => '${startDate.trim()} ${startTime.trim()}';

  /// Пустая дата окончания означает тот же день.
  String get end {
    final date = endDate.trim().isEmpty ? startDate.trim() : endDate.trim();
    return '$date ${endTime.trim()}';
  }
}
