import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secretary_app/app/app.dart';
import 'package:secretary_app/entities/email/api/draft_store.dart';
import 'package:secretary_app/entities/session/api/http_auth_repository.dart';
import 'package:secretary_app/shared/api/api_client.dart';
import 'package:secretary_app/shared/api/api_exception.dart';
import 'package:secretary_app/shared/storage/client_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stateful mock Core server covering all v0.5.0 endpoints for end-to-end UX widget tests.
class FullV050Gateway {
  FullV050Gateway({this.initialized = true});

  bool initialized;
  int settingsVersion = 2;
  Map<String, dynamic> settings = <String, dynamic>{
    'version': 2,
    'profile': <String, dynamic>{'display_name': 'Alice'},
    'appearance': <String, dynamic>{'theme_mode': 'system'},
    'onboarding_completed': true,
    'language': 'ru',
    'timezone': 'Europe/Moscow',
    'sync': <String, dynamic>{'default_interval_seconds': 120},
    'notifications': <String, dynamic>{
      'enabled': true,
      'urgent_only': false,
      'quiet_hours_enabled': false,
      'quiet_hours_start': '22:00',
      'quiet_hours_end': '08:00',
    },
    'ai': <String, dynamic>{
      'auto_analyze': true,
      'reply_tone': 'neutral',
      'signature': '',
    },
    'automation': <String, dynamic>{
      'auto_sync_enabled': true,
      'extract_meetings': true,
      'require_send_confirmation': true,
    },
    'channels': <String, dynamic>{
      'web': <String, dynamic>{'enabled': true},
      'android': <String, dynamic>{'enabled': true},
      'desktop': <String, dynamic>{'enabled': true},
      'telegram': <String, dynamic>{'enabled': false},
    },
    'accounts_summary': <String, dynamic>{'total': 1, 'enabled': 1},
    'updated_at': '2026-12-21T10:00:00Z',
  };

  final accounts = <Map<String, dynamic>>[
    {
      'id': 11,
      'provider': 'imap',
      'display_name': 'Рабочая почта',
      'sender': 'alice@work.invalid',
      'enabled': true,
      'is_default': true,
      'archived': false,
      'imap_host': 'imap.example.com',
      'imap_port': 993,
      'imap_username': 'alice@work.invalid',
      'has_imap_password': true,
      'smtp_host': 'smtp.example.com',
      'smtp_port': 465,
      'smtp_username': 'alice@work.invalid',
      'has_smtp_password': true,
      'folder': 'INBOX',
      'sync_interval_seconds': 120,
      'max_per_sync': 20,
      'config_revision': 1,
      'sync': {
        'status': 'idle',
        'synced_messages': 1,
        'pending_ai': 0,
        'consecutive_errors': 0,
      },
    },
  ];

  final emails = <int, Map<String, dynamic>>{
    101: {
      'uid': 101,
      'id': 101,
      'account_id': 11,
      'revision': 1,
      'analysis_status': 'done',
      'from': 'partner@company.invalid',
      'subject': 'Договор на Q1',
      'body': 'Здравствуйте, обсудим условия?',
      'received_at': '2026-12-21T09:00:00Z',
      'urgency': 'высокая',
      'suggested_action': 'Подготовить черновик',
      'status': 'draft_ready',
      'draft': 'Здравствуйте! Посмотрю детали и отвечу.',
      'suspicious': false,
      'suspicion_reason': '',
      'meeting_title': '',
      'meeting_start': '',
      'meeting_end': '',
      'calendar_note': '',
      'calendar_event_id': '',
    },
    102: {
      'uid': 102,
      'id': 102,
      'account_id': 11,
      'revision': 2,
      'analysis_status': 'done',
      'from': 'vendor@example.invalid',
      'subject': 'Подтверждение оплаты',
      'body': 'Ждём ответ',
      'received_at': '2026-12-21T08:00:00Z',
      'urgency': 'обычная',
      'suggested_action': '',
      'status': 'send_unknown',
      'draft': 'Хорошо',
      'suspicious': false,
      'suspicion_reason': '',
      'meeting_title': '',
      'meeting_start': '',
      'meeting_end': '',
      'calendar_note': '',
      'calendar_event_id': '',
    },
  };

