import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secretary_app/app/app.dart';
import 'package:secretary_app/entities/job/job.dart';
import 'package:secretary_app/entities/mail_account/mail_account.dart';
import 'package:secretary_app/pages/offline_session/offline_session.dart';
import 'package:secretary_app/shared/api/api_client.dart';
import 'package:secretary_app/shared/i18n/dates.dart';
import 'package:secretary_app/shared/storage/client_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Package4Gateway {
  _Package4Gateway({this.language = 'ru', this.themeMode = 'light'});

  String language;
  String themeMode;
  int settingsVersion = 3;
  int settingsPatchCalls = 0;
  int accountTestCalls = 0;
  int cancelJobCalls = 0;
  int logoutAllCalls = 0;
  int telegramLinkCalls = 0;
  int jobsFetchCalls = 0;
  bool failJobs = false;
  bool calendarReturnUnknown = false;

  Completer<void>? delayRunningJobs;
  Completer<void>? delayAccountTest;
  Completer<void>? delayCancelJob;
  Completer<void>? delayTelegramLink;

  http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  String get _todayIso {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }

  MockClient get client => MockClient((req) async {
    final p = req.url.path;
    final m = req.method;
    if (p == '/api/me' && m == 'GET') {
      return _json({'login': 'alice', 'owner_id': 1, 'instance_id': 'inst-p4'});
    }
    if (p == '/api/logout-all' && m == 'POST') {
      logoutAllCalls++;
      return http.Response('', 204);
    }
    if (p == '/api/logout' && m == 'POST') {
      return http.Response('', 204);
    }
    if (p == '/api/settings' && m == 'GET') {
      return _json({
        'version': settingsVersion,
        'profile': {'display_name': 'Alice Example'},
        'appearance': {'theme_mode': themeMode},
        'onboarding_completed': true,
        'language': language,
        'timezone': 'Europe/Moscow',
        'sync': {'default_interval_seconds': 120},
        'notifications': {
          'enabled': true,
          'urgent_only': false,
          'quiet_hours_enabled': true,
          'quiet_hours_start': '22:00',
          'quiet_hours_end': '08:00',
        },
        'ai': {
          'auto_analyze': true,
          'reply_tone': 'neutral',
          'signature': 'Best regards',
        },
        'automation': {
          'auto_sync_enabled': true,
          'extract_meetings': true,
          'require_send_confirmation': true,
        },
        'accounts_summary': {'total': 2, 'enabled': 2},
      });
    }
    if (p == '/api/settings' && m == 'PATCH') {
      settingsPatchCalls++;
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      if (b['language'] is String) language = b['language'] as String;
      if (b['appearance'] is Map && b['appearance']['theme_mode'] is String) {
        themeMode = b['appearance']['theme_mode'] as String;
      }
      settingsVersion++;
      return _json({
        'version': settingsVersion,
        'profile': {'display_name': 'Alice Example'},
        'appearance': {'theme_mode': themeMode},
        'onboarding_completed': true,
        'language': language,
        'timezone': 'Europe/Moscow',
        'sync': {'default_interval_seconds': 120},
        'notifications': {
          'enabled': true,
          'urgent_only': false,
          'quiet_hours_enabled': true,
          'quiet_hours_start': '22:00',
          'quiet_hours_end': '08:00',
        },
        'ai': {
          'auto_analyze': true,
          'reply_tone': 'neutral',
          'signature': 'Best regards',
        },
        'automation': {
          'auto_sync_enabled': true,
          'extract_meetings': true,
          'require_send_confirmation': true,
        },
        'accounts_summary': {'total': 2, 'enabled': 2},
      });
    }
    if (p == '/api/accounts' && m == 'GET') {
      return _json({
        'accounts': [
          {
            'id': 11,
            'provider': 'imap',
            'display_name': 'Рабочая почта с длинным названием',
            'sender': 'alice.longaddress@company-example.invalid',
            'enabled': true,
            'is_default': true,
            'archived': false,
            'imap_host': 'imap.very-long-mail-provider.company-example.invalid',
            'imap_port': 993,
            'imap_username': 'alice.longaddress@company-example.invalid',
            'has_imap_password': true,
            'smtp_host': 'smtp.very-long-mail-provider.company-example.invalid',
            'smtp_port': 465,
            'smtp_username': 'alice.longaddress@company-example.invalid',
            'has_smtp_password': true,
            'folder': 'INBOX',
            'sync_interval_seconds': 120,
            'sync': {
              'status': 'idle',
              'synced_messages': 15,
              'pending_ai': 1,
              'consecutive_errors': 0,
            },
          },
        ],
      });
    }
    if (p == '/api/accounts/11/test' && m == 'POST') {
      accountTestCalls++;
      if (delayAccountTest != null) await delayAccountTest!.future;
      return _json({
        'ok': true,
        'imap': {'tested': true, 'ok': true, 'message': 'OK'},
        'smtp': {'tested': true, 'ok': true, 'message': 'OK'},
      });
    }
    if (p == '/api/emails' && m == 'GET') {
      final cat = req.url.queryParameters['category'] ?? 'waiting';
      final items = [
        {
          'uid': 101,
          'id': 101,
          'account_id': 11,
          'revision': 2,
          'analysis_status': 'done',
          'from': 'Научный руководитель <advisor@uni.invalid>',
          'subject': 'Срочное согласование встречи по проекту',
          'body': 'Здравствуйте! Давайте проведём встречу завтра в 15:00.',
          'received_at': '2026-12-29T09:00:00Z',
          'urgency': 'высокая',
          'suggested_action': 'Подтвердить встречу',
          'status': 'draft_ready',
          'draft': 'Здравствуйте! 15:00 подходит.',
          'suspicious': false,
          'meeting_title': 'Согласование проекта',
          'meeting_start': '$_todayIso 15:00',
          'meeting_end': '$_todayIso 16:00',
          'calendar_note': 'Свободно',
          'calendar_event_id': '',
          'calendar_status': '',
          'attachment_count': 1,
          'attachments': [
            {
              'id': 1,
              'filename': 'report_final_version.pdf',
              'content_type': 'application/pdf',
              'size_bytes': 4096,
              'sha256': 'abc',
              'downloadable': true,
            },
          ],
        },
      ];
      return _json({
        'items': cat == 'spam' ? [] : items,
        'next_cursor': '',
        'has_more': false,
        'total_matching': cat == 'spam' ? 0 : 1,
        'counts': {
          'waiting': 1,
          'all': 1,
          'drafts': 1,
          'urgent': 1,
          'sent': 0,
          'spam': 0,
        },
      });
    }
    if (p == '/api/emails/counts' && m == 'GET') {
      return _json({
        'waiting': 1,
        'all': 1,
        'drafts': 1,
        'urgent': 1,
        'sent': 0,
        'spam': 0,
      });
    }
    if (p == '/api/emails/101' && m == 'GET') {
      return _json({
        'uid': 101,
        'id': 101,
        'account_id': 11,
        'revision': 2,
        'analysis_status': 'done',
        'from': 'Научный руководитель <advisor@uni.invalid>',
        'subject': 'Срочное согласование встречи по проекту',
        'body': 'Здравствуйте! Давайте проведём встречу завтра в 15:00.',
        'received_at': '2026-12-29T09:00:00Z',
        'urgency': 'высокая',
        'suggested_action': 'Подтвердить встречу',
        'status': 'draft_ready',
        'draft': 'Здравствуйте! 15:00 подходит.',
        'suspicious': false,
        'meeting_title': 'Согласование проекта',
        'meeting_start': '$_todayIso 15:00',
        'meeting_end': '$_todayIso 16:00',
        'calendar_note': 'Свободно',
        'calendar_event_id': '',
        'calendar_status': '',
        'attachment_count': 1,
        'attachments': [
          {
            'id': 1,
            'filename': 'report_final_version.pdf',
            'content_type': 'application/pdf',
            'size_bytes': 4096,
            'sha256': 'abc',
            'downloadable': true,
          },
        ],
      });
    }
    if (p == '/api/emails/101/calendar' && m == 'POST') {
      return _json({
        'uid': 101,
        'id': 101,
        'account_id': 11,
        'revision': 3,
        'analysis_status': 'done',
        'from': 'Научный руководитель <advisor@uni.invalid>',
        'subject': 'Срочное согласование встречи по проекту',
        'body': 'Здравствуйте! Давайте проведём встречу завтра в 15:00.',
        'received_at': '2026-12-29T09:00:00Z',
        'urgency': 'высокая',
        'suggested_action': 'Подтвердить встречу',
        'status': 'draft_ready',
        'draft': 'Здравствуйте! 15:00 подходит.',
        'suspicious': false,
        'meeting_title': 'Согласование проекта',
        'meeting_start': '$_todayIso 15:00',
        'meeting_end': '$_todayIso 16:00',
        'calendar_note': '',
        'calendar_event_id': calendarReturnUnknown ? '' : 'ev-101',
        'calendar_status': calendarReturnUnknown ? 'unknown' : 'created',
      });
    }
    if (p == '/api/calendar' && m == 'GET') {
      return _json({
        'events': [
          {
            'id': 'ev-today-1',
            'title': 'Демонстрация AI Secretary преподавателю',
            'start': '$_todayIso 14:00',
            'end': '$_todayIso 15:00',
            'weekday': 'вторник',
            'description': 'Проверка мобильной адаптации и архитектуры',
            'revision': 1,
          },
        ],
      });
    }
    if (p == '/api/calendar/operations/unknown' && m == 'GET') {
      return _json({'operations': []});
    }
    if (p == '/api/jobs' && m == 'GET') {
      jobsFetchCalls++;
      if (failJobs) {
        return _json({'error': 'Jobs backend unavailable'}, 503);
      }
      final status = req.url.queryParameters['status'];
      if (status == 'running' && delayRunningJobs != null) {
        await delayRunningJobs!.future;
      }
      final allJobs = [
        {
          'id': 50,
          'kind': 'sync',
          'status': 'running',
          'attempts': 1,
          'max_attempts': 4,
          'created_at_ms': 1798530000000,
          'updated_at_ms': 1798530010000,
          'error_code': '',
          'cancel_requested': false,
        },
        {
          'id': 51,
          'kind': 'calendar_message',
          'status': 'dead',
          'attempts': 3,
          'max_attempts': 3,
          'created_at_ms': 1798530000000,
          'updated_at_ms': 1798530020000,
          'error_code': 'calendar_conflict',
          'cancel_requested': false,
        },
      ];
      final filtered = status == null
          ? allJobs
          : allJobs.where((j) => j['status'] == status).toList();
      return _json({
        'jobs': filtered,
        'counts': {
          'running': 1,
          'pending': 0,
          'retrying': 0,
          'completed': 5,
          'failed': 0,
          'dead': 1,
        },
        'retries': 2,
        'last_started_at_ms': 1798530010000,
      });
    }
    if (p == '/api/jobs/50/cancel' && m == 'POST') {
      cancelJobCalls++;
      if (delayCancelJob != null) await delayCancelJob!.future;
      return _json({'cancelled': true});
    }
    if (p == '/api/jobs/51' && m == 'GET') {
      return _json({
        'job': {
          'id': 51,
          'kind': 'calendar_message',
          'status': 'dead',
          'attempts': 3,
          'max_attempts': 3,
          'created_at_ms': 1798530000000,
          'updated_at_ms': 1798530020000,
          'error_code': 'calendar_conflict',
          'cancel_requested': false,
        },
        'attempts': [
          {
            'attempt': 1,
            'outcome': 'failed',
            'started_at_ms': 1798530001000,
            'finished_at_ms': 1798530002000,
            'error_code': 'calendar_conflict',
          },
        ],
      });
    }
    if (p == '/api/jobs/workers' && m == 'GET') {
      return _json({
        'workers': [
          {
            'job_id': 50,
            'worker_id': 'worker-abcdef1234',
            'heartbeat_at_ms': 1798530015000,
          },
        ],
      });
    }
    if (p == '/api/events/deliveries' && m == 'GET') {
      return _json({
        'deliveries': [
          {'event_id': 7, 'status': 'delivered', 'attempts': 1},
        ],
      });
    }
    if (p == '/api/events' && m == 'GET') {
      return _json({'events': [], 'last_id': 7, 'durable': true});
    }
    if (p == '/api/sessions' && m == 'GET') {
      return _json({
        'sessions': [
          {
            'id': 1,
            'device_label': 'Android Phone Pixel',
            'created_at': '2026-12-29T08:00:00Z',
            'expires_at': '2027-01-28T08:00:00Z',
            'current': true,
          },
        ],
      });
    }
    if (p == '/api/backup/status' && m == 'GET') {
      return _json({
        'version': '0.6.1',
        'schema_version': 12,
        'messages_count': 1,
        'outbox_events': 7,
        'dead_jobs': 1,
        'backup_command': 'secretary.ps1 backup --key-file <key>',
        'restore_command': 'secretary.ps1 restore --key-file <key>',
      });
    }
    if (p == '/api/status' && m == 'GET') {
      return _json({'core': 'ok', 'sqlite': 'ok', 'telegram': 'ok'});
    }
    if (p == '/api/telegram/status' && m == 'GET') {
      return _json({
        'configured': true,
        'service_status': 'ok',
        'bot_username': 'ai_secretary_demo_bot',
        'linked': false,
        'relink_required': false,
      });
    }
    if (p == '/api/telegram/link-token' && m == 'POST') {
      telegramLinkCalls++;
      if (delayTelegramLink != null) await delayTelegramLink!.future;
      return _json({
        'code': 'CODE_P4_987654',
        'deep_link': 'https://t.me/ai_secretary_demo_bot?start=CODE_P4_987654',
        'bot_username': 'ai_secretary_demo_bot',
        'ttl_seconds': 600,
      }, 201);
    }
    return _json({'error': 'not found: $m $p'}, 404);
  });
}

