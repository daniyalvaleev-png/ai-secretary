import 'session.dart';

/// Защищённое хранилище устройства не открылось или не записалось.
class SessionStorageFailure implements Exception {
  const SessionStorageFailure();
}

/// Вход, выход и всё, что связано с сессией на сервере и на устройстве.
abstract interface class AuthRepository {
  String get serverAddress;

  /// Пустой адрес не меняет текущий сервер.
  void useServer(String address);

  /// Сессия живёт в cookie сервера, и стереть её только у себя нельзя.
  bool get sessionBelongsToServer;

  set onSessionLost(void Function()? handler);

  Future<SetupStatus> setupStatus();

  Future<String> signIn({required String login, required String password});

  Future<String> createOwner({
    required String login,
    required String password,
    required String setupCode,
  });

  /// Запоминает только что открытую сессию и её сервер на устройстве.
  Future<void> remember();

  /// Узнаёт владельца открытой сессии.
  Future<String> identify();

  /// Поднимает сохранённую сессию. `null` — её нет или сервер её отозвал.
  /// Сбой сети выбрасывается: сессия при этом остаётся целой.
  Future<String?> restore();

  Future<void> signOut();

  Future<void> signOutEverywhere();

  /// Стирает сессию с устройства.
  Future<void> forget();

  Future<List<SessionInfo>> sessions();

  Future<void> revokeSession(int id);

  /// Остальные сессии сервер при этом отзывает, а текущей выдаёт новый ключ.
  Future<void> changePassword({required String current, required String next});
}