  final calendarEvents = <Map<String, dynamic>>[];
  final jobs = <Map<String, dynamic>>[
    {
      'id': 50,
      'kind': 'sync',
      'status': 'running',
      'attempts': 1,
      'max_attempts': 4,
      'created_at_ms': 1797840000000,
      'updated_at_ms': 1797840010000,
      'error_code': '',
      'cancel_requested': false,
    },
    {
      'id': 51,
      'kind': 'send',
      'status': 'dead',
      'attempts': 1,
      'max_attempts': 1,
      'created_at_ms': 1797840000000,
      'updated_at_ms': 1797840020000,
      'error_code': 'send_unknown',
      'cancel_requested': false,
    },
  ];
  final sessions = <Map<String, dynamic>>[
    {
      'id': 1,
      'device_label': 'Microsoft Edge',
      'created_at': '2026-12-21T08:00:00Z',
      'expires_at': '2027-01-20T08:00:00Z',
      'current': true,
    },
    {
      'id': 2,
      'device_label': 'Android Phone',
      'created_at': '2026-12-20T08:00:00Z',
      'expires_at': '2027-01-19T08:00:00Z',
      'current': false,
    },
  ];
  final cancelledJobs = <int>[];
  final revokedSessions = <int>[];
  int nextAccountId = 20;
  int nextCalId = 1;