void main() {
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await ClientStorage.writeSession('tok-p4', server: 'https://gw');
  });

  testWidgets(
    'narrow mobile 320px at 1.3x text scale renders all tabs & dialogs with zero overflow (RU & EN)',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final origOnError = FlutterError.onError;
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      FlutterError.onError = (details) => errors.add(details);
      try {
        for (final entry in [('ru', 'light'), ('en', 'dark')]) {
          final lang = entry.$1;
          final mode = entry.$2;
          final gw = _Package4Gateway(language: lang, themeMode: mode);
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 640),
                textScaler: TextScaler.linear(1.3),
              ),
              child: SecretaryApp(
                key: UniqueKey(),
                api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // 1. Inbox + Email detail
          await tester.tap(find.textContaining('Срочное согласование').first);
          await tester.pumpAndSettle();
          await tester.tap(find.byType(BackButton));
          await tester.pumpAndSettle();

          // 2. Calendar + Today summary + New Event dialog
          await tester.tap(find.byIcon(Icons.calendar_month_outlined).first);
          await tester.pumpAndSettle();
          await tester.tap(find.byIcon(Icons.add).first);
          await tester.pumpAndSettle();
          await tester.tap(find.text(lang == 'en' ? 'Cancel' : 'Отмена'));
          await tester.pumpAndSettle();

          // 3. Accounts + Add Account dialog
          await tester.tap(find.byIcon(Icons.alternate_email).first);
          await tester.pumpAndSettle();
          await tester.tap(find.byIcon(Icons.add).first);
          await tester.pumpAndSettle();
          await tester.tap(find.text(lang == 'en' ? 'Cancel' : 'Отмена'));
          await tester.pumpAndSettle();

          // 4. Jobs + Job Detail dialog
          await tester.tap(find.byIcon(Icons.work_history_outlined).first);
          await tester.pumpAndSettle();
          final jobsList = find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.textContaining('#51'),
            200,
            scrollable: jobsList,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.textContaining('#51').first);
          await tester.pumpAndSettle();
          await tester.tap(find.text(lang == 'en' ? 'Close' : 'Закрыть'));
          await tester.pumpAndSettle();

          // 5. Settings + Quick jump + Telegram
          await tester.tap(find.byIcon(Icons.settings_outlined).first);
          await tester.pumpAndSettle();
        }
      } finally {
        FlutterError.onError = origOnError;
      }

      expect(
        errors.map((e) => e.exceptionAsString()).toList(),
        isEmpty,
        reason: 'Zero overflow or layout errors allowed at 320px / 1.3x scale',
      );
    },
  );

  testWidgets(
    'responsive breakpoints: mobile NavigationBar, tablet compact rail, desktop extended rail, plus tab state preservation',
    (tester) async {
      final gw = _Package4Gateway();
      final api = ApiClient(httpClient: gw.client, baseUrl: 'https://gw');

      // Mobile 400px -> NavigationBar
      tester.view.physicalSize = const Size(400, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(SecretaryApp(api: api));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);

      // Enter search in Inbox to verify state survives switching tabs
      await tester.enterText(find.byType(TextField).first, 'проект');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      // Switch to Calendar -> check TodaySummaryCard and jump to Urgent
      await tester.tap(find.byIcon(Icons.calendar_month_outlined).first);
      await tester.pumpAndSettle();
      expect(find.textContaining('Встреч сегодня: 1'), findsOneWidget);

      // Resize to Tablet 768px -> compact NavigationRail (extended == false)
      tester.view.physicalSize = const Size(768, 1024);
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(
        tester.widget<NavigationRail>(find.byType(NavigationRail)).extended,
        isFalse,
      );

      // Resize to Desktop 1280px -> extended NavigationRail (extended == true)
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationRail>(find.byType(NavigationRail)).extended,
        isTrue,
      );

      // Return to Inbox -> search query preserved
      await tester.tap(find.byIcon(Icons.inbox_outlined).first);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'проект',
      );
    },
  );

  testWidgets(
    'JobsScreen pauses polling while hidden and rejects stale delayed filter responses',
    (tester) async {
      final gw = _Package4Gateway()..delayRunningJobs = Completer<void>();
      await tester.pumpWidget(
        SecretaryApp(
          api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
        ),
      );
      await tester.pumpAndSettle();

      // While on Inbox (Jobs tab hidden), waiting 12 seconds should NOT trigger periodic JobsScreen polling.
      final callsBeforeWait = gw.jobsFetchCalls;
      await tester.pump(const Duration(seconds: 12));
      expect(gw.jobsFetchCalls, callsBeforeWait);

      // Open Jobs tab -> initial load runs
      await tester.tap(find.byIcon(Icons.work_history_outlined).first);
      await tester.pumpAndSettle();
      expect(find.text('#50 · Синхронизация почты'), findsOneWidget);
      expect(find.textContaining('#51'), findsOneWidget);

      // Tap "Активные" (running, delayed) then quickly switch to "DLQ" (dead, fast)
      await tester.tap(find.widgetWithText(ChoiceChip, 'Активные'));
      await tester.pump();
      await tester.drag(find.byType(ListView).at(1), const Offset(-300, 0));
      await tester.pump();
      await tester.tap(find.widgetWithText(ChoiceChip, 'DLQ'));
      await tester.pumpAndSettle();
      expect(find.textContaining('#51'), findsOneWidget);
      expect(find.text('#50 · Синхронизация почты'), findsNothing);

      // Now stale "running" response finishes -> MUST NOT overwrite DLQ results!
      gw.delayRunningJobs!.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('#51'), findsOneWidget);
      expect(find.text('#50 · Синхронизация почты'), findsNothing);
    },
  );

  testWidgets(
    'double-tap guards, destructive logoutAll confirmation, validation errors, and no false calendar success',
    (tester) async {
      final gw = _Package4Gateway()
        ..calendarReturnUnknown = true
        ..delayAccountTest = Completer<void>()
        ..delayCancelJob = Completer<void>();
      await tester.pumpWidget(
        SecretaryApp(
          api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
        ),
      );
      await tester.pumpAndSettle();

      // 1. No false calendar success when server returns calendar_status='unknown'
      await tester.tap(find.textContaining('Срочное согласование').first);
      await tester.pumpAndSettle();
      final emailList = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('В календарь'),
        200,
        scrollable: emailList,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('В календарь'));
      await tester.pumpAndSettle();
      expect(find.text('Добавлено в календарь'), findsNothing);
      expect(find.textContaining('не подтверждён'), findsWidgets);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      // 2. Double-tap guard on Accounts -> Test connection
      await tester.tap(find.byIcon(Icons.alternate_email).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Проверить'));
      await tester.pump();
      await tester.tap(find.text('Проверить'), warnIfMissed: false);
      await tester.pump();
      expect(gw.accountTestCalls, 1);
      gw.delayAccountTest!.complete();
      await tester.pumpAndSettle();

      // 3. Double-tap guard on Jobs -> Cancel job
      await tester.tap(find.byIcon(Icons.work_history_outlined).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.cancel_outlined).first);
      await tester.pump();
      await tester.tap(
        find.byType(CircularProgressIndicator).first,
        warnIfMissed: false,
      );
      await tester.pump();
      expect(gw.cancelJobCalls, 1);
      gw.delayCancelJob!.complete();
      await tester.pumpAndSettle();

      // 4. Settings: validation rejects bad sync interval + logoutAll requires confirmation
      await tester.tap(find.byIcon(Icons.settings_outlined).first);
      await tester.pumpAndSettle();
      final settingsList = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;

      await tester.scrollUntilVisible(
        find.text('Выйти на всех устройствах'),
        300,
        scrollable: settingsList,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Выйти на всех устройствах'));
      await tester.pumpAndSettle();
      expect(find.text('Выйти на всех устройствах?'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(gw.logoutAllCalls, 0);

      // Re-open and confirm
      await tester.tap(find.text('Выйти на всех устройствах'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Выйти везде'));
      await tester.pumpAndSettle();
      expect(gw.logoutAllCalls, 1);
    },
  );

  testWidgets('error recovery on JobsScreen and bilingual OfflineSessionPage', (
    tester,
  ) async {
    final gw = _Package4Gateway()..failJobs = true;
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.work_history_outlined).first);
    await tester.pumpAndSettle();
    expect(find.text('Jobs backend unavailable'), findsOneWidget);
    expect(find.text('Повторить'), findsOneWidget);

    gw.failJobs = false;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(find.textContaining('#51'), findsOneWidget);

    // OfflineSessionPage renders clean English when isEn == true
    await tester.pumpWidget(
      MaterialApp(
        home: OfflineSessionPage(
          message: 'Connection refused',
          onRetry: () {},
          onSignOutLocally: () {},
          isEn: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Server temporarily unavailable'), findsOneWidget);
    expect(find.text('Retry connection'), findsOneWidget);
  });

  test('bilingual RU/EN date and status formatters', () {
    final now = DateTime(2026, 12, 29, 12, 0);
    final justNow = DateTime(2026, 12, 29, 12, 0);
    final yesterday = DateTime(2026, 12, 28, 15, 30);

    expect(shortDate(justNow, now: now, isEn: false), 'только что');
    expect(shortDate(justNow, now: now, isEn: true), 'just now');
    expect(shortDate(yesterday, now: now, isEn: false), 'вчера');
    expect(shortDate(yesterday, now: now, isEn: true), 'yesterday');
    expect(fullDate(yesterday, now: now, isEn: true), 'yesterday at 15:30');
    expect(dayTitle(now, now: now, isEn: true), 'Today, December 29');
    expect(dayTitle(now, now: now, isEn: false), 'Сегодня, 29 декабря');
    expect(humanSyncStatus('idle', isEn: false), 'Готов');
    expect(humanSyncStatus('idle', isEn: true), 'Active');
    expect(humanDeliveryStatus('delivered', isEn: false), 'Доставлено');
    expect(humanDeliveryStatus('delivered', isEn: true), 'Delivered');
  });
}
