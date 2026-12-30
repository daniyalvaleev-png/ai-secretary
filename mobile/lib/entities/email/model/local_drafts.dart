/// Несохранённая правка черновика на устройстве.
class LocalDraft {
  const LocalDraft(this.text, {this.revision});

  final String text;

  /// Версия письма, поверх которой правили.
  final int? revision;
}

/// Правки, которые ещё не ушли на сервер. Хранятся в защищённом хранилище
/// отдельно для каждого сервера и владельца.
abstract interface class LocalDrafts {
  Future<LocalDraft?> read(int uid, {required int accountId});

  Future<void> write(int uid, LocalDraft draft, {required int accountId});

  Future<void> clear(int uid);

  Future<void> clearAccount(int accountId);

  /// Черновик от старой версии приложения. Он не помнит, с какого он сервера,
  /// поэтому восстанавливается только с согласия пользователя.
  Future<String?> readLegacy(int uid, {required int accountId});

  Future<void> adoptLegacy(int uid, String text, {required int accountId});
}
