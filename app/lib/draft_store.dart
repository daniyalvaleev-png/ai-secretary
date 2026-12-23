import 'dart:convert';

import 'client_storage.dart';

/// Persists unsaved local draft edits per (server, owner, email uid) so navigating
/// away preserves edits. New records carry the account for scoped local purge.
class DraftStore {
  static Future<void>? _pending;

  static Future<void> _serialize(Future<void> Function() action) {
    final before = _pending;
    final next = before == null ? action() : before.then((_) => action());
    final settled = next.then<void>((_) {}, onError: (Object _) {});
    _pending = settled;
    settled.then((_) {
      if (identical(_pending, settled)) _pending = null;
    });
    return next;
  }

  static String _key(String baseUrl, String login, int uid) =>
      'local_draft|$baseUrl|$login|$uid';

  static Future<String?> load(
    String baseUrl,
    String login,
    int uid, {
    int? accountId,
  }) async {
    if (login.isEmpty) return null;
    if (_pending != null) await _pending;
    final vault = ClientStorage.drafts;
    final raw = await vault.read(key: _key(baseUrl, login, uid));
    final record = raw == null ? null : jsonDecode(raw);
    if (record is String) return record; // v0.5.0 before review
    if (record is! List ||
        record.length < 2 ||
        (accountId != null && record.first != accountId.toString())) {
      return null;
    }
    return record[1] as String;
  }

  static Future<int?> revision(String scope, String login, int uid) async {
    final raw = await ClientStorage.drafts.read(key: _key(scope, login, uid));
    if (raw == null) return null;
    final value = jsonDecode(raw);
    return value is List && value.length == 3 ? value[2] as int? : null;
  }

  static Future<String?> legacyDraft(
    String url,
    String login,
    int uid,
    int accountId,
  ) async {
    final raw = await ClientStorage.drafts.read(
      key: 'legacy|${_key(url, login, uid)}',
    );
    if (raw == null) return null;
    final record = jsonDecode(raw);
    if (record is String) return record;
    if (record is List &&
        record.length == 2 &&
        record.first == accountId.toString()) {
      return record[1] as String;
    }
    return null;
  }

  static Future<void> recoverLegacy(
    String url,
    String scope,
    String login,
    int uid,
    int accountId,
    String text,
  ) async {
    await save(scope, login, uid, text, accountId: accountId);
    await ClientStorage.drafts.delete(key: 'legacy|${_key(url, login, uid)}');
  }

  static Future<void> save(
    String baseUrl,
    String login,
    int uid,
    String text, {
    required int accountId,
    int? revision,
  }) async {
    if (login.isEmpty) return;
    final vault = ClientStorage.drafts;
    await _serialize(
      () => vault.write(
        key: _key(baseUrl, login, uid),
        value: jsonEncode([accountId.toString(), text, revision]),
      ),
    );
  }

  static Future<void> clearAccount(
    String baseUrl,
    String login,
    int accountId,
  ) async {
    if (login.isEmpty || accountId <= 0) return;
    final vault = ClientStorage.drafts;
    final prefix = 'local_draft|$baseUrl|$login|';
    if (_pending != null) await _pending;
    final all = await vault.readAll();
    for (final key
        in all.keys.where((key) => key.startsWith(prefix)).toList()) {
      final record = jsonDecode(all[key]!);
      if (record is List &&
          record.length >= 2 &&
          record.first == accountId.toString()) {
        await vault.delete(key: key);
      }
    }
  }

  static Future<void> clear(String baseUrl, String login, int uid) async {
    if (login.isEmpty) return;
    final vault = ClientStorage.drafts;
    await _serialize(() => vault.delete(key: _key(baseUrl, login, uid)));
  }

  static Future<void> clearForUser(String baseUrl, String login) async {
    if (login.isEmpty) return;
    final vault = ClientStorage.drafts;
    final prefix = 'local_draft|$baseUrl|$login|';
    if (_pending != null) await _pending;
    final all = await vault.readAll();
    for (final k in all.keys.where((k) => k.startsWith(prefix)).toList()) {
      await vault.delete(key: k);
    }
  }
}
