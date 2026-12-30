import 'calendar_event.dart';

/// Сервер присылает «ГГГГ-ММ-ДД ЧЧ:ММ» в часовом поясе пользователя, поэтому
/// день и время берутся из строки: пересчёт в пояс телефона сдвинул бы встречу.
String dayOf(String moment) =>
    moment.length >= 10 ? moment.substring(0, 10) : '';

String clockOf(String moment) =>
    moment.length >= 16 ? moment.substring(11, 16) : '';

bool spansSeveralDays(CalendarEvent event) {
  final start = dayOf(event.start);
  final end = dayOf(event.end);
  return start.isNotEmpty && end.isNotEmpty && start != end;
}

/// События, где [text] есть в названии или описании.
List<CalendarEvent> searchEvents(List<CalendarEvent> events, String text) {
  final query = text.trim().toLowerCase();
  if (query.isEmpty) return events;
  return events
      .where(
        (e) =>
            e.title.toLowerCase().contains(query) ||
            e.description.toLowerCase().contains(query),
      )
      .toList();
}

/// Раскладывает события по дням, сохраняя порядок сервера.
Map<String, List<CalendarEvent>> groupByDay(List<CalendarEvent> events) {
  final days = <String, List<CalendarEvent>>{};
  for (final event in events) {
    final day = dayOf(event.start);
    days.putIfAbsent(day.isEmpty ? event.start : day, () => []).add(event);
  }
  return days;
}
