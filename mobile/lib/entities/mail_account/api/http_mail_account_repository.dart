import '../../../shared/api/api_client.dart';
import '../model/mail_account.dart';
import '../model/mail_account_draft.dart';
import '../model/mail_account_repository.dart';
import 'mail_account_draft_dto.dart';
import 'mail_account_dto.dart';

class HttpMailAccountRepository implements MailAccountRepository {
  HttpMailAccountRepository(this._api);

  final ApiClient _api;

  @override
  Future<List<MailAccount>> list({bool includeArchived = false}) async {
    final data = await _api.send(
      'GET',
      includeArchived ? '/api/accounts?include_archived=1' : '/api/accounts',
    );
    final list = data is List
        ? data
        : (data is Map<String, dynamic> ? data['accounts'] as List? : null) ??
              const [];
    return list
        .map((e) => mailAccountFromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<MailAccount> create(MailAccountDraft draft) async =>
      mailAccountFromJson(
        await _api.sendForMap(
          'POST',
          '/api/accounts',
          body: mailAccountDraftToJson(draft, isNew: true),
        ),
      );

  @override
  Future<MailAccount> update(int id, MailAccountDraft draft) async =>
      mailAccountFromJson(
        await _api.sendForMap(
          'PATCH',
          '/api/accounts/$id',
          body: mailAccountDraftToJson(draft, isNew: false),
        ),
      );

  @override
  Future<void> setEnabled(int id, {required bool enabled}) =>
      _command(id, enabled ? 'enable' : 'disable');

  @override
  Future<void> makeDefault(int id) => _command(id, 'default');

  @override
  Future<void> archive(int id) => _command(id, 'archive');

  @override
  Future<void> purge(int id) => _command(id, 'purge', {'confirm': true});

  @override
  Future<void> requestSync(int id) => _command(id, 'sync');

  Future<void> _command(int id, String name, [Object? body]) async {
    await _api.send('POST', '/api/accounts/$id/$name', body: body);
  }

  @override
  Future<ConnectionTestResult> testConnection(int id) async =>
      connectionTestResultFromJson(
        await _api.sendForMap(
          'POST',
          '/api/accounts/$id/test',
          // Сервер сам ждёт ответа почтовой службы.
          timeout: const Duration(seconds: 25),
        ),
      );
}
