import 'client_storage.dart';

import 'package:flutter/foundation.dart' show kIsWeb;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

/// Адрес шлюза. Меняется без правки кода: flutter run --dart-define=API_URL=https://192.168.0.10:8080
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

/// Клиент Go-шлюза AI Secretary (Core).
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

  void Function()? onUnauthorized;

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

  Future<dynamic> _send(
    String method,
    String path, {
    Object? body,
    Duration? timeout,
    bool notifyUnauthorized = true,
    CancelToken? cancelToken,
    Map<String, String>? extraHeaders,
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
    final headers = {..._headers, ...?extraHeaders};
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

  // --- Setup & Auth ---

  Future<SetupStatus> setupStatus() async => SetupStatus.fromJson(
    await _send('GET', '/api/setup/status', notifyUnauthorized: false)
        as Map<String, dynamic>,
  );

  Future<String> setupOwner(
    String login,
    String password,
    String setupCode,
  ) async {
    final data = await _send(
      'POST',
      '/api/setup/owner',
      body: {
        'login': login,
        'password': password,
        'setup_code': setupCode,
        'device_id': await ClientStorage.deviceId(),
      },
      notifyUnauthorized: false,
    );
    token = data[cookieMode ? 'session_context' : 'token'] as String;
    return data['login'] as String;
  }

  Future<String> login(String login, String password) async {
    final data = await _send(
      'POST',
      '/api/login',
      body: {
        'login': login,
        'password': password,
        'device_id': await ClientStorage.deviceId(),
      },
      notifyUnauthorized: false,
    );
    token = data[cookieMode ? 'session_context' : 'token'] as String;
    return data['login'] as String;
  }

  String? instanceScope;
  String get storageScope => instanceScope ?? baseUrl;
  Future<String> me({bool notifyUnauthorized = true}) async {
    final data = await _send(
      'GET',
      kIsWeb ? '/api/me?draft_key=1' : '/api/me',
      notifyUnauthorized: notifyUnauthorized,
    );
    final instance = data['instance_id'];
    final owner = data['owner_id'];
    if (instance is String && owner is int) {
      instanceScope = '$instance|$owner';
      if (cookieMode) token = data['session_context'] as String;
      if (kIsWeb) {
        ClientStorage.activateWebDrafts(
          instanceScope!,
          data['draft_key'] as String,
        );
        await ClientStorage.migrateDrafts(
          server: baseUrl,
          login: data['login'] as String,
        );
      }
    } else {
      throw ApiException(0, 'Server instance identity unavailable');
    }
    return data['login'] as String;
  }

  Future<void> logout() async {
    try {
      if (cookieMode && token == null) await me(notifyUnauthorized: false);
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

  Future<void> logoutAll() async {
    await _send('POST', '/api/logout-all', notifyUnauthorized: false);
    token = null;
  }

  Future<List<SessionInfo>> sessions() async {
    final data = await _send('GET', '/api/sessions') as Map<String, dynamic>;
    return ((data['sessions'] as List?) ?? const [])
        .map((e) => SessionInfo.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> revokeSession(int id) async {
    await _send('DELETE', '/api/sessions/$id');
  }

  Future<String> changePassword(
    String currentPassword,
    String newPassword,
  ) async {
    final data = await _send(
      'POST',
      '/api/security/change-password',
      body: {'current_password': currentPassword, 'new_password': newPassword},
      notifyUnauthorized: false,
    ) as Map<String, dynamic>;
    token = data[cookieMode ? 'session_context' : 'token'] as String;
    return token!;
  }

  // --- Settings ---

  Future<UserSettings> settings() async => UserSettings.fromJson(
    await _send('GET', '/api/settings') as Map<String, dynamic>,
  );

  Future<UserSettings> updateSettings(Map<String, dynamic> patch) async =>
      UserSettings.fromJson(
        await _send('PATCH', '/api/settings', body: patch)
            as Map<String, dynamic>,
      );

  // --- Mail Accounts ---

  Future<List<MailAccount>> accounts({bool includeArchived = false}) async {
    final data = await _send(
      'GET',
      includeArchived ? '/api/accounts?include_archived=1' : '/api/accounts',
    );
    final list = data is List
        ? data
        : (data is Map<String, dynamic> ? data['accounts'] as List? : null) ??
              const [];
    return list
        .map((e) => MailAccount.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<MailAccount> createAccount(Map<String, dynamic> payload) async =>
      MailAccount.fromJson(
        await _send('POST', '/api/accounts', body: payload)
            as Map<String, dynamic>,
      );

  Future<MailAccount> updateAccount(
    int id,
    Map<String, dynamic> payload,
  ) async => MailAccount.fromJson(
    await _send('PATCH', '/api/accounts/$id', body: payload)
        as Map<String, dynamic>,
  );

  Future<MailAccount> enableAccount(int id) async => MailAccount.fromJson(
    await _send('POST', '/api/accounts/$id/enable') as Map<String, dynamic>,
  );

  Future<MailAccount> disableAccount(int id) async => MailAccount.fromJson(
    await _send('POST', '/api/accounts/$id/disable') as Map<String, dynamic>,
  );

  Future<MailAccount> setDefaultAccount(int id) async => MailAccount.fromJson(
    await _send('POST', '/api/accounts/$id/default') as Map<String, dynamic>,
  );

  Future<MailAccount> archiveAccount(int id) async => MailAccount.fromJson(
    await _send('POST', '/api/accounts/$id/archive') as Map<String, dynamic>,
  );

  Future<void> purgeAccount(int id) async {
    await _send('POST', '/api/accounts/$id/purge', body: {'confirm': true});
  }

  Future<ConnectionTestResult> testAccount(int id) async =>
      ConnectionTestResult.fromJson(
        await _send(
          'POST',
          '/api/accounts/$id/test',
          timeout: const Duration(seconds: 25),
        ) as Map<String, dynamic>,
      );

  Future<dynamic> triggerAccountSync(int id) =>
      _send('POST', '/api/accounts/$id/sync');

  // --- Emails ---

  Future<List<Email>> emails({
    int limit = 100,
    String? status,
    String? query,
    int? accountId,
  }) async {
    final params = <String>['limit=$limit'];
    if (status != null && status.isNotEmpty) {
      params.add('status=${Uri.encodeQueryComponent(status)}');
    }
    if (query != null && query.isNotEmpty) {
      params.add('q=${Uri.encodeQueryComponent(query)}');
    }
    if (accountId != null && accountId > 0) {
      params.add('account_id=$accountId');
    }
    final data = await _send('GET', '/api/emails?${params.join('&')}') as List;
    return data.map((e) => Email.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<Email> email(int uid) async =>
      Email.fromJson(await _send('GET', '/api/emails/$uid'));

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

  Future<MailPreview> preview(int uid) async => MailPreview.fromJson(
    await _send('GET', '/api/emails/$uid/preview') as Map<String, dynamic>,
  );

  Future<Email> send(int uid, String previewToken) async => Email.fromJson(
    await _send(
      'POST',
      '/api/emails/$uid/send',
      body: {'preview_token': previewToken},
    ),
  );

  Future<Email> reconcileMessage(
    int uid,
    String resolution,
    int revision,
  ) async => Email.fromJson(
    await _send(
      'POST',
      '/api/emails/$uid/reconcile',
      body: {'resolution': resolution, 'expected_revision': revision},
    ) as Map<String, dynamic>,
  );

  Future<void> deleteEmail(int uid) async {
    await _send('DELETE', '/api/emails/$uid');
  }

  // --- Outbox Events ---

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

  Future<List<OutboxDelivery>> deliveries() async {
    final data =
        await _send('GET', '/api/events/deliveries') as Map<String, dynamic>;
    return ((data['deliveries'] as List?) ?? const [])
        .map((e) => OutboxDelivery.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // --- Calendar ---

  Future<List<CalendarEvent>> calendar({String? from, String? to}) async {
    final q = <String>[];
    if (from != null && from.isNotEmpty) q.add('from=$from');
    if (to != null && to.isNotEmpty) q.add('to=$to');
    final path = q.isEmpty ? '/api/calendar' : '/api/calendar?${q.join('&')}';
    final data = await _send('GET', path) as Map<String, dynamic>;
    return ((data['events'] as List?) ?? const [])
        .map((e) => CalendarEvent.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<CalendarEvent> createCalendarEvent({
    required String title,
    required String start,
    required String end,
    String description = '',
    bool allowConflicts = false,
    String? timezone,
  }) async {
    final data = await _send(
      'POST',
      '/api/calendar/events',
      timeout: const Duration(seconds: 25),
      body: {
        'title': title,
        'start': start,
        'end': end,
        if (description.isNotEmpty) 'description': description,
        if (allowConflicts) 'allow_conflicts': true,
        if (timezone != null && timezone.isNotEmpty) 'timezone': timezone,
      },
    ) as Map<String, dynamic>;
    return CalendarEvent.fromJson(
      (data['event'] as Map<String, dynamic>?) ?? data,
    );
  }

  Future<CalendarEvent> updateCalendarEvent(
    String id, {
    required String title,
    required String start,
    required String end,
    String description = '',
    int? expectedRevision,
    bool allowConflicts = false,
  }) async {
    final data = await _send(
      'PATCH',
      '/api/calendar/events/${Uri.encodeComponent(id)}',
      timeout: const Duration(seconds: 25),
      body: {
        'title': title,
        'start': start,
        'end': end,
        'description': description,
        'expected_revision': ?expectedRevision,
        if (allowConflicts) 'allow_conflicts': true,
      },
    ) as Map<String, dynamic>;
    return CalendarEvent.fromJson(
      (data['event'] as Map<String, dynamic>?) ?? data,
    );
  }

  Future<void> deleteCalendarEvent(String id) async {
    await _send(
      'DELETE',
      '/api/calendar/events/${Uri.encodeComponent(id)}',
      timeout: const Duration(seconds: 25),
    );
  }

  Future<CalendarConflictResult> checkCalendarConflicts({
    required String start,
    required String end,
    String? excludeEventId,
  }) async => CalendarConflictResult.fromJson(
    await _send(
      'POST',
      '/api/calendar/conflicts',
      body: {
        'start': start,
        'end': end,
        if (excludeEventId != null && excludeEventId.isNotEmpty)
          'exclude_event_id': excludeEventId,
      },
    ) as Map<String, dynamic>,
  );

  Future<List<FreeSlot>> findFreeSlots({
    required String date,
    int durationMinutes = 60,
  }) async {
    final data = await _send(
      'GET',
      '/api/calendar/free-slots?date=$date&duration_minutes=$durationMinutes',
    ) as Map<String, dynamic>;
    return ((data['slots'] as List?) ?? const [])
        .map((e) => FreeSlot.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // --- Durable Jobs ---

  Future<JobsSnapshot> jobs({String? status}) async {
    final path = status != null && status.isNotEmpty
        ? '/api/jobs?status=$status'
        : '/api/jobs';
    return JobsSnapshot.fromJson(
      await _send('GET', path) as Map<String, dynamic>,
    );
  }

  Future<(DurableJob, List<JobAttempt>)> jobDetail(int id) async {
    final data = await _send('GET', '/api/jobs/$id') as Map<String, dynamic>;
    final job = DurableJob.fromJson(data['job'] as Map<String, dynamic>);
    final attempts = ((data['attempts'] as List?) ?? const [])
        .map((e) => JobAttempt.fromJson(e as Map<String, dynamic>))
        .toList();
    return (job, attempts);
  }

  Future<List<WorkerInfo>> workers() async {
    final data =
        await _send('GET', '/api/jobs/workers') as Map<String, dynamic>;
    return ((data['workers'] as List?) ?? const [])
        .map((e) => WorkerInfo.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> cancelJob(int id) async {
    await _send('POST', '/api/jobs/$id/cancel');
  }

  // --- System & Backup ---

  Future<Map<String, String>> systemStatus() async {
    final data = await _send('GET', '/api/status') as Map<String, dynamic>;
    return {for (final e in data.entries) e.key: e.value.toString()};
  }

  Future<BackupStatus> backupStatus() async => BackupStatus.fromJson(
    await _send('GET', '/api/backup/status') as Map<String, dynamic>,
  );

  Future<Map<String, dynamic>> backupExport() async =>
      await _send('GET', '/api/backup/export') as Map<String, dynamic>;
}
