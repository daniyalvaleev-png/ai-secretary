import '../../../shared/api/api_client.dart';
import '../../../shared/api/api_exception.dart';
import '../model/telegram.dart';
import '../model/telegram_repository.dart';
import 'telegram_dto.dart';

class HttpTelegramRepository implements TelegramRepository {
  HttpTelegramRepository(this._api);

  final ApiClient _api;

  @override
  Future<TelegramStatus?> status() async {
    try {
      final data = await _api.send('GET', '/api/telegram/status');
      return data is Map<String, dynamic> ? telegramStatusFromJson(data) : null;
    } on ApiException catch (e) {
      if (e.isNotFound) return null;
      rethrow;
    }
  }

  @override
  Future<TelegramLinkToken> createLink() async => telegramLinkTokenFromJson(
    await _api.sendForMap('POST', '/api/telegram/link-token'),
  );

  @override
  Future<void> unlink() async {
    await _api.send('POST', '/api/telegram/unlink');
  }
}
