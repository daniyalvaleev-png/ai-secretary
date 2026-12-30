import 'system.dart';

abstract interface class SystemRepository {
  /// Состояние частей сервера: имя → `ok`, `unavailable` и так далее.
  Future<Map<String, String>> status();

  Future<BackupStatus> backup();

  /// Настройки и сведения о данных без паролей и ключей.
  Future<Map<String, dynamic>> exportMetadata();
}