  http.Response _json(Object body, [int code = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    code,
    headers: {'content-type': 'application/json'},
  );

  late final client = MockClient((req) async {
    final p = req.url.path;
    final m = req.method;

    if (p == '/api/setup/status') {
      return _json({
        'initialized': initialized,
        'multi_user_enabled': true,
        'version': '0.5.0',
      });
    }
    if (p == '/api/setup/owner' && m == 'POST') {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      initialized = true;
      return _json({'token': 'tok-owner', 'login': b['login']}, 201);
    }
    if (p == '/api/login' && m == 'POST') {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      return _json({'token': 'tok-owner', 'login': b['login']});
    }
    if (req.headers['Authorization'] != 'Bearer tok-owner') {
      return _json({'error': 'нужно войти'}, 401);
    }
    if (p == '/api/me') {
      return _json({'login': 'alice', 'instance_id': 'fixture', 'owner_id': 1});
    }
    if (p == '/api/logout') return http.Response('', 204);
    if (p == '/api/status') {
      return _json({
        'core': 'ok',
        'sqlite': 'ok',
        'agent': 'ok',
        'ollama': 'ok',
        'calendar': 'ok',
        'events': 'durable',
      });
    }
    if (p == '/api/events') {
      return _json({'events': [], 'last_id': 0, 'durable': true});
    }
    if (p == '/api/events/deliveries') {
      return _json({
        'deliveries': [
          {
            'event_id': 1,
            'status': 'delivered',
            'attempts': 1,
            'last_attempt_at': 1,
            'acked_at': 1,
          },
        ],
      });
    }
    if (p == '/api/settings' && m == 'GET') return _json(settings);
    if (p == '/api/settings' && m == 'PATCH') {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      if (b["expected_version"] != settingsVersion) {
        return _json({"error": "Settings changed"}, 409);
      }
      settingsVersion++;
      settings['version'] = settingsVersion;
      if (b['language'] != null) settings['language'] = b['language'];
      if (b['timezone'] != null) settings['timezone'] = b['timezone'];
      if (b['onboarding_completed'] != null) {
        settings['onboarding_completed'] = b['onboarding_completed'];
      }
      if (b['profile'] is Map) {
        (settings['profile'] as Map).addAll(b['profile'] as Map);
      }
      if (b['appearance'] is Map) {
        (settings['appearance'] as Map).addAll(b['appearance'] as Map);
      }
      if (b['sync'] is Map) {
        (settings['sync'] as Map).addAll(b['sync'] as Map);
      }
      if (b['ai'] is Map) {
        (settings['ai'] as Map).addAll(b['ai'] as Map);
      }
      if (b['automation'] is Map) {
        (settings['automation'] as Map).addAll(b['automation'] as Map);
      }
      if (b['notifications'] is Map) {
        (settings['notifications'] as Map).addAll(b['notifications'] as Map);
      }
      return _json(settings);
    }
    if (p == '/api/sessions' && m == 'GET') {
      return _json({'sessions': sessions});
    }
    if (p.startsWith('/api/sessions/') && m == 'DELETE') {
      final id = int.parse(p.split('/').last);
      revokedSessions.add(id);
      sessions.removeWhere((s) => s['id'] == id);
      return http.Response('', 204);
    }
    if (p == '/api/backup/status') {
      return _json({
        'version': '0.5.0',
        'schema_version': 9,
        'accounts_active': accounts.where((a) => a['archived'] != true).length,
        'accounts_archived': accounts
            .where((a) => a['archived'] == true)
            .length,
        'messages_count': emails.length,
        'outbox_events': 4,
        'active_jobs': 1,
        'dead_jobs': 1,
        'backup_command': './secretary.ps1 backup',
        'restore_command': './secretary.ps1 restore <dir>',
      });
    }
    if (p == '/api/backup/export') {
      return _json({
        'version': '0.5.0',
        'owner': 'alice',
        'secrets_included': false,
        'settings': settings,
        'accounts': accounts,
      });
    }
    if (p == '/api/accounts' && m == 'GET') {
      return _json(
        req.url.queryParameters['include_archived'] == '1'
            ? accounts
            : accounts.where((a) => a['archived'] != true).toList(),
      );
    }
    if (p == '/api/accounts' && m == 'POST') {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      final created = {
        'id': nextAccountId++,
        'provider': b['provider'] ?? 'imap',
        'display_name': b['display_name'] ?? '',
        'sender': b['sender'],
        'enabled': true,
        'is_default': accounts.isEmpty,
        'archived': false,
        'imap_host': b['imap_host'] ?? '',
        'imap_port': b['imap_port'] ?? 993,
        'imap_username': b['imap_username'] ?? '',
        'has_imap_password': (b['imap_password'] as String? ?? '').isNotEmpty,
        'smtp_host': b['smtp_host'] ?? '',
        'smtp_port': b['smtp_port'] ?? 465,
        'smtp_username': b['smtp_username'] ?? '',
        'has_smtp_password': (b['smtp_password'] as String? ?? '').isNotEmpty,
        'folder': b['folder'] ?? 'INBOX',
        'sync_interval_seconds': b['sync_interval_seconds'] ?? 120,
        'max_per_sync': 20,
        'config_revision': 1,
        'sync': {'status': 'idle', 'synced_messages': 0, 'pending_ai': 0},
      };
      accounts.add(created);
      return _json(created, 201);
    }
    final accMatch = RegExp(r'^/api/accounts/(\d+)(?:/(\w+))?$').firstMatch(p);
    if (accMatch != null) {
      final id = int.parse(accMatch[1]!);
      final act = accMatch[2];
      final acc = accounts.firstWhere((a) => a['id'] == id);
      if (act == 'test') {
        return _json({
          'account_id': id,
          'ok': true,
          'imap': {'tested': true, 'ok': true, 'message': 'OK'},
          'smtp': {'tested': true, 'ok': true, 'message': 'OK'},
        });
      }
      if (act == 'sync') return _json({'id': 99, 'status': 'pending'}, 202);
      if (act == 'archive') {
        acc['archived'] = true;
        acc['enabled'] = false;
        acc['has_imap_password'] = false;
        return _json(acc);
      }
      if (act == 'purge') {
        accounts.removeWhere((a) => a['id'] == id);
        return http.Response('', 204);
      }
      if (act == 'disable') {
        acc['enabled'] = false;
        return _json(acc);
      }
      if (act == 'enable') {
        acc['enabled'] = true;
        return _json(acc);
      }
      if (act == 'default') {
        for (final a in accounts) {
          a['is_default'] = a['id'] == id;
        }
        return _json(acc);
      }
    }
    if (p == '/api/emails' && req.url.queryParameters['q'] == 'older') {
      return _json([
        {...emails[101]!, 'subject': 'older', 'uid': 900},
      ]);
    }
    if (p == '/api/emails') return _json(emails.values.toList());
    final emailMatch = RegExp(r'^/api/emails/(\d+)(?:/(\w+))?$').firstMatch(p);
    if (emailMatch != null) {
      final uid = int.parse(emailMatch[1]!);
      final act = emailMatch[2];
      final e = emails[uid]!;
      if (act == 'reconcile') {
        final b = jsonDecode(req.body) as Map<String, dynamic>;
        if (b['expected_revision'] != e['revision']) {
          return _json({'error': 'stale'}, 409);
        }
        e['status'] = b['resolution'];
        e['revision'] = (e['revision'] as int) + 1;
      }
      return _json(e);
    }
    if (p == '/api/calendar' && m == 'GET') {
      return _json({'events': calendarEvents});
    }
    if (p == '/api/calendar/events' && m == 'POST') {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      final ev = {
        'id': 'cal-${nextCalId++}',
        'title': b['title'],
        'start': b['start'],
        'end': b['end'],
        'description': b['description'] ?? '',
        'weekday': 'понедельник',
        'revision': 1,
      };
      calendarEvents.add(ev);
      return _json({'event': ev, 'conflicts': []}, 201);
    }
    if (p.startsWith('/api/calendar/events/') && m == 'DELETE') {
      final id = p.split('/').last;
      calendarEvents.removeWhere((e) => e['id'] == id);
      return http.Response('', 204);
    }
    if (p == '/api/calendar/conflicts') {
      return _json({'has_conflicts': false, 'conflicts': []});
    }
    if (p == '/api/calendar/free-slots') {
      return _json({
        'slots': [
          {'start': '2030-05-01 14:00', 'end': '2030-05-01 15:00'},
        ],
      });
    }
    if (p == '/api/jobs' && m == 'GET') {
      final filter = req.url.queryParameters['status'];
      final list = filter == null
          ? jobs
          : jobs.where((j) => j['status'] == filter).toList();
      return _json({
        'jobs': list,
        'counts': {
          'running': jobs.where((j) => j['status'] == 'running').length,
          'pending': 0,
          'retrying': 0,
          'completed': 3,
          'failed': 0,
          'dead': jobs.where((j) => j['status'] == 'dead').length,
        },
        'retries': 2,
        'last_started_at_ms': 1797840010000,
      });
    }
    if (p == '/api/jobs/workers') {
      return _json({
        'workers': [
          {
            'job_id': 50,
            'worker_id': 'abcdef1234567890',
            'lease_until_ms': 1797840090000,
            'heartbeat_at_ms': 1797840010000,
            'expired': false,
          },
        ],
      });
    }
    final jobMatch = RegExp(r'^/api/jobs/(\d+)(?:/(\w+))?$').firstMatch(p);
    if (jobMatch != null) {
      final id = int.parse(jobMatch[1]!);
      final act = jobMatch[2];
      final j = jobs.firstWhere((x) => x['id'] == id);
      if (act == 'cancel') {
        cancelledJobs.add(id);
        j['status'] = 'failed';
        j['error_code'] = 'cancelled';
        return _json({'id': id}, 202);
      }
      return _json({
        'job': j,
        'attempts': [
          {
            'attempt': 1,
            'worker_id': 'abcdef12',
            'started_at_ms': 1797840000000,
            'finished_at_ms': 1797840020000,
            'outcome': j['status'],
            'error_code': j['error_code'],
          },
        ],
      });
    }
    return _json({'error': 'not found: $m $p'}, 404);
  });
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'reject cleartext remote endpoints before credentials leave the client',
    () async {
      var hits = 0;
      final api = ApiClient(
        httpClient: MockClient((r) async {
          hits++;
          return http.Response('{}', 401);
        }),
      );
      for (final url in [
        'http://mail.invalid',
        'http://192.168.1.1',
        'https://user@host.invalid',
        'http://127.0.0.1.invalid',
      ]) {
        api.baseUrl = url;
        await expectLater(
          HttpAuthRepository(api).signIn(login: 'alice', password: 'fixture'),
          throwsA(isA<ApiException>()),
        );
      }
      expect(hits, 0);
    },
  );

