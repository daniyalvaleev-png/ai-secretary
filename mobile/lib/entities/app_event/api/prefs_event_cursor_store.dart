import 'package:shared_preferences/shared_preferences.dart';

import '../model/event_feed.dart';

class PrefsEventCursorStore implements EventCursorStore {
  PrefsEventCursorStore({required this.scope, required this.login});

  /// Экземпляр сервера и владелец.
  final String scope;
  final String login;

  String get _cursorKey => 'events_cursor|$scope|$login';
  String get _ackKey => 'events_ack_pending|$scope|$login';

  @override
  Future<int?> readCursor() async =>
      (await SharedPreferences.getInstance()).getInt(_cursorKey);

  @override
  Future<int?> readPendingAck() async =>
      (await SharedPreferences.getInstance()).getInt(_ackKey);

  @override
  Future<void> saveCursor(int lastId) async {
    await (await SharedPreferences.getInstance()).setInt(_cursorKey, lastId);
  }

  @override
  Future<void> savePendingAck(int? lastId) async {
    final prefs = await SharedPreferences.getInstance();
    if (lastId == null) {
      await prefs.remove(_ackKey);
    } else {
      await prefs.setInt(_ackKey, lastId);
    }
  }
}
