import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secretary_app/app/app.dart';
import 'package:secretary_app/entities/email/api/email_dto.dart';
import 'package:secretary_app/entities/email/api/http_email_repository.dart';
import 'package:secretary_app/entities/email/email.dart';
import 'package:secretary_app/shared/api/api_client.dart';
import 'package:secretary_app/shared/api/api_exception.dart';
import 'package:secretary_app/shared/files/save_file_io.dart';
import 'package:secretary_app/shared/storage/client_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _V053Gateway {
  Completer<void>? delayedPage;
  bool calendarResolved = false;
  bool opResolved = false;
  int sentChecks = 0;
  final createdEvents = <Map<String, dynamic>>[];

  final page1Emails = <Map<String, dynamic>>[
    {
      'uid': 201,
      'id': 201,
      'account_id': 11,
      'revision': 2,
      'analysis_status': 'done',
      'from': 'vendor@example.invalid',
      'subject': 'Договор с вложениями',
      'body': 'Во вложении PDF и exe.',
      'received_at': '2026-12-24T10:00:00Z',
      'urgency': 'высокая',
      'suggested_action': 'Проверить документы',
      'status': 'send_unknown',
      'draft': 'Ответный черновик',
      'suspicious': false,
      'suspicion_reason': '',
      'meeting_title': 'Обсуждение договора',
      'meeting_start': '2026-12-25 14:00',
      'meeting_end': '2026-12-25 15:00',
      'calendar_note': '',
      'calendar_event_id': '',
      'calendar_status': 'unknown',
      'is_unread': true,
      'attachment_count': 2,
      'attachments': [
        {
          'id': 1,
          'filename': 'contract.pdf',
          'content_type': 'application/pdf',
          'size_bytes': 2048,
          'sha256': 'abc123',
          'disposition': 'attachment',
          'blocked_reason': '',
          'downloadable': true,
        },
        {
          'id': 2,
          'filename': 'macro.exe',
          'content_type': 'application/x-msdownload',
          'size_bytes': 512,
          'disposition': 'attachment',
          'blocked_reason': 'blocked_file_type',
          'downloadable': false,
        },
      ],
      'auth_results': {
        'trusted': true,
        'source': 'trusted_header',
        'authserv_id': 'mx.yandex.ru',
        'spf': 'pass',
        'dkim': 'pass',
        'dmarc': 'pass',
        'cryptographically_verified': false,
      },
    },
  ];

  final page2Emails = <Map<String, dynamic>>[
    {
      'uid': 202,
      'id': 202,
      'account_id': 11,
      'revision': 1,
      'analysis_status': 'done',
      'from': 'page2@example.invalid',
      'subject': 'Письмо со второй страницы',
      'body': 'Текст второй страницы',
      'received_at': '2026-12-23T10:00:00Z',
      'urgency': 'обычная',
      'suggested_action': '',
      'status': 'pending',
      'draft': '',
      'suspicious': false,
      'suspicion_reason': '',
      'meeting_title': '',
      'meeting_start': '',
      'meeting_end': '',
      'calendar_note': '',
      'calendar_event_id': '',
      'calendar_status': '',
      'is_unread': false,
      'attachment_count': 0,
    },
  ];

  http.Response _json(
    Object body, [
    int code = 200,
    Map<String, String>? hdr,
  ]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    code,
    headers: {'content-type': 'application/json', ...?hdr},
  );

  late final client = MockClient((req) async {
    final p = req.url.path;
    final m = req.method;
    if (req.headers['Authorization'] != 'Bearer tok-v053') {
      return _json({'error': 'нужно войти'}, 401);
    }
    if (p == '/api/me') {
      return _json({
        'login': 'alice',
        'owner_id': 1,
        'instance_id': 'inst-v053',
      });
    }
    if (p == '/api/settings') {
      return _json({
        'version': 1,
        'profile': {'display_name': 'Alice'},
        'appearance': {'theme_mode': 'system'},
        'onboarding_completed': true,
        'language': 'ru',
        'timezone': 'Europe/Moscow',
        'sync': {'default_interval_seconds': 120},
        'notifications': {'enabled': true},
        'ai': {'auto_analyze': true, 'reply_tone': 'neutral', 'signature': ''},
        'automation': {
          'auto_sync_enabled': true,
          'extract_meetings': true,
          'require_send_confirmation': true,
        },
        'updated_at': '2026-12-24T10:00:00Z',
      });
    }
    if (p == '/api/accounts') return _json({'accounts': []});
    if (p == '/api/events') {
      return _json({'events': [], 'last_id': 0, 'durable': true});
    }
    if (p == '/api/jobs') {
      return _json({'jobs': [], 'counts': {}, 'retries': 0});
    }
    if (p == '/api/emails/counts') {
      return _json({
        'waiting': 2,
        'all': 2,
        'drafts': 0,
        'urgent': 1,
        'sent': 1,
        'spam': 0,
        'unread': 1,
        'send_unknown': 1,
        'calendar_unknown': calendarResolved ? 0 : 1,
      });
    }
    if (p == '/api/emails' && m == 'GET') {
      final cursor = req.url.queryParameters['cursor'] ?? '';
      if (cursor.isEmpty) {
        return _json(page1Emails, 200, {
          'x-has-more': '1',
          'x-next-cursor': '1766570400:201',
          'x-total-matching': '2',
        });
      }
      if (delayedPage != null) await delayedPage!.future;
      // Include overlapping item 201 to prove client deduplication works cleanly!
      return _json(
        [page1Emails.first, ...page2Emails],
        200,
        {'x-has-more': '0', 'x-total-matching': '2'},
      );
    }
    if (p == '/api/emails/201' && m == 'GET') {
      final copy = Map<String, dynamic>.from(page1Emails.first);
      if (calendarResolved) {
        copy['calendar_status'] = 'created';
        copy['calendar_event_id'] = 'ev-verified';
        copy['revision'] = 3;
      }
      return _json(copy);
    }
    if (p == '/api/emails/201/reconcile' && m == 'POST') {
      sentChecks++;
      return _json({
        'checked': true,
        'supported': true,
        'found': true,
        'resolved': false,
        'folder': 'Sent',
        'detail': 'Найдено в папке «Sent» (UID 77)',
        'message': page1Emails.first,
      });
    }
    if (p == '/api/emails/201/calendar/reconcile' && m == 'POST') {
      calendarResolved = true;
      final updated = Map<String, dynamic>.from(page1Emails.first)
        ..['calendar_status'] = 'created'
        ..['calendar_event_id'] = 'ev-verified'
        ..['revision'] = 3;
      return _json({
        'verified': true,
        'found': true,
        'resolved': true,
        'message': updated,
      });
    }
    if (p == '/api/calendar' && m == 'GET') {
      return _json({'events': createdEvents});
    }
    if (p == '/api/calendar/events' && m == 'POST') {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      final ev = {
        'id': 'ev-multi-1',
        'title': b['title'],
        'start': b['start'],
        'end': b['end'],
        'weekday': 'пятница',
        'description': b['description'] ?? '',
        'revision': 1,
      };
      createdEvents.add(ev);
      return _json({'event': ev}, 201);
    }
    if (p == '/api/calendar/operations/unknown' && m == 'GET') {
      return _json({
        'operations': opResolved
            ? []
            : [
                {
                  'id': 91,
                  'operation': 'delete',
                  'event_id': 'ev-old',
                  'title': 'Старая встреча',
                  'status': 'unknown',
                  'revision': 1,
                },
              ],
      });
    }
    if (p == '/api/calendar/operations/91/reconcile' && m == 'POST') {
      opResolved = true;
      return _json({
        'verified': true,
        'resolved': true,
        'decision': 'confirm_applied',
      });
    }
    return _json({'error': 'not found: $m $p'}, 404);
  });
}