  test('draft account purge does not affect other owners or servers', () async {
    for (final (host, user, id, account) in [
      ('a', 'alice', 1, 11),
      ('b', 'alice', 1, 11),
      ('a', 'bob', 1, 11),
      ('a', 'alice', 2, 12),
    ]) {
      await DraftStore.save(host, user, id, 'edit', accountId: account);
    }
    expect(await DraftStore.load('a', 'alice', 1, accountId: 12), isNull);
    await DraftStore.clearAccount('a', 'alice', 11);
    expect(await DraftStore.load('a', 'alice', 1), isNull);
    expect(await DraftStore.load('a', 'alice', 2), 'edit');
    expect(await DraftStore.load('b', 'alice', 1), 'edit');
    expect(await DraftStore.load('a', 'bob', 1), 'edit');
  });

  test(
    'legacy drafts are preserved in quarantine until explicit recovery',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({
        'local_draft|https://old|alice|41': ['7', 'old draft'],
        'session_token': 'old-session',
      });
      await ClientStorage.migrateDrafts();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('local_draft|https://old|alice|41'), false);
      expect(await DraftStore.load('instance|1', 'alice', 41), isNull);
      expect(
        await DraftStore.legacyDraft('https://old', 'alice', 41, 8),
        isNull,
      );
      final draft = await DraftStore.legacyDraft('https://old', 'alice', 41, 7);
      expect(draft, 'old draft');
      await DraftStore.recoverLegacy(
        'https://old',
        'instance|1',
        'alice',
        41,
        7,
        draft!,
      );
      expect(await DraftStore.load('instance|1', 'alice', 41), 'old draft');
      expect(
        await DraftStore.legacyDraft('https://old', 'alice', 41, 7),
        isNull,
      );
      expect(await ClientStorage.readSession(), 'old-session');
      expect(prefs.containsKey('session_token'), false);
      expect(await ClientStorage.readSession(), 'old-session');
      await ClientStorage.writeSession(null);
      expect(await ClientStorage.readSession(), isNull);
    },
  );

  test(
    'web draft encryption binds ciphertext to owner, instance and message',
    () async {
      SharedPreferences.setMockInitialValues({});
      final key = SecretKey(List.filled(32, 7));
      final a = ProtectedDraftStorage.web('instance|1', key);
      final b = ProtectedDraftStorage.web(
        'instance|2',
        SecretKey(List.filled(32, 8)),
      );
      await a.write(key: 'message-1', value: 'private edit');
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString('protected_draft|instance|1|message-1')!;
      expect(stored, isNot(contains('private edit')));
      expect(await b.read(key: 'message-1'), isNull);
      expect(
        await ProtectedDraftStorage.web(
          'instance|1',
          key,
        ).read(key: 'message-1'),
        'private edit',
      );
      await prefs.setString('protected_draft|instance|2|message-1', stored);
      await expectLater(b.read(key: 'message-1'), throwsA(anything));
      await prefs.setString('protected_draft|instance|1|message-2', stored);
      await expectLater(a.read(key: 'message-2'), throwsA(anything));
    },
  );

  test('late 401 cannot invalidate replacement session', () async {
    final reply = Completer<http.Response>();
    final api = ApiClient(httpClient: MockClient((_) => reply.future))
      ..token = 'old';
    final call = HttpAuthRepository(api).identify();
    api.token = 'new';
    reply.complete(http.Response('{}', 401));
    await expectLater(call, throwsA(isA<ApiException>()));
    expect(api.token, 'new');
  });

  testWidgets('compact login with keyboard and English labels', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    final gw = FullV050Gateway();
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(TextField, 'Login'));
    await tester.enterText(find.widgetWithText(TextField, 'Login'), 'alice');
    await tester.ensureVisible(find.widgetWithText(TextField, 'Password'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Password'),
      'fixture-password',
    );
    await tester.ensureVisible(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('stale settings patch preserves unsaved form after refresh', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok-owner'});
    final gw = FullV050Gateway();
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    final profile = find.byType(TextField).first;
    await tester.enterText(profile, 'unsaved profile');
    gw.settingsVersion++;
    gw.settings['version'] = gw.settingsVersion;
    (gw.settings['profile'] as Map)['display_name'] = 'remote profile';
    await tester.tap(find.text('Тёмная'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(profile).controller!.text,
      'unsaved profile',
    );
    expect(find.text('Settings changed'), findsWidgets);
  });

  testWidgets('search goes to Core for mail outside initial page', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok-owner'});
    final gw = FullV050Gateway();
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'older');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('older'), findsAtLeastNWidgets(2));
  });

  Future<void> scrollAndTap(
    WidgetTester tester,
    Finder target, {
    double delta = 250,
  }) async {
    final verticalList = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(target, delta, scrollable: verticalList);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('first-run owner setup + 5-step onboarding wizard flow', (
    tester,
  ) async {
    final gw = FullV050Gateway(initialized: false)
      ..settings.remove('updated_at')
      ..settings['onboarding_completed'] = false
      ..accounts.clear()
      ..emails.clear();

    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Первый запуск? Создать владельца'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Логин'), 'alice');
    await tester.enterText(
      find.widgetWithText(TextField, 'Пароль'),
      'super-secret-123',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Повторите пароль'),
      'super-secret-123',
    );
    await tester.tap(find.text('Создать владельца'));
    await tester.pumpAndSettle();

    // Lands in Onboarding Step 1 -> walk through all 5 steps.
    expect(find.text('1. Профиль'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Alice Smith');
    await scrollAndTap(tester, find.text('Далее'));

    expect(find.text('2. Язык и часовой пояс'), findsOneWidget);
    await scrollAndTap(tester, find.text('Далее'));

    expect(find.text('3. Первый почтовый аккаунт'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Email отправителя'),
      'alice@yandex.ru',
    );
    await scrollAndTap(tester, find.text('Сохранить и проверить соединение'));
    expect(find.text('Подключение успешно'), findsOneWidget);
    await scrollAndTap(tester, find.text('Далее'));

    expect(find.text('4. Синхронизация и ИИ'), findsOneWidget);
    await scrollAndTap(tester, find.text('Далее'));

    expect(find.text('5. Готово к работе'), findsOneWidget);
    await scrollAndTap(tester, find.text('Завершить'));

    expect(gw.settings['onboarding_completed'], isTrue);
    expect(gw.accounts.length, 1);
    expect(find.text('Входящие'), findsOneWidget);
  });

  testWidgets(
    'settings: live dark theme, English switch, session revoke & backup export',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({'session_token': 'tok-owner'});
      final gw = FullV050Gateway();
      await tester.pumpWidget(
        SecretaryApp(
          api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pumpAndSettle();

      expect(find.text('Профиль пользователя'), findsOneWidget);
      expect(find.text('Внешний вид'), findsOneWidget);

      // Switch Theme to Dark -> MaterialApp updates live.
      await tester.tap(find.text('Тёмная'));
      await tester.pumpAndSettle();
      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);

      // Switch Language to English -> UI updates live.
      await tester.tap(find.text('English (en)'));
      await tester.pumpAndSettle();
      expect(find.text('User Profile'), findsOneWidget);
      expect(find.text('Language & Region'), findsOneWidget);

      // Scroll main vertical ListView to Sessions & Devices -> revoke secondary Android Phone session.
      final verticalList = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Android Phone'),
        300,
        scrollable: verticalList,
      );
      await tester.pumpAndSettle();
      final revokeButtons = find.text('Revoke');
      await tester.tap(revokeButtons.last);
      await tester.pumpAndSettle();
      expect(gw.revokedSessions, contains(2));
      await tester.ensureVisible(find.text('Revoke'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Revoke'));
      await tester.pumpAndSettle();
      expect(gw.revokedSessions, isNot(contains(1)));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      final export = find.text('Export settings & metadata (no secrets)');
      await tester.scrollUntilVisible(export, 200, scrollable: verticalList);
      await tester.pumpAndSettle();
      await tester.tap(export);
      await tester.pumpAndSettle();
      expect(find.text('Configuration Export (No Secrets)'), findsOneWidget);
      final config = jsonDecode(
        tester.widget<SelectableText>(find.byType(SelectableText).last).data!,
      );
      expect(config['secrets_included'], false);
      expect(config['owner'], 'alice');
    },
  );

  testWidgets(
    'multi-account manager: add, test, archive, and permanently delete',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({'session_token': 'tok-owner'});
      final gw = FullV050Gateway();
      await tester.pumpWidget(
        SecretaryApp(
          api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.alternate_email));
      await tester.pumpAndSettle();
      expect(find.text('Рабочая почта'), findsOneWidget);

      // Test connection
      await tester.tap(find.text('Проверить'));
      await tester.pumpAndSettle();
      expect(find.text('Проверка подключения: ОК'), findsOneWidget);

      // Archive -> then permanently delete
      await tester.tap(find.text('Архивировать'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Архивировать'));
      await tester.pumpAndSettle();
      expect(find.text('Удалить навсегда'), findsOneWidget);

      await tester.tap(find.text('Удалить навсегда'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Удалить'));
      await tester.pumpAndSettle();
      expect(gw.accounts, isEmpty);
    },
  );

  testWidgets('calendar CRUD: create event, check conflicts, and delete', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok-owner'});
    final gw = FullV050Gateway();
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.calendar_month_outlined));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Новое событие'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Название'),
      'Планирование v0.5.0',
    );
    await tester.tap(find.text('Проверить конфликты'));
    await tester.pumpAndSettle();
    expect(find.text('14:00–15:00'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Сохранить'));
    await tester.pumpAndSettle();
    expect(find.text('Планирование v0.5.0'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Удалить'));
    await tester.pumpAndSettle();
    expect(gw.calendarEvents, isEmpty);
  });

  testWidgets(
    'durable jobs monitor: inspect DLQ error explanation, cancel job, and outbox deliveries',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({'session_token': 'tok-owner'});
      final gw = FullV050Gateway();
      await tester.pumpWidget(
        SecretaryApp(
          api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.work_history_outlined));
      await tester.pumpAndSettle();

      expect(find.text('Активные воркеры'), findsOneWidget);
      expect(find.textContaining('#51'), findsOneWidget);

      // Tap DLQ job #51 -> see human-readable send_unknown explanation + attempt history.
      await tester.tap(find.textContaining('#51'));
      await tester.pumpAndSettle();
      expect(find.text('История выполнения'), findsOneWidget);
      expect(find.textContaining('Отправленные'), findsAtLeastNWidgets(1));
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();

      // Cancel running job #50.
      await tester.tap(find.byIcon(Icons.cancel_outlined));
      await tester.pumpAndSettle();
      expect(gw.cancelledJobs, contains(50));

      // Switch to Outbox Deliveries view.
      await tester.tap(find.textContaining('Доставки Outbox'));
      await tester.pumpAndSettle();
      expect(find.text('Событие Outbox #1'), findsOneWidget);
    },
  );

  testWidgets(
    'local draft autosave persists across screen close + send_unknown reconcile',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({'session_token': 'tok-owner'});
      final gw = FullV050Gateway();
      await tester.pumpWidget(
        SecretaryApp(
          api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
        ),
      );
      await tester.pumpAndSettle();

      // Open email 101, edit draft, check immediately, navigate back, reopen -> local edit restored!
      await tester.tap(find.text('Договор на Q1'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(
          TextField,
          'Здравствуйте! Посмотрю детали и отвечу.',
        ),
        'Мой несохранённый черновик',
      );
      await tester.pump();
      expect(
        await DraftStore.load('fixture|1', 'alice', 101),
        'Мой несохранённый черновик',
      );
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Договор на Q1'));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(TextField, 'Мой несохранённый черновик'),
        findsOneWidget,
      );
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      // Reconcile send_unknown email 102 from "Отправленные" category.
      await tester.ensureVisible(find.text('Отправленные'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отправленные'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Подтверждение оплаты'));
      await tester.pumpAndSettle();
      expect(find.text('Исход отправки не подтверждён'), findsOneWidget);
      await tester.tap(find.text('Письмо ушло (Отправлено)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Подтвердить'));
      await tester.pumpAndSettle();
      expect(gw.emails[102]!['status'], 'sent');
    },
  );
}
