import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../shared/api/api_client.dart';
import '../../../shared/api/api_exception.dart';
import '../../../shared/storage/client_storage.dart';
import '../model/auth_repository.dart';
import '../model/session.dart';
import 'session_dto.dart';

class HttpAuthRepository implements AuthRepository {
  HttpAuthRepository(this._api);

  static const _serverKey = 'server_url';

  final ApiClient _api;

  @override
  String get serverAddress => _api.baseUrl;

  @override
  void useServer(String address) {
    final server = ApiClient.normalizeUrl(address);
    if (server.isNotEmpty) _api.baseUrl = server;
  }

  @override
  bool get sessionBelongsToServer => _api.cookieMode;

  @override
  set onSessionLost(void Function()? handler) => _api.onUnauthorized = handler;

  @override
  Future<SetupStatus> setupStatus() async => setupStatusFromJson(
    await _api.sendForMap(
      'GET',
      '/api/setup/status',
      notifyUnauthorized: false,
    ),
  );

  @override
  Future<String> signIn({required String login, required String password}) =>
      _open('/api/login', {'login': login, 'password': password});

  @override
  Future<String> createOwner({
    required String login,
    required String password,
    required String setupCode,
  }) => _open('/api/setup/owner', {
    'login': login,
    'password': password,
    'setup_code': setupCode,
  });

  Future<String> _open(String path, Map<String, dynamic> credentials) async {
    final data = await _api.sendForMap(
      'POST',
      path,
      body: {...credentials, 'device_id': await ClientStorage.deviceId()},
      notifyUnauthorized: false,
    );
    _takeToken(data);
    return data['login'] as String;
  }

  void _takeToken(Map<String, dynamic> data) => _api.token =
      data[_api.cookieMode ? 'session_context' : 'token'] as String;

  @override
  Future<void> remember() async {
    final token = _api.token;
    if (token == null) return;
    final prefs = await SharedPreferences.getInstance();
    await ClientStorage.writeSession(null);
    await prefs.setString(_serverKey, _api.baseUrl);
    await ClientStorage.writeSession(token, server: _api.baseUrl);
  }

  @override
  Future<String> identify() => _me();

  Future<String> _me({bool notifyUnauthorized = true}) async {
    final data = await _api.sendForMap(
      'GET',
      kIsWeb ? '/api/me?draft_key=1' : '/api/me',
      notifyUnauthorized: notifyUnauthorized,
    );
    final login = data['login'] as String;
    final instance = data['instance_id'];
    final owner = data['owner_id'];
    if (instance is! String || owner is! int) {
      throw ApiException(0, 'Server instance identity unavailable');
    }
    final scope = '$instance|$owner';
    _api.instanceScope = scope;
    if (_api.cookieMode) _api.token = data['session_context'] as String;
    if (kIsWeb) {
      ClientStorage.activateWebDrafts(scope, data['draft_key'] as String);
      await ClientStorage.migrateDrafts(server: _api.baseUrl, login: login);
    }
    return login;
  }

  @override
  Future<String?> restore() async {
    final prefs = await SharedPreferences.getInstance();
    final server = prefs.getString(_serverKey) ?? '';
    if (server.isNotEmpty && !(kIsWeb && Uri.base.scheme == 'https')) {
      _api.baseUrl = server;
    }
    final String? stored;
    try {
      stored = await ClientStorage.readSession(server: _api.baseUrl);
      await ClientStorage.migrateDrafts();
    } catch (_) {
      throw const SessionStorageFailure();
    }
    final saved = kIsWeb ? _api.token : stored;
    if (saved == null && !_api.cookieMode) return null;
    _api.token = saved;
    try {
      return await _me(notifyUnauthorized: false);
    } on ApiException catch (e) {
      if (!e.isUnauthorized) rethrow;
      await ClientStorage.writeSession(null);
      _api.token = null;
      return null;
    }
  }

  @override
  Future<void> signOut() async {
    try {
      if (_api.cookieMode && _api.token == null) {
        await _me(notifyUnauthorized: false);
      }
      await _api.send('POST', '/api/logout', notifyUnauthorized: false);
    } on ApiException catch (e) {
      // Сервер уже не знает эту сессию — значит, выход состоялся.
      if (!e.isUnauthorized) rethrow;
    }
    _api.token = null;
  }

  @override
  Future<void> signOutEverywhere() async {
    await _api.send('POST', '/api/logout-all', notifyUnauthorized: false);
    _api.token = null;
  }

  @override
  Future<void> forget() async {
    _api.token = null;
    _api.instanceScope = null;
    ClientStorage.lockWebDrafts();
    try {
      await ClientStorage.writeSession(null);
    } catch (_) {
      throw const SessionStorageFailure();
    }
  }

  @override
  Future<List<SessionInfo>> sessions() async {
    final data = await _api.sendForMap('GET', '/api/sessions');
    return ((data['sessions'] as List?) ?? const [])
        .map((e) => sessionInfoFromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<void> revokeSession(int id) async {
    await _api.send('DELETE', '/api/sessions/$id');
  }

  @override
  Future<void> changePassword({
    required String current,
    required String next,
  }) async {
    _takeToken(
      await _api.sendForMap(
        'POST',
        '/api/security/change-password',
        body: {'current_password': current, 'new_password': next},
        notifyUnauthorized: false,
      ),
    );
    await ClientStorage.writeSession(_api.token, server: _api.baseUrl);
  }
}
