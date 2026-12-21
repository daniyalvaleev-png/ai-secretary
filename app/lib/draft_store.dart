import 'package:shared_preferences/shared_preferences.dart';

/// Persists unsaved local draft edits per (server, owner, email uid) so navigating
/// away or reloading never loses user edits. Cleared upon save/send/redraft or logout.
class DraftStore {
  static String _key(String baseUrl, String login, int uid) =>
      'local_draft|$baseUrl|$login|$uid';

  static Future<String?> load(String baseUrl, String login, int uid) async {
    if (login.isEmpty) return null;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_key(baseUrl, login, uid));
  }

  static Future<void> save(
    String baseUrl,
    String login,
    int uid,
    String text,
  ) async {
    if (login.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key(baseUrl, login, uid), text);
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
