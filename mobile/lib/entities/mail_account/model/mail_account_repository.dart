import 'mail_account.dart';
import 'mail_account_draft.dart';

abstract interface class MailAccountRepository {
  Future<List<MailAccount>> list({bool includeArchived = false});

  Future<MailAccount> create(MailAccountDraft draft);

  Future<MailAccount> update(int id, MailAccountDraft draft);

  Future<void> setEnabled(int id, {required bool enabled});

  Future<void> makeDefault(int id);

  /// Стирает пароли и останавливает синхронизацию, письма остаются.
  Future<void> archive(int id);

  /// Удаляет архивный ящик вместе с письмами. Необратимо.
  Future<void> purge(int id);

  Future<ConnectionTestResult> testConnection(int id);

  /// Ставит синхронизацию в очередь, не дожидаясь её окончания.
  Future<void> requestSync(int id);
}
