import '../model/local_drafts.dart';
import 'draft_store.dart';

class SecureLocalDrafts implements LocalDrafts {
  SecureLocalDrafts({
    required this.scope,
    required this.serverAddress,
    required this.login,
  });

  /// Экземпляр сервера и владелец. Запоминается при создании, чтобы правка,
  /// сделанная перед самым выходом, не попала к другому владельцу.
  final String scope;
  final String serverAddress;
  final String login;

  @override
  Future<LocalDraft?> read(int uid, {required int accountId}) async {
    final text = await DraftStore.load(scope, login, uid, accountId: accountId);
    if (text == null) return null;
    return LocalDraft(
      text,
      revision: await DraftStore.revision(scope, login, uid),
    );
  }

  @override
  Future<void> write(int uid, LocalDraft draft, {required int accountId}) =>
      DraftStore.save(
        scope,
        login,
        uid,
        draft.text,
        accountId: accountId,
        revision: draft.revision,
      );

  @override
  Future<void> clear(int uid) => DraftStore.clear(scope, login, uid);

  @override
  Future<void> clearAccount(int accountId) =>
      DraftStore.clearAccount(scope, login, accountId);

  @override
  Future<String?> readLegacy(int uid, {required int accountId}) =>
      DraftStore.legacyDraft(serverAddress, login, uid, accountId);

  @override
  Future<void> adoptLegacy(int uid, String text, {required int accountId}) =>
      DraftStore.recoverLegacy(
        serverAddress,
        scope,
        login,
        uid,
        accountId,
        text,
      );
}
