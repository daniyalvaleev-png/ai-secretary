import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:secretary_app/entities/calendar_event/api/http_calendar_repository.dart';
import 'package:secretary_app/entities/calendar_event/calendar_event.dart';
import 'package:secretary_app/entities/email/api/http_email_repository.dart';
import 'package:secretary_app/entities/email/api/secure_local_drafts.dart';
import 'package:secretary_app/entities/email/email.dart';
import 'package:secretary_app/entities/mail_account/api/http_mail_account_repository.dart';
import 'package:secretary_app/entities/mail_account/mail_account.dart';
import 'package:secretary_app/entities/session/api/http_auth_repository.dart';
import 'package:secretary_app/entities/telegram/api/http_telegram_repository.dart';
import 'package:secretary_app/entities/user_settings/api/settings_patch_dto.dart';
import 'package:secretary_app/entities/user_settings/user_settings.dart';
import 'package:secretary_app/shared/api/api_client.dart';
import 'package:secretary_app/shared/api/api_exception.dart';
import 'package:secretary_app/shared/core/cancel_token.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fakes.dart';

/// Что именно уходит на сервер и как понимается его ответ.
void main() {
  late List<String> sent;
  late http.Response answer;
  late ApiClient api;

  http.Response json(Object? body, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), status);

  setUp(() {
    sent = [];
    answer = json(<String, dynamic>{});
    api = ApiClient(
      baseUrl: 'https://gw',
      httpClient: MockClient((request) async {
        final path = request.url.toString().substring('https://gw'.length);
        sent.add('${request.method} $path ${request.body}'.trim());
        return answer;
      }),
    )..token = 'tok';
  });

  test('ящик: пароль уходит, только если его ввели', () async {
    final accounts = HttpMailAccountRepository(api);
    answer = json({'id': 1});
    await accounts.update(1, anAccountDraft());
    final body = jsonDecode(sent.single.split(' ').skip(2).join(' ')) as Map;
    expect(body.keys, isNot(contains('imap_password')));
    expect(body.keys, isNot(contains('provider')));
    expect(body.keys, isNot(contains('folder')));

    await accounts.create(
      MailAccountDraft.fromForm(
        sender: 'me@mail.ru',
        displayName: '',
        imapHost: '',
        imapPort: '',
        imapPassword: 'секрет',
        clearImapPassword: true,
        smtpHost: '',
        smtpPort: '',
        smtpPassword: 'секрет',
        syncIntervalSeconds: 60,
        makeDefault: true,
      ),
    );
    final created = jsonDecode(sent.last.split(' ').skip(2).join(' ')) as Map;
    expect(created['provider'], 'imap');
    expect(created['imap_password'], 'секрет');
    expect(created['is_default'], isTrue);
    expect(created.keys, isNot(contains('clear_imap_password')));
  });

  test('ящик: удаление сохранённых паролей и команды', () async {
    final accounts = HttpMailAccountRepository(api);
    answer = json({'id': 1});
    await accounts.update(
      1,
      MailAccountDraft.fromForm(
        sender: 'me@mail.ru',
        displayName: '',
        imapHost: '',
        imapPort: '',
        clearImapPassword: true,
        smtpHost: '',
        smtpPort: '',
        clearSmtpPassword: true,
        syncIntervalSeconds: 60,
      ),
    );
    expect(sent.single, contains('"clear_imap_password":true'));
    expect(sent.single, contains('"clear_smtp_password":true'));
    sent.clear();
    await accounts.setEnabled(1, enabled: true);
    await accounts.setEnabled(1, enabled: false);
    await accounts.makeDefault(1);
    await accounts.archive(1);
    await accounts.purge(1);
    await accounts.requestSync(1);
    expect(sent, [
      'POST /api/accounts/1/enable',
      'POST /api/accounts/1/disable',
      'POST /api/accounts/1/default',
      'POST /api/accounts/1/archive',
      'POST /api/accounts/1/purge {"confirm":true}',
      'POST /api/accounts/1/sync',
    ]);
  });

  test('ящики: сервер отдаёт список или объект со списком', () async {
    final accounts = HttpMailAccountRepository(api);
    answer = json([
      {'id': 1},
    ]);
    expect(await accounts.list(), hasLength(1));
    answer = json({
      'accounts': [
        {'id': 1},
        {
          'id': 2,
          'sync': {'status': 'error'},
        },
      ],
    });
    final list = await accounts.list(includeArchived: true);
    expect(list.last.sync.status, 'error');
    answer = json(null);
    expect(await accounts.list(), isEmpty);
  });

  test('настройки: разделы без изменений не отправляются', () {
    expect(settingsPatchToJson(const SettingsPatch(language: 'en')), {
      'language': 'en',
    });
    expect(
      settingsPatchToJson(
        const SettingsPatch(
          displayName: 'Павел',
          themeMode: 'dark',
          timezone: 'UTC',
          onboardingCompleted: true,
          defaultSyncIntervalSeconds: 60,
          autoAnalyze: false,
          replyTone: 'formal',
          signature: '',
          autoSyncEnabled: true,
          extractMeetings: false,
          notificationsEnabled: true,
          urgentOnly: true,
          quietHoursEnabled: true,
          quietHoursStart: '22:00',
          quietHoursEnd: '08:00',
        ),
      ),
      {
        'timezone': 'UTC',
        'onboarding_completed': true,
        'profile': {'display_name': 'Павел'},
        'appearance': {'theme_mode': 'dark'},
        'sync': {'default_interval_seconds': 60},
        'ai': {'auto_analyze': false, 'reply_tone': 'formal', 'signature': ''},
        'automation': {'auto_sync_enabled': true, 'extract_meetings': false},
        'notifications': {
          'enabled': true,
          'urgent_only': true,
          'quiet_hours_enabled': true,
          'quiet_hours_start': '22:00',
          'quiet_hours_end': '08:00',
        },
      },
    );
  });

  test('письма: поиск кодируется, номер ящика необязателен', () async {
    final emails = HttpEmailRepository(api);
    answer = json({'items': <Object>[]});
    await emails.page(
      const EmailQuery(
        category: MailCategory.sent,
        accountId: 3,
        text: 'план & бюджет',
        cursor: 'c=1',
      ),
    );
    final uri = Uri.parse(sent.single.split(' ')[1]);
    expect(uri.queryParameters, {
      'limit': '40',
      'category': 'sent',
      'q': 'план & бюджет',
      'account_id': '3',
      'cursor': 'c=1',
      'envelope': '1',
    });
  });

  test(
    'письма: старый сервер отдаёт список, а страницы — в заголовках',
    () async {
      answer = http.Response(
        '[{"uid":1}]',
        200,
        headers: {'x-next-cursor': 'c1', 'x-has-more': '1'},
      );
      final batch = await HttpEmailRepository(api).page(const EmailQuery());
      expect(batch.items.single.uid, 1);
      expect(batch.nextCursor, 'c1');
      expect(batch.hasMore, isTrue);
      expect(batch.totalMatching, 1);
      expect(batch.counts, isNull);
    },
  );

  test('письма: действия и сверка', () async {
    final emails = HttpEmailRepository(api);
    answer = json({
      'message': {'uid': 7},
    });
    for (final action in EmailAction.values) {
      expect((await emails.act(7, action)).uid, 7);
    }
    answer = json({'uid': 7});
    await emails.resolveSend(7, SendResolution.sent, revision: 2);
    await emails.resolveSend(7, SendResolution.notSent, revision: 2);
    answer = json({
      'resolved': true,
      'message': {'uid': 7},
    });
    final checked = await emails.checkMeeting(
      7,
      MeetingCheck.verify,
      revision: 2,
    );
    expect(checked.message!.uid, 7);
    await emails.checkMeeting(7, MeetingCheck.confirmAbsent, revision: 2);
    final found = await emails.checkSentFolder(7, revision: 2);
    expect(found.resolved, isTrue);
    expect(sent, [
      'POST /api/emails/7/confirm',
      'POST /api/emails/7/reject',
      'POST /api/emails/7/skip',
      'POST /api/emails/7/redraft',
      'POST /api/emails/7/not_spam',
      'POST /api/emails/7/calendar',
      'POST /api/emails/7/reconcile {"resolution":"sent","expected_revision":2}',
      'POST /api/emails/7/reconcile {"resolution":"draft_ready","expected_revision":2}',
      'POST /api/emails/7/calendar/reconcile {"action":"verify","apply":true,"expected_revision":2}',
      'POST /api/emails/7/calendar/reconcile {"action":"confirm_absent","apply":false,"expected_revision":2}',
      'POST /api/emails/7/reconcile {"action":"check_sent","apply":false,"expected_revision":2}',
    ]);
  });

  test('чего старый сервер не умеет, того просто нет', () async {
    answer = json({'error': 'нет'}, 404);
    expect(await HttpEmailRepository(api).counts(accountId: 2), isNull);
    expect(await HttpCalendarRepository(api).unknownOperations(), isEmpty);
    expect(await HttpTelegramRepository(api).status(), isNull);
    answer = json({'error': 'сломалось'}, 500);
    for (final request in [
      () => HttpEmailRepository(api).counts(),
      () => HttpCalendarRepository(api).unknownOperations(),
      () => HttpTelegramRepository(api).status(),
    ]) {
      await expectLater(
        request(),
        throwsA(
          isA<ApiException>().having((e) => e.isServerError, '5xx', true),
        ),
      );
    }
  });

  test('вложение: заблокированное не запрашивается', () async {
    final blocked = EmailAttachment(
      id: 1,
      filename: 'virus.exe',
      contentType: '',
      sizeBytes: 1,
      blockedReason: 'исполняемый файл',
      downloadable: true,
    );
    await expectLater(
      HttpEmailRepository(api).downloadAttachment(7, blocked),
      throwsA(isA<ApiException>()),
    );
    expect(sent, isEmpty);
  });

  test('вложение: ошибка сервера и чужой тип не сохраняются', () async {
    final file = EmailAttachment(
      id: 1,
      filename: 'a.pdf',
      contentType: '',
      sizeBytes: 2,
      downloadable: true,
    );
    final emails = HttpEmailRepository(api);
    answer = json({'error': 'нет файла'}, 404);
    await expectLater(
      emails.downloadAttachment(7, file),
      throwsA(
        isA<ApiException>().having((e) => e.message, 'текст', 'нет файла'),
      ),
    );
    answer = json({});
    await expectLater(
      emails.downloadAttachment(7, file),
      throwsA(isA<ApiException>()),
    );
  });

  test('календарь: правка, удаление и сверка', () async {
    final calendar = HttpCalendarRepository(api);
    answer = json({
      'event': {'id': 'a/b', 'title': 'Обед'},
    });
    const draft = CalendarEventDraft(
      title: 'Обед',
      start: 's',
      end: 'e',
      allowConflicts: true,
    );
    final saved = await calendar.update('a/b', draft, expectedRevision: 2);
    expect(saved.title, 'Обед');
    answer = json({'id': 'x', 'title': 'Ужин'});
    expect((await calendar.create(draft, timezone: '')).title, 'Ужин');
    await calendar.delete('a/b');
    await calendar.events(from: '2026-11-16', to: '2026-11-17');
    await calendar.conflicts(start: 's', end: 'e');
    answer = json({'resolved': true});
    final operation = CalendarUnknownOp(id: 4, operation: 'create');
    for (final check in OperationCheck.values) {
      expect(await calendar.checkOperation(operation, check), isTrue);
    }
    expect(sent, [
      'PATCH /api/calendar/events/a%2Fb {"title":"Обед","start":"s","end":"e","description":"","expected_revision":2,"allow_conflicts":true}',
      'POST /api/calendar/events {"title":"Обед","start":"s","end":"e","allow_conflicts":true}',
      'DELETE /api/calendar/events/a%2Fb',
      'GET /api/calendar?from=2026-11-16&to=2026-11-17',
      'POST /api/calendar/conflicts {"start":"s","end":"e"}',
      'POST /api/calendar/operations/4/reconcile {"action":"verify","apply":true,"expected_revision":1}',
      'POST /api/calendar/operations/4/reconcile {"action":"confirm_applied","apply":false,"expected_revision":1}',
      'POST /api/calendar/operations/4/reconcile {"action":"confirm_not_applied","apply":false,"expected_revision":1}',
    ]);
  });

  test('непонятный ответ не выдаётся за успех', () async {
    answer = http.Response('<html>', 200);
    await expectLater(
      HttpEmailRepository(api).get(7),
      throwsA(
        isA<ApiException>().having(
          (e) => e.kind,
          'вид',
          ApiErrorKind.invalidResponse,
        ),
      ),
    );
    answer = http.Response('<html>', 502);
    await expectLater(
      HttpEmailRepository(api).get(7),
      throwsA(isA<ApiException>().having((e) => '$e', 'текст', 'Ошибка 502')),
    );
  });

  test('отменённый запрос завершается сразу', () async {
    final cancel = CancelToken()..cancel();
    expect(cancel.isCancelled, isTrue);
    cancel.cancel();
    await expectLater(
      api.send('GET', '/api/events', cancelToken: cancel),
      throwsA(
        isA<ApiException>().having((e) => e.isTransientNetwork, 'сеть', true),
      ),
    );
  });

  test('адрес сервера приводится к одному виду', () {
    expect(ApiClient.normalizeUrl(' gw.ru/// '), 'http://gw.ru');
    expect(ApiClient.normalizeUrl('https://gw.ru'), 'https://gw.ru');
    expect(ApiClient.normalizeUrl(''), '');
  });

  group('сессия', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
    });

    test('пустой адрес сервера текущий не меняет', () {
      final auth = HttpAuthRepository(api)..useServer(' ');
      expect(auth.serverAddress, 'https://gw');
      auth.useServer('new.ru');
      expect(auth.serverAddress, 'http://new.ru');
      expect(auth.sessionBelongsToServer, isFalse);
    });

    test('без токена запоминать нечего', () async {
      api.token = null;
      await HttpAuthRepository(api).remember();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('server_url'), isNull);
    });

    test('сервер без идентичности экземпляра не принимается', () async {
      answer = json({'login': 'daniyal'});
      await expectLater(
        HttpAuthRepository(api).identify(),
        throwsA(isA<ApiException>()),
      );
    });

    test('выход из уже отозванной сессии — тоже выход', () async {
      answer = json({'error': 'нужно войти'}, 401);
      await HttpAuthRepository(api).signOut();
      expect(api.token, isNull);
    });

    test('выход везде забывает токен', () async {
      await HttpAuthRepository(api).signOutEverywhere();
      expect(api.token, isNull);
      expect(sent, ['POST /api/logout-all']);
    });

    test('новый пароль выдаёт новый токен и запоминает его', () async {
      answer = json({'token': 'new'});
      final auth = HttpAuthRepository(api);
      await auth.changePassword(current: 'a', next: 'b');
      expect(api.token, 'new');
      const vault = FlutterSecureStorage();
      expect(await vault.read(key: 'session_token'), 'new');
    });
  });

  test('черновик старой версии переезжает к новому владельцу', () async {
    FlutterSecureStorage.setMockInitialValues({
      'legacy|local_draft|https://gw|daniyal|7': jsonEncode('старый текст'),
    });
    final drafts = SecureLocalDrafts(
      scope: 'экземпляр|1',
      serverAddress: 'https://gw',
      login: 'daniyal',
    );
    expect(await drafts.readLegacy(7, accountId: 1), 'старый текст');
    await drafts.adoptLegacy(7, 'старый текст', accountId: 1);
    expect(await drafts.readLegacy(7, accountId: 1), isNull);
    expect((await drafts.read(7, accountId: 1))!.text, 'старый текст');
    expect(await drafts.read(7, accountId: 2), isNull);
  });
}
