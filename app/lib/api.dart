import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

/// Адрес шлюза. Меняется без правки кода: flutter run --dart-define=API_URL=http://192.168.0.10:8080
const apiUrl = String.fromEnvironment(
  'API_URL',
  defaultValue: 'http://127.0.0.1:8080',
);

/// Классификация ошибок клиента, чтобы отличать отзыв сессии (401) от временного сетевого сбоя.
enum ApiErrorKind {
  unauthorized,
  network,
  timeout,
  server,
  client,
  invalidResponse,
}

/// Ошибка API с текстом от сервера и структурированным типом.
class ApiException implements Exception {
  ApiException(
    this.statusCode,
    this.message, {
    this.kind = ApiErrorKind.client,
    this.code = '',
  });

  final int statusCode;
  final String message;
  final ApiErrorKind kind;
  final String code;

  bool get isUnauthorized =>
      kind == ApiErrorKind.unauthorized || statusCode == 401;

  bool get isTransientNetwork =>
      kind == ApiErrorKind.network || kind == ApiErrorKind.timeout;

  bool get isServerError => kind == ApiErrorKind.server || statusCode >= 500;

  @override
  String toString() => message;
}

/// Токен отмены для длительных запросов (например, long polling), чтобы таймеры
/// ожидания немедленно освобождались при выходе или закрытии экрана.
class CancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List<void Function()>.of(_listeners)) {
      listener();
    }
    _listeners.clear();
  }
}

/// Клиент нашего Go-шлюза. Токен сессии приклеивается к каждому запросу.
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

  /// Адрес шлюза; можно поменять на экране входа (например, на адрес компа в Wi-Fi)
  String baseUrl;
  String? token;

  /// «192.168.0.10:8080/» → «http://192.168.0.10:8080»
  static String normalizeUrl(String s) {
    var u = s.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (u.isNotEmpty && !u.contains('://')) u = 'http://$u';
    return u;
  }

  /// Вызывается, когда сервер ответил 401: сессия протухла или её закрыли — надо на экран входа
  void Function()? onUnauthorized;

  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (token != null) 'Authorization': 'Bearer $token',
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

  Future<dynamic> _send(
    String method,
    String path, {
    Object? body,
    Duration? timeout,
    bool notifyUnauthorized = true,
    CancelToken? cancelToken,
  }) async {
    final uri = Uri.parse('$baseUrl$path');
    final effectiveTimeout = timeout ?? requestTimeout;
    final http.Response resp;
    try {
      final encoded = body == null ? null : jsonEncode(body);
      final future = switch (method) {
        'GET' => _http.get(uri, headers: _headers),
        'PUT' => _http.put(uri, headers: _headers, body: encoded),
        'PATCH' => _http.patch(uri, headers: _headers, body: encoded),
        'DELETE' => _http.delete(uri, headers: _headers, body: encoded),
        _ => _http.post(uri, headers: _headers, body: encoded),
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

    // Явно UTF-8, иначе кириллица превращается в кракозябры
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

  // --- Вход ---

  /// Возвращает логин; токен запоминается в клиенте
  Future<String> login(String login, String password) async {
    final data = await _send(
      'POST',
      '/api/login',
      body: {'login': login, 'password': password},
      notifyUnauthorized: false,
    );
    token = data['token'] as String;
    return data['login'] as String;
  }

  Future<String> me({bool notifyUnauthorized = true}) async =>
      (await _send(
            'GET',
            '/api/me',
            notifyUnauthorized: notifyUnauthorized,
          ))['login']
          as String;

  /// Отзывает сессию на сервере. Локальный токен очищается ТОЛЬКО если сервер
  /// подтвердил отзыв (204/200) или сообщил 401 (сессия уже недействительна).
  /// При сетевой ошибке, таймауте или 5xx исключение пробрасывается, а токен сохраняется.
  Future<void> logout() async {
    try {
      await _send('POST', '/api/logout', notifyUnauthorized: false);
      token = null;
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        token = null;
        return;
      }
      rethrow;
    }
  }

  // --- Письма ---

  Future<List<Email>> emails({int limit = 100}) async {
    final data = await _send('GET', '/api/emails?limit=$limit') as List;
    return data.map((e) => Email.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<Email> email(int uid) async =>
      Email.fromJson(await _send('GET', '/api/emails/$uid'));

  /// Действие над письмом: confirm, reject, redraft, send, skip, calendar
  Future<Email> action(int uid, String action) async {
    final data = await _send('POST', '/api/emails/$uid/$action');
    if (data is Map<String, dynamic> &&
        data['message'] is Map<String, dynamic>) {
      return Email.fromJson(data['message'] as Map<String, dynamic>);
    }
    return Email.fromJson(data as Map<String, dynamic>);
  }

  Future<Email> editDraft(
    int uid,
    String draft, {
    int? expectedRevision,
  }) async => Email.fromJson(
    await _send(
      'POST',
      '/api/emails/$uid/draft',
      body: {'draft': draft, 'expected_revision': ?expectedRevision},
    ),
  );

  /// Получить подписанный сервером предпросмотр отправки с preview_token
  Future<MailPreview> preview(int uid) async => MailPreview.fromJson(
    await _send('GET', '/api/emails/$uid/preview') as Map<String, dynamic>,
  );

  /// Отправить ответ, подтвердив конкретный preview_token от сервера
  Future<Email> send(int uid, String previewToken) async => Email.fromJson(
    await _send(
      'POST',
      '/api/emails/$uid/send',
      body: {'preview_token': previewToken},
    ),
  );

  // --- Лента событий ---

  /// События после [after]. Если новых нет, сервер держит запрос до 25 секунд (long polling).
  /// Без [after] — сразу отвечает номером последнего события: с него и начинаем слушать.
  bool eventsDurable = false;

  Future<void> ackEvents(int after) async {
    await _send('POST', '/api/events/ack', body: {'after': after});
  }

  Future<(List<AppEvent>, int, bool)> events({
    int? after,
    CancelToken? cancelToken,
  }) async {
    final data = await _send(
      'GET',
      after == null ? '/api/events' : '/api/events?after=$after',
      timeout: after == null ? requestTimeout : longPollTimeout,
      cancelToken: cancelToken,
    );
    eventsDurable = data['durable'] == true;
    final events = (data['events'] as List)
        .map((e) => AppEvent.fromJson(e as Map<String, dynamic>))
        .toList();
    final resync = data['resync_required'] as bool? ?? false;
    return (events, (data['last_id'] as num).toInt(), resync);
  }

  // --- Календарь ---

  Future<List<CalendarEvent>> calendar() async {
    final data = await _send('GET', '/api/calendar');
    return (data['events'] as List)
        .map((e) => CalendarEvent.fromJson(e as Map<String, dynamic>))
        .toList();
  }
}
