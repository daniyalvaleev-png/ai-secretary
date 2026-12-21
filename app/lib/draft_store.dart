import 'package:shared_preferences/shared_preferences.dart';

/// Persists unsaved local draft edits per (server, owner, email uid) so navigating
/// away preserves edits. New records carry the account for scoped local purge.
class DraftStore {
  static String _key(String baseUrl, String login, int uid) =>
      'local_draft|$baseUrl|$login|$uid';

  static Future<String?> load(
    String baseUrl,
    String login,
    int uid, {
    int? accountId,
  }) async {
    if (login.isEmpty) return null;
    final prefs = await SharedPreferences.getInstance();
    final record = prefs.get(_key(baseUrl, login, uid));
    if (record is String) return record; // v0.5.0 before review
    if (record is! List ||
        record.length != 2 ||
        (accountId != null && record.first != accountId.toString())) {
      return null;
    }
    return record.last as String;
  }

  static Future<void> save(
    String baseUrl,
    String login,
    int uid,
    String text, {
    required int accountId,
  }) async {
    if (login.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setStringList(_key(baseUrl, login, uid), [
      accountId.toString(),
      text,
    ])) {
      throw StateError('Draft persistence failed');
    }
  }

  static Future<void> clearAccount(
    String baseUrl,
    String login,
    int accountId,
  ) async {
    if (login.isEmpty || accountId <= 0) return;
    final prefs = await SharedPreferences.getInstance();
    final prefix = 'local_draft|$baseUrl|$login|';
    for (final key in prefs.getKeys().where((key) => key.startsWith(prefix))) {
      final record = prefs.get(key);
      if (record is List &&
          record.length == 2 &&
          record.first == accountId.toString()) {
        await prefs.remove(key);
      }
    }
  }

  static Future<void> clear(String baseUrl, String login, int uid) async {
    if (login.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key(baseUrl, login, uid));
  }

  static Future<void> clearForUser(String baseUrl, String login) async {
    if (login.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final prefix = 'local_draft|$baseUrl|$login|';
    for (final k in prefs.getKeys().where((k) => k.startsWith(prefix))) {
      await prefs.remove(k);
    }
  }
}
