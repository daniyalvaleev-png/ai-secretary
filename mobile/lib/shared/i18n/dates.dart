const _monthsShortRu = [
  'янв',
  'февр',
  'марта',
  'апр',
  'мая',
  'июня',
  'июля',
  'авг',
  'сент',
  'окт',
  'нояб',
  'дек',
];
const _monthsRu = [
  'января',
  'февраля',
  'марта',
  'апреля',
  'мая',
  'июня',
  'июля',
  'августа',
  'сентября',
  'октября',
  'ноября',
  'декабря',
];
const _weekdaysRu = [
  'Понедельник',
  'Вторник',
  'Среда',
  'Четверг',
  'Пятница',
  'Суббота',
  'Воскресенье',
];

const _monthsShortEn = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];
const _monthsEn = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];
const _weekdaysEn = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

String twoDigits(int n) => n.toString().padLeft(2, '0');
String hhmm(DateTime d) => '${twoDigits(d.hour)}:${twoDigits(d.minute)}';
bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String shortDate(DateTime? d, {DateTime? now, bool isEn = false}) {
  if (d == null) return '';
  final n = now ?? DateTime.now();
  final diff = n.difference(d);
  if (!diff.isNegative && diff.inMinutes < 60) {
    if (diff.inMinutes <= 0) return isEn ? 'just now' : 'только что';
    return isEn ? '${diff.inMinutes}m ago' : '${diff.inMinutes} мин';
  }
  if (_sameDay(d, n)) return hhmm(d);
  if (_sameDay(d, n.subtract(const Duration(days: 1)))) {
    return isEn ? 'yesterday' : 'вчера';
  }
  if (d.year == n.year) {
    return isEn
        ? '${_monthsShortEn[d.month - 1]} ${d.day}'
        : '${d.day} ${_monthsShortRu[d.month - 1]}';
  }
  return '${twoDigits(d.day)}.${twoDigits(d.month)}.${d.year}';
}

String fullDate(DateTime? d, {DateTime? now, bool isEn = false}) {
  if (d == null) return '';
  final n = now ?? DateTime.now();
  if (_sameDay(d, n)) {
    return isEn ? 'today at ${hhmm(d)}' : 'сегодня в ${hhmm(d)}';
  }
  if (_sameDay(d, n.subtract(const Duration(days: 1)))) {
    return isEn ? 'yesterday at ${hhmm(d)}' : 'вчера в ${hhmm(d)}';
  }
  return isEn
      ? '${_monthsEn[d.month - 1]} ${d.day} at ${hhmm(d)}'
      : '${d.day} ${_monthsRu[d.month - 1]} в ${hhmm(d)}';
}

String dayTitle(DateTime d, {DateTime? now, bool isEn = false}) {
  final n = now ?? DateTime.now();
  if (_sameDay(d, n)) {
    return isEn
        ? 'Today, ${_monthsEn[d.month - 1]} ${d.day}'
        : 'Сегодня, ${d.day} ${_monthsRu[d.month - 1]}';
  }
  if (_sameDay(d, n.add(const Duration(days: 1)))) {
    return isEn
        ? 'Tomorrow, ${_monthsEn[d.month - 1]} ${d.day}'
        : 'Завтра, ${d.day} ${_monthsRu[d.month - 1]}';
  }
  if (_sameDay(d, n.subtract(const Duration(days: 1)))) {
    return isEn
        ? 'Yesterday, ${_monthsEn[d.month - 1]} ${d.day}'
        : 'Вчера, ${d.day} ${_monthsRu[d.month - 1]}';
  }
  return isEn
      ? '${_weekdaysEn[d.weekday - 1]}, ${_monthsEn[d.month - 1]} ${d.day}'
      : '${_weekdaysRu[d.weekday - 1]}, ${d.day} ${_monthsRu[d.month - 1]}';
}

/// Дата в виде «ГГГГ-ММ-ДД».
String isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${twoDigits(d.month)}-${twoDigits(d.day)}';

/// Местное время сервера: «2026-11-16 15:00» или с буквой T.
DateTime? parseLocal(String s) => DateTime.tryParse(s.replaceFirst(' ', 'T'));

String formatEpochMs(int ms, {bool isEn = false}) {
  if (ms <= 0) return '—';
  final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
  return fullDate(dt, isEn: isEn);
}