void main() {
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await ClientStorage.writeSession('tok-v053', server: 'https://gw');
  });

  test(
    'attachment download checks session, hash and exclusive native save',
    () async {
      final api = ApiClient(
        baseUrl: 'https://gw',
        httpClient: MockClient((req) async {
          expect(req.url.path, '/api/emails/51/attachments/2');
          expect(req.headers['Authorization'], 'Bearer fixture');
          return http.Response.bytes(
            utf8.encode('abc'),
            200,
            headers: {'content-type': 'application/octet-stream'},
          );
        }),
      )..token = 'fixture';
      final att = EmailAttachment(
        id: 2,
        filename: 'file.txt',
        contentType: 'text/plain',
        sizeBytes: 3,
        sha256:
            'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        downloadable: true,
      );
      final bytes = await HttpEmailRepository(api).downloadAttachment(51, att);
      final directory = await Directory.systemTemp.createTemp('aisec-test-');
      addTearDown(() => directory.delete(recursive: true));
      final path = await saveInDirectory(directory, att.filename, bytes);
      expect(await File(path).readAsString(), 'abc');
      await expectLater(
        saveInDirectory(directory, att.filename, Uint8List(2)),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        saveInDirectory(directory, '../outside', bytes),
        throwsFormatException,
      );
      await expectLater(
        HttpEmailRepository(api).downloadAttachment(
          51,
          EmailAttachment(
            id: 2,
            filename: 'bad.txt',
            contentType: 'text/plain',
            sizeBytes: 3,
            downloadable: true,
          ),
        ),
        throwsA(isA<ApiException>()),
      );
      expect(await File(path).readAsString(), 'abc');
    },
  );

  testWidgets('stale page cannot repopulate a changed search', (tester) async {
    final gateway = _V053Gateway()..delayedPage = Completer<void>();
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gateway.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Загрузить ещё'));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'Договор');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    gateway.delayedPage!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Письмо со второй страницы'), findsNothing);
    expect(find.text('Договор с вложениями'), findsOneWidget);
    expect(find.text('Загрузить ещё'), findsOneWidget);
  });

  test('message ID takes precedence over colliding source UID', () {
    final gateway = _V053Gateway();
    final messages = [
      for (final id in [51, 52, 53])
        emailFromJson({
          ...gateway.page1Emails.first,
          'id': id,
          'uid': 7,
          'source_uid': 7,
          'account_id': id % 2,
          'uidvalidity': id,
        }),
    ];
    expect(messages.map((m) => m.uid), [51, 52, 53]);
  });

  testWidgets(
    'server pagination, server counts, deduplication, attachments, auth & reconcile UI',
    (tester) async {
      final gw = _V053Gateway();
      await tester.pumpWidget(
        SecretaryApp(
          api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
        ),
      );
      await tester.pumpAndSettle();

      // Server counts show on category chips and "Загрузить ещё" appears for cursor pagination.
      expect(find.text('Ждут решения (2)'), findsOneWidget);
      expect(find.text('Договор с вложениями'), findsOneWidget);
      expect(find.text('Загрузить ещё'), findsOneWidget);

      // Load page 2 -> deduplicates overlapping UID 201 and appends UID 202.
      await tester.tap(find.text('Загрузить ещё'));
      await tester.pumpAndSettle();
      expect(find.text('Договор с вложениями'), findsOneWidget);
      expect(find.text('Письмо со второй страницы'), findsOneWidget);

      // Open email 201 -> verify Sent check, attachments (safe + blocked), trusted auth header, and calendar unknown reconcile!
      await tester.tap(find.text('Договор с вложениями'));
      await tester.pumpAndSettle();

      final list = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;

      // Trigger Sent folder check (no auto-resend).
      await tester.scrollUntilVisible(
        find.text('Проверить «Отправленные»'),
        250,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Проверить «Отправленные»'));
      await tester.pumpAndSettle();
      expect(gw.sentChecks, 1);
      expect(find.textContaining('UID 77'), findsOneWidget);

      // Verify calendar_status='unknown' against Calendar MCP.
      await tester.scrollUntilVisible(
        find.text('Проверить в календаре'),
        250,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Проверить в календаре'));
      await tester.pumpAndSettle();
      expect(gw.calendarResolved, isTrue);

      // Scroll to attachments & trusted auth header card.
      await tester.scrollUntilVisible(
        find.text('Вложения (2)'),
        250,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      expect(find.text('Вложения (2)'), findsOneWidget);
      expect(find.text('contract.pdf'), findsOneWidget);
      expect(find.text('macro.exe'), findsOneWidget);
      expect(find.text('Заблокировано'), findsOneWidget);
      expect(find.byTooltip('Скачать вложение'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.textContaining('SPF: pass'),
        250,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('mx.yandex.ru'), findsOneWidget);
      expect(find.textContaining('SPF: pass'), findsOneWidget);
    },
  );

  testWidgets(
    'calendar screen creates multi-day event and reconciles unknown calendar op',
    (tester) async {
      final gw = _V053Gateway();
      await tester.pumpWidget(
        SecretaryApp(
          api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.calendar_month_outlined));
      await tester.pumpAndSettle();

      // Unknown standalone calendar op banner appears and reconciles.
      expect(
        find.textContaining('Неподтверждённые операции календаря'),
        findsOneWidget,
      );
      await tester.tap(find.text('Проверить'));
      await tester.pumpAndSettle();
      expect(gw.opResolved, isTrue);

      // Create a multi-day event with distinct Start Date and End Date.
      await tester.tap(find.text('Новое событие'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Название'),
        'Конференция 3 дня',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Дата начала'),
        '2026-12-25',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Дата окончания'),
        '2026-12-27',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Сохранить'));
      await tester.pumpAndSettle();

      expect(find.text('Конференция 3 дня'), findsOneWidget);
      expect(find.text('2026-12-25 → 2026-12-27'), findsOneWidget);
    },
  );
}
