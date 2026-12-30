/// Сбой, который приложение умеет объяснить человеку.
///
/// Логика экранов знает только этот контракт. Что случилось на самом деле —
/// код 409, обрыв сети или повреждённый ответ, — решает слой, который ходил за
/// данными.
abstract interface class AppFailure implements Exception {
  String get message;

  /// Сессия отозвана или истекла.
  bool get isUnauthorized;

  /// Данные на сервере успели измениться.
  bool get isConflict;

  /// Пока ждали ответ, пользователь вышел или вошёл заново: ответ чужой.
  bool get isSessionChanged;

  /// Связь пропала, но сессия цела.
  bool get isTransientNetwork;
}
