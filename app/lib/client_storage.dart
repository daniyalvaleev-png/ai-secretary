import 'dart:math';

import 'package:cryptography/cryptography.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dart:convert';

class ClientStorage {
  static const vault = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );
  static ProtectedDraftStorage? _webDrafts;
  static ProtectedDraftStorage get drafts => kIsWeb
      ? (_webDrafts ?? (throw StateError('Draft key unavailable')))
      : ProtectedDraftStorage.native();
  static void activateWebDrafts(String scope, String encodedKey) {
    final key = base64Decode(encodedKey);
    if (key.length != 32) throw StateError('Invalid draft key');
    _webDrafts = ProtectedDraftStorage.web(scope, SecretKey(key));
  }

  static void lockWebDrafts() {
    _webDrafts = null;
  }

  static String? _webDevice;
  static Future<String> deviceId() async {
    final random = Random.secure();
    String generate() => List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final id = _webDevice ?? prefs.getString('device_id') ?? generate();
      await prefs.setString('device_id', id);
      return _webDevice = id;
    }
    final existing = await vault.read(key: 'device_id');
    if (existing != null) return existing;
    final id = generate();
    await vault.write(key: 'device_id', value: id);
    return id;
  }

  static const sessionKey = 'session_token';
  static Future<String?> readSession({String? server}) async {
    final prefs = await SharedPreferences.getInstance();
    if (kIsWeb) {
      await prefs.remove(sessionKey);
      return null;
    }
    final existing = await vault.read(key: sessionKey);
    final legacy = prefs.getString(sessionKey);
    final savedServer = await vault.read(key: 'session_server');
    if (existing != null &&
        savedServer != null &&
        server != null &&
        savedServer != server) {
      throw StateError('Session server mismatch');
    }
    if (existing == null && legacy != null) {
      if (server != null) {
        await vault.write(key: 'session_server', value: server);
      }
      await vault.write(key: sessionKey, value: legacy);
    }
    await prefs.remove(sessionKey);
    return existing ?? legacy;
  }

  static Future<void> writeSession(String? value, {String? server}) async {
    if (!kIsWeb) {
      if (value == null) {
        await vault.delete(key: sessionKey);
        await vault.delete(key: "session_server");
      } else {
        if (server != null) {
          await vault.write(key: 'session_server', value: server);
        }
        await vault.write(key: sessionKey, value: value);
      }
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(sessionKey);
  }

  // Historical drafts are quarantined because their instance identity is unknown.
  static Future<void> migrateDrafts({String? server, String? login}) async {
    if (kIsWeb && (server == null || login == null || _webDrafts == null)) {
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    for (final key
        in prefs
            .getKeys()
            .where((key) => key.startsWith('local_draft|'))
            .toList()) {
      final value = prefs.get(key);
      if (value == null) continue;
      if (kIsWeb && !key.startsWith('local_draft|$server|$login|')) continue;
      await drafts.write(key: 'legacy|$key', value: jsonEncode(value));
      await prefs.remove(key);
    }
  }
}

/// Native platform vault, or AES-GCM with a per-owner key obtained only after
/// authenticated Core access. Web stores ciphertext and a random nonce only.
class ProtectedDraftStorage {
  ProtectedDraftStorage.native() : _scope = null, _secret = null;
  ProtectedDraftStorage.web(this._scope, this._secret);
  final String? _scope;
  final SecretKey? _secret;
  final _cipher = AesGcm.with256bits();
  String _name(String key) => 'protected_draft|$_scope|$key';

  Future<String?> read({required String key}) async {
    if (_secret == null) return ClientStorage.vault.read(key: key);
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_name(key));
    if (raw == null) return null;
    final box = SecretBox.fromConcatenation(
      base64Decode(raw),
      nonceLength: 12,
      macLength: 16,
    );
    final plaintext = await _cipher.decrypt(
      box,
      secretKey: _secret,
      aad: utf8.encode(_name(key)),
    );
    return utf8.decode(plaintext);
  }

  Future<void> write({required String key, required String value}) async {
    if (_secret == null) {
      await ClientStorage.vault.write(key: key, value: value);
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final box = await _cipher.encrypt(
      utf8.encode(value),
      secretKey: _secret,
      aad: utf8.encode(_name(key)),
    );
    if (!await prefs.setString(_name(key), base64Encode(box.concatenation()))) {
      throw StateError('Could not save protected draft');
    }
  }

  Future<void> delete({required String key}) async {
    if (_secret == null) {
      await ClientStorage.vault.delete(key: key);
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_name(key));
  }

  Future<Map<String, String>> readAll() async {
    if (_secret == null) return ClientStorage.vault.readAll();
    final prefs = await SharedPreferences.getInstance();
    final prefix = _name('');
    final result = <String, String>{};
    for (final stored
        in prefs.getKeys().where((key) => key.startsWith(prefix)).toList()) {
      final key = stored.substring(prefix.length);
      final value = await read(key: key);
      if (value != null) result[key] = value;
    }
    return result;
  }
}
