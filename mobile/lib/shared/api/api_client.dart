import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import '../core/cancel_token.dart';
import 'api_exception.dart';

/// Адрес шлюза. Меняется без правки кода: flutter run --dart-define=API_URL=https://192.168.0.10:8080
const apiUrl = String.fromEnvironment(
  'API_URL',
  defaultValue: 'http://127.0.0.1:8080',
);

/// Транспорт к Go-шлюзу AI Secretary: адрес, токен, таймауты и ошибки.
/// Сами запросы описаны в `entities/*/api`.
class ApiClient {
  ApiClient({
    http.Client? httpClient,
    this.baseUrl = apiUrl,
    this.requestTimeout = const Duration(seconds: 15),
    this.longPollTimeout = const Duration(seconds: 35),
  }) : _http = httpClient ?? http.Client();

  final http.Client _http;
  final Duration requestTimeout;
  final Duration longPollTimeout;

  String baseUrl;
  String? token;
  bool get cookieMode =>
      kIsWeb &&
      Uri.base.scheme == 'https' &&
      (baseUrl.isEmpty || Uri.tryParse(baseUrl)?.origin == Uri.base.origin);

  static String normalizeUrl(String s) {
    var u = s.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (u.isNotEmpty && !u.contains('://')) u = 'http://$u';
    return u;
  }

  /// Вызывается, когда сервер ответил 401 на запрос с живым токеном.
  void Function()? onUnauthorized;

  /// Идентичность экземпляра и владельца: по ней разделены локальные данные.
  String? instanceScope;
  String get storageScope => instanceScope ?? baseUrl;

  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (cookieMode) 'X-Secretary-Web': '1',
    if (cookieMode && token != null) 'X-Session-Context': token!,
    if (!cookieMode && token != null) 'Authorization': 'Bearer $token',
  };

  Future<http.Response> _awaitWithTimeout(
    Future<http.Response> request,
    Duration timeout,
    CancelToken? cancelToken,
  ) {
    final completer = Completer<http.Response>();
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.completeError(TimeoutException('request timeout', timeout));
      }
    });
    cancelToken?.addListener(() {
      timer.cancel();
      if (!completer.isCompleted) {
        completer.completeError(
          ApiException(
            0,
            'Запрос отменён',
            kind: ApiErrorKind.network,
            code: 'cancelled',
          ),
        );
      }
    });
    request.then(
      (resp) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete(resp);
      },
      onError: (Object err, StackTrace st) {
        timer.cancel();
        if (!completer.isCompleted) completer.completeError(err, st);
      },
    );
    return completer.future;
  }

  /// Ответ как есть: для вложений и заголовков постраничной выдачи.
  Future<http.Response> sendRaw(
    String method,
    String path, {
    Object? body,
    Duration? timeout,
    CancelToken? cancelToken,
  }) async {
    final originalToken = token;
    final server = baseUrl;
    final endpoint = Uri.tryParse(server.isEmpty ? Uri.base.origin : server);
    if (endpoint == null ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        (endpoint.path.isNotEmpty && endpoint.path != '/') ||
        !(endpoint.scheme == 'https' ||
            (endpoint.scheme == 'http' &&
                const {
                  'localhost',
                  '127.0.0.1',
                  '::1',
                }.contains(endpoint.host)))) {
      throw ApiException(
        0,
        'Для удалённого сервера требуется HTTPS без логина и пароля',
      );
    }
    final uri = Uri.parse('$baseUrl$path');
    final effectiveTimeout = timeout ?? requestTimeout;
    final headers = _headers;
    final http.Response resp;
    try {
      final encoded = body == null ? null : jsonEncode(body);
      final future = switch (method) {
        'GET' => _http.get(uri, headers: headers),
        'PUT' => _http.put(uri, headers: headers, body: encoded),
        'PATCH' => _http.patch(uri, headers: headers, body: encoded),
        'DELETE' => _http.delete(uri, headers: headers, body: encoded),
        _ => _http.post(uri, headers: headers, body: encoded),
      };
      resp = await _awaitWithTimeout(future, effectiveTimeout, cancelToken);
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw ApiException(
        0,
        'Превышено время ожидания ответа сервера ($baseUrl)',
        kind: ApiErrorKind.timeout,
        code: 'timeout',
      );
    } catch (_) {
      throw ApiException(
        0,
        'Сервер временно недоступен ($baseUrl)',
        kind: ApiErrorKind.network,
        code: 'network_error',
      );
    }

    if (originalToken != token || server != baseUrl) {
      throw ApiException(0, 'Сессия изменилась', code: 'session_changed');
    }
    return resp;
  }

  /// Запрос с разбором JSON. Ошибки сервера превращаются в [ApiException].
  Future<dynamic> send(
    String method,
    String path, {
    Object? body,
    Duration? timeout,
    bool notifyUnauthorized = true,
    CancelToken? cancelToken,
  }) async {
    final resp = await sendRaw(
      method,
      path,
      body: body,
      timeout: timeout,
      cancelToken: cancelToken,
    );
    return decode(resp, notifyUnauthorized: notifyUnauthorized);
  }

  dynamic decode(http.Response resp, {bool notifyUnauthorized = true}) {
    final text = utf8.decode(resp.bodyBytes);
    dynamic data;
    if (text.isNotEmpty) {
      try {
        data = jsonDecode(text);
      } catch (_) {
        if (resp.statusCode < 400) {
          throw ApiException(
            resp.statusCode,
            'Некорректный ответ сервера',
            kind: ApiErrorKind.invalidResponse,
            code: 'invalid_response',
          );
        }
      }
    }

    if (resp.statusCode >= 400) {
      final message = data is Map && data['error'] is String
          ? data['error'] as String
          : 'Ошибка ${resp.statusCode}';
      final code = data is Map && data['code'] is String
          ? data['code'] as String
          : '';
      if (resp.statusCode == 401) {
        if (notifyUnauthorized && token != null) {
          token = null;
          onUnauthorized?.call();
        }
        throw ApiException(
          401,
          message,
          kind: ApiErrorKind.unauthorized,
          code: code,
        );
      }
      final kind = resp.statusCode >= 500
          ? ApiErrorKind.server
          : ApiErrorKind.client;
      throw ApiException(resp.statusCode, message, kind: kind, code: code);
    }
    return data;
  }

  /// То же, что [send], когда сервер обязан вернуть объект.
  Future<Map<String, dynamic>> sendForMap(
    String method,
    String path, {
    Object? body,
    Duration? timeout,
    bool notifyUnauthorized = true,
    CancelToken? cancelToken,
  }) async => await send(
    method,
    path,
    body: body,
    timeout: timeout,
    notifyUnauthorized: notifyUnauthorized,
    cancelToken: cancelToken,
  ) as Map<String, dynamic>;
}
