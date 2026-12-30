import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secretary_app/app/app.dart';
import 'package:secretary_app/shared/api/api_client.dart';
import 'package:secretary_app/shared/storage/client_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _V060TelegramGateway {
  _V060TelegramGateway({this.tgConfigured = true});

  bool tgConfigured;
  bool tgLinked = false;
  int linkCalls = 0;
  int unlinkCalls = 0;

  http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  MockClient get client => MockClient((req) async {
    final p = req.url.path;
    final m = req.method;
    if (p == '/api/me' && m == 'GET') {
      return _json({
        'login': 'alice',
        'owner_id': 1,
        'instance_id': 'inst-v060',
      });
    }
    if (p == '/api/settings' && m == 'GET') {
      return _json({
        'version': 2,
        'profile': {'display_name': 'Alice'},
        'appearance': {'theme_mode': 'system'},
        'onboarding_completed': true,
        'language': 'ru',
        'timezone': 'Europe/Moscow',
        'sync': {'default_interval_seconds': 120},
        'notifications': {
          'enabled': true,
          'urgent_only': false,
          'quiet_hours_enabled': false,
          'quiet_hours_start': '22:00',
          'quiet_hours_end': '08:00',
        },
        'ai': {'auto_analyze': true, 'reply_tone': 'neutral', 'signature': ''},
        'automation': {
          'auto_sync_enabled': true,
          'extract_meetings': true,
          'require_send_confirmation': true,
        },
        'channels': {},
      });
    }
    if (p == '/api/accounts' && m == 'GET') {
      return _json({'accounts': []});
    }
    if (p == '/api/emails' && m == 'GET') {
      return _json({
        'items': [],
        'next_cursor': '',
        'has_more': false,
        'total_matching': 0,
        'counts': {'total': 0, 'waiting': 0, 'drafts': 0, 'urgent': 0},
      });
    }
    if (p == '/api/emails/counts' && m == 'GET') {
      return _json({'total': 0, 'waiting': 0, 'drafts': 0, 'urgent': 0});
    }
    if (p == '/api/events' && m == 'GET') {
      return _json({'events': [], 'last_id': 0, 'durable': true});
    }
    if (p == '/api/sessions' && m == 'GET') {
      return _json({'sessions': []});
    }
    if (p == '/api/backup/status' && m == 'GET') {
      return _json({'version': '0.6.0', 'schema_version': 12});
    }
    if (p == '/api/status' && m == 'GET') {
      return _json({
        'core': 'ok',
        'sqlite': 'ok',
        'telegram': tgConfigured ? 'ok' : 'disabled',
      });
    }
    if (p == '/api/telegram/status' && m == 'GET') {
      return _json({
        'configured': tgConfigured,
        'service_status': tgConfigured ? 'ok' : 'disabled',
        'bot_username': tgConfigured ? 'ai_secretary_demo_bot' : '',
        'linked': tgLinked,
        'relink_required': false,
      });
    }
    if (p == '/api/telegram/link-token' && m == 'POST') {
      linkCalls++;
      return _json({
        'code': 'ONE_TIME_CODE_XYZ_123456',
        'deep_link':
            'https://t.me/ai_secretary_demo_bot?start=ONE_TIME_CODE_XYZ_123456',
        'bot_username': 'ai_secretary_demo_bot',
        'ttl_seconds': 600,
      }, 201);
    }
    if (p == '/api/telegram/unlink' && m == 'POST') {
      unlinkCalls++;
      tgLinked = false;
      return _json({'unlinked': true});
    }
    return _json({'error': 'not found: $m $p'}, 404);
  });
}

void main() {
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await ClientStorage.writeSession('tok-v060', server: 'https://gw');
  });

  testWidgets(
    'Telegram settings: generate one-time link, show linked state, and unlink',
    (tester) async {
      final gw = _V060TelegramGateway(tgConfigured: true);
      await tester.pumpWidget(
        SecretaryApp(
          api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
        ),
      );
      await tester.pumpAndSettle();

      // Open Settings tab.
      await tester.tap(find.byIcon(Icons.settings_outlined).first);
      await tester.pumpAndSettle();

      final list = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Подключить Telegram'),
        300,
        scrollable: list,
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('@ai_secretary_demo_bot'), findsOneWidget);
      expect(find.text('Подключить Telegram'), findsOneWidget);

      // Tap Connect -> generates one-time deep link and displays it.
      await tester.tap(find.text('Подключить Telegram'));
      await tester.pumpAndSettle();
      expect(gw.linkCalls, 1);
      expect(
        find.textContaining(
          'https://t.me/ai_secretary_demo_bot?start=ONE_TIME_CODE_XYZ_123456',
        ),
        findsOneWidget,
      );

      // Simulate user completing /start in Telegram, then refresh status.
      gw.tgLinked = true;
      await tester.tap(find.text('Обновить статус'));
      await tester.pumpAndSettle();
      expect(find.text('Подключён'), findsOneWidget);
      expect(find.text('Отключить'), findsOneWidget);

      // Unlink with confirmation dialog.
      await tester.tap(find.text('Отключить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отключить').last);
      await tester.pumpAndSettle();
      expect(gw.unlinkCalls, 1);
      expect(find.text('Не подключён'), findsOneWidget);
    },
  );

  testWidgets('Flutter works cleanly when Telegram microservice is disabled', (
    tester,
  ) async {
    final gw = _V060TelegramGateway(tgConfigured: false);
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.settings_outlined).first);
    await tester.pumpAndSettle();

    final list = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Сервис: отключён'),
      300,
      scrollable: list,
    );
    await tester.pumpAndSettle();
    expect(find.text('Сервис: отключён'), findsOneWidget);
    expect(find.text('Подключить Telegram'), findsNothing);
  });
}
