import 'telegram.dart';

abstract interface class TelegramRepository {
  /// `null` — сервер не знает про Telegram.
  Future<TelegramStatus?> status();

  /// Одноразовый код, которым пользователь привязывает свой чат.
  Future<TelegramLinkToken> createLink();

  Future<void> unlink();
}
