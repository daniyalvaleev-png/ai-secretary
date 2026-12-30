const minSyncIntervalSeconds = 30;
const maxSyncIntervalSeconds = 86400;

/// Интервал синхронизации из поля ввода. `null` — число не подходит.
int? parseSyncInterval(String text) {
  final seconds = int.tryParse(text.trim());
  if (seconds == null ||
      seconds < minSyncIntervalSeconds ||
      seconds > maxSyncIntervalSeconds) {
    return null;
  }
  return seconds;
}

final _clock = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');

/// Время суток в формате ЧЧ:ММ, от 00:00 до 23:59.
bool isClockTime(String text) => _clock.hasMatch(text);
