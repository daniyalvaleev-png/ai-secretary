import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secretary_app/app/app.dart';
import 'package:secretary_app/entities/app_event/api/http_event_feed.dart';
import 'package:secretary_app/entities/app_event/api/prefs_event_cursor_store.dart';
import 'package:secretary_app/entities/app_event/app_event.dart';
import 'package:secretary_app/entities/email/email.dart';
import 'package:secretary_app/entities/session/api/http_auth_repository.dart';
import 'package:secretary_app/shared/api/api_client.dart';
import 'package:secretary_app/shared/api/api_exception.dart';
import 'package:secretary_app/shared/i18n/dates.dart';
import 'package:shared_preferences/shared_preferences.dart';

LiveUpdates liveFor(ApiClient api) => LiveUpdates(
  HttpEventFeed(api),
  cursors: PrefsEventCursorStore(scope: api.storageScope, login: 'alice'),
);

/// Поддельный шлюз: хранит письма в памяти и отвечает так же, как настоящий
class FakeGateway {
  final requests = <String>[];
  final hosts = <String>[];
  final sendTokens = <String>[];
  bool failSend = false;
  bool staleSendToken = false;
  bool coreUnavailable = false;
  bool failLogout = false;
  bool failCalendar = false;
  bool loggedOutOnServer = false;
  final calendarEvents = <Map<String, dynamic>>[];

  // Лента событий: запрос «что нового?» висит, пока тест не вызовет push — как настоящий long polling
  final _events = <Map<String, dynamic>>[];
  int _lastEventId = 0;
  Completer<void>? _eventWaiter;

  void push(Map<String, dynamic> event) {
    _events.add({...event, 'id': ++_lastEventId});
    _eventWaiter?.complete();
    _eventWaiter = null;
  }

  final emails = <int, Map<String, dynamic>>{
    7: {
      'uid': 7,
      'id': 7,
      'account_id': 11,
      'revision': 1,
      'from': 'friend@mail.ru',
      'subject': 'Кино',
      'body': 'го завтра в кино в 15:00?',
      'received_at': '2026-11-16T10:00:00+03:00',
      'urgency': 'высокая',
      'suggested_action': 'Подтвердить встречу',
      'status': 'pending',
      'draft': '',
      'suspicious': false,
      'suspicion_reason': '',
      'meeting_title': '',
      'meeting_start': '',
      'meeting_end': '',
      'calendar_note': '',
      'calendar_event_id': '',
    },
    8: {
      'uid': 8,
      'from': 'winner@prize.ru',
      'subject': 'Вы выиграли!',
      'body': 'введите данные карты',
      'urgency': 'низкая',
      'status': 'sent',
      'suspicious': true,
      'suspicion_reason': 'обещают деньги ни за что',
    },
  };

  http.Response _json(Object body, [int code = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    code,
    headers: {'content-type': 'application/json'},
  );

  late final client = MockClient((req) async {
    final path = req.url.path;
    requests.add('${req.method} $path');
    hosts.add('${req.url.host}:${req.url.port}');

    if (coreUnavailable) {
      throw http.ClientException('Connection refused');
    }

    if (path == '/api/login') {
      final b = jsonDecode(req.body);
      return b['password'] == 'secret-password'
          ? _json({'token': 'tok', 'login': 'daniyal', 'expires_at': ''})
          : _json({'error': 'неверный логин или пароль'}, 401);
    }
    if (req.headers['Authorization'] != 'Bearer tok' || loggedOutOnServer) {
      return _json({'error': 'нужно войти'}, 401);
    }
    if (path == '/api/logout') {
      if (failLogout) {
        return _json({'error': 'не удалось завершить сессию'}, 500);
      }
      loggedOutOnServer = true;
      return http.Response('', 204);
    }
    if (path == '/api/settings') {
      return http.Response(jsonEncode({'onboarding_completed': true}), 200);
    }
    if (path == '/api/me') {
      return _json({
        'login': 'daniyal',
        'instance_id': 'fixture',
        'owner_id': 1,
      });
    }
    if (path == '/api/events') {
      final after = int.tryParse(req.url.queryParameters['after'] ?? '');
      if (after == null) return _json({'events': [], 'last_id': _lastEventId});
      if (!_events.any((e) => e['id'] > after)) {
        await (_eventWaiter ??= Completer<void>()).future;
      }
      return _json({
        'events': _events.where((e) => e['id'] > after).toList(),
        'last_id': _lastEventId,
      });
    }
    if (path == '/api/calendar') return _json({'events': calendarEvents});
    if (path == '/api/emails') return _json(emails.values.toList());

    final m = RegExp(r'^/api/emails/(\d+)(?:/(\w+))?$').firstMatch(path);
    if (m != null) {
      final e = emails[int.parse(m[1]!)]!;
      switch (m[2]) {
        case null:
          // Отправка «упала» в фоне: письмо вернулось к готовому черновику
          if (e['status'] == 'sending') e['status'] = 'draft_ready';
          // Агент «думает»: при первом чтении после confirm черновик уже готов
          if (e['status'] == 'drafting') {
            e['status'] = 'draft_ready';
            e['draft'] = 'Привет! Давай, в 15:00 норм.';
            e['calendar_note'] = 'Календарь: во вторник в 15:00 — СВОБОДНО.';
          }
        case 'confirm':
          if (e['status'] != 'pending') {
            return _json({
              'error': 'сейчас нельзя',
              'status': e['status'],
            }, 409);
          }
          e['status'] = 'drafting';
        case 'draft':
          final input = jsonDecode(req.body) as Map<String, dynamic>;
          if (input['expected_revision'] != null &&
              input['expected_revision'] != e['revision']) {
            return _json({'error': 'Черновик изменился'}, 409);
          }
          e['draft'] = input['draft'];
          e['revision'] = ((e['revision'] as int?) ?? 1) + 1;
        case 'preview':
          final rev = (e['revision'] as int?) ?? 1;
          final token = 'tok-${e['uid']}-r$rev';
          return _json({
            'message_id': e['uid'],
            'account_id': e['account_id'] ?? 11,
            'revision': rev,
            'from': 'owner@example.invalid',
            'to': e['from'],
            'subject': 'Re: ${e['subject']}',
            'draft': e['draft'],
            'preview_token': token,
          });
        case 'send':
          final body = req.body.isEmpty
              ? <String, dynamic>{}
              : jsonDecode(req.body) as Map<String, dynamic>;
          final got = body['preview_token'] as String? ?? '';
          final expected = 'tok-${e['uid']}-r${(e['revision'] as int?) ?? 1}';
          sendTokens.add(got);
          if (staleSendToken || got != expected) {
            return _json({
              'error': 'письмо или черновик изменились, обновите предпросмотр',
            }, 409);
          }
          e['status'] = failSend ? 'sending' : 'sent';
        case 'not_spam':
          e['status'] = 'pending';
        case 'calendar':
          if (failCalendar) {
            return _json({
              'error': 'конфликт времени с существующими событиями календаря',
              'code': 'calendar_conflict',
            }, 409);
          }
          e['calendar_event_id'] = 'cal-evt-1';
      }
      return _json(e, m[2] == null || m[2] == 'draft' ? 200 : 202);
    }
    return _json({'error': 'нет такого'}, 404);
  });
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('вход → список → письмо → черновик → правка → отправка', (
    tester,
  ) async {
    final gw = FakeGateway();
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    // Неверный пароль — текст ошибки от сервера
    await tester.enterText(find.widgetWithText(TextField, 'Логин'), 'daniyal');
    await tester.enterText(find.widgetWithText(TextField, 'Пароль'), 'wrong');
    await tester.tap(find.text('Войти'));
    await tester.pumpAndSettle();
    expect(find.text('неверный логин или пароль'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Пароль'),
      'secret-password',
    );
    await tester.tap(find.text('Войти'));
    await tester.pumpAndSettle();

    // Токен запомнился — после перезапуска входить заново не нужно
    expect(
      await const FlutterSecureStorage().read(key: 'session_token'),
      'tok',
    );

    // «Ждут решения»: только «Кино», мошенническое письмо уже отправлено и скрыто
    expect(find.text('Кино'), findsOneWidget);
    expect(find.text('Вы выиграли!'), findsNothing);
    await tester.tap(find.text('Все'));
    await tester.pumpAndSettle();
    expect(find.text('Вы выиграли!'), findsOneWidget);
    await tester.tap(find.textContaining('Ждут решения'));
    await tester.pumpAndSettle();

    // Письмо → Подтвердить → экран сам дождался черновика
    await tester.tap(find.text('Кино'));
    await tester.pumpAndSettle();
    expect(find.text('го завтра в кино в 15:00?'), findsOneWidget);
    await tester.tap(find.text('Подтвердить'));
    await tester.pump();
    expect(find.text('Пишу черновик…'), findsWidgets);
    await tester.pump(
      const Duration(seconds: 3),
    ); // экран перечитывает письмо раз в 2 секунды
    await tester.pumpAndSettle();
    expect(find.text('Привет! Давай, в 15:00 норм.'), findsOneWidget);
    expect(find.textContaining('СВОБОДНО'), findsOneWidget);

    // Правим черновик и отправляем — с подтверждением, где видно, что и кому уйдёт
    await tester.enterText(
      find.widgetWithText(TextField, 'Привет! Давай, в 15:00 норм.'),
      'Привет! Давай в 15:30.',
    );
    await tester.pump();
    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();
    expect(find.text('Отправить ответ?'), findsOneWidget);
    expect(find.textContaining('Кому: friend@mail.ru'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Отправить').last);
    await tester.pumpAndSettle();

    expect(
      gw.emails[7]!['draft'],
      'Привет! Давай в 15:30.',
      reason: 'сначала сохраняется правка',
    );
    expect(find.textContaining('От: owner@example.invalid'), findsNothing);
    expect(
      gw.requests.indexOf('POST /api/emails/7/draft') <
          gw.requests.indexOf('GET /api/emails/7/preview'),
      isTrue,
    );
    expect(
      gw.requests.indexOf('GET /api/emails/7/preview') <
          gw.requests.indexOf('POST /api/emails/7/send'),
      isTrue,
    );
    expect(gw.sendTokens, ['tok-7-r2']);
    expect(find.text('Отправлено'), findsOneWidget);
  });

  testWidgets('отправка упала — приложение об этом говорит', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok'});
    final gw = FakeGateway()..failSend = true;
    gw.emails[7]!
      ..['status'] = 'draft_ready'
      ..['draft'] = 'Давай в 15:00';
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Кино'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Отправить').last);
    await tester.pump();
    expect(find.text('Отправляю…'), findsWidgets);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(
      find.text('Не удалось отправить — попробуй ещё раз'),
      findsOneWidget,
    );
    expect(find.text('Черновик готов'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5)); // дать тосту закрыться
  });

  testWidgets('подозрительное письмо: главная кнопка — «Отклонить»', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok'});
    final gw = FakeGateway();
    gw.emails[8]!['status'] = 'pending';
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Вы выиграли!'));
    await tester.pumpAndSettle();
    expect(find.text('Похоже на мошенничество'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Отклонить'), findsOneWidget);
    expect(find.text('Подтвердить'), findsNothing);
  });

  testWidgets('адрес сервера с экрана входа запоминается', (tester) async {
    final gw = FakeGateway();
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Сервер:'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Адрес сервера'),
      'https://192.168.0.10:8080/',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Логин'), 'daniyal');
    await tester.enterText(
      find.widgetWithText(TextField, 'Пароль'),
      'secret-password',
    );
    await tester.tap(find.text('Войти'));
    await tester.pumpAndSettle();

    expect(gw.hosts.first, '192.168.0.10:8080');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('server_url'), 'https://192.168.0.10:8080');
    expect(find.text('Входящие'), findsOneWidget);
  });

  testWidgets('новое письмо появляется сразу, с плашкой «Открыть»', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok'});
    final gw = FakeGateway();
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Срочно: созвон'), findsNothing);

    // Шлюз разобрал новое письмо и сообщил в ленту
    gw.emails[9] = {
      'uid': 9,
      'from': 'boss@work.ru',
      'subject': 'Срочно: созвон',
      'body': 'Созвон через 10 минут',
      'urgency': 'высокая',
      'status': 'pending',
    };
    gw.push({
      'type': 'new_email',
      'uid': 9,
      'from': 'boss@work.ru',
      'subject': 'Срочно: созвон',
      'status': 'pending',
      'text': '⚡ Срочное письмо',
      'important': true,
    });
    await tester.pump(); // ответ ленты
    await tester.pump(const Duration(milliseconds: 400)); // перечитали список
    await tester.pump(const Duration(milliseconds: 500)); // выехала плашка

    expect(find.text('Срочно: созвон'), findsOneWidget);
    expect(find.textContaining('⚡ Срочное письмо'), findsOneWidget);

    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    expect(find.text('Созвон через 10 минут'), findsOneWidget);
  });

  test('даты по-русски', () {
    final now = DateTime(2026, 11, 18, 15, 0);
    expect(shortDate(DateTime(2026, 11, 18, 14, 55), now: now), '5 мин');
    expect(shortDate(DateTime(2026, 11, 18, 9, 5), now: now), '09:05');
    expect(shortDate(DateTime(2026, 11, 17, 23, 0), now: now), 'вчера');
    expect(shortDate(DateTime(2026, 3, 8, 12, 0), now: now), '8 марта');
    expect(
      fullDate(DateTime(2026, 11, 2, 9, 30), now: now),
      '2 ноября в 09:30',
    );
    expect(dayTitle(DateTime(2026, 11, 19), now: now), 'Завтра, 19 ноября');
    expect(dayTitle(DateTime(2026, 11, 20), now: now), 'Пятница, 20 ноября');
    expect(senderName('"Иван Петров" <ivan@mail.ru>'), 'Иван Петров');
    expect(senderName('friend@mail.ru'), 'friend');
  });

  testWidgets('спам: видно причину, «Не спам» возвращает письмо', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok'});
    final gw = FakeGateway();
    gw.emails[10] = {
      'uid': 10,
      'from': 'bomber@evil.ru',
      'subject': 'Письмо №42',
      'body': 'текст',
      'urgency': 'низкая',
      'status': 'spam',
      'suspicious': true,
      'suspicion_reason': 'похоже на бомбер: 42 письма за час с одного адреса',
    };
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    // Спам не висит в «Ждут решения» — только во «Все»
    expect(find.text('Письмо №42'), findsNothing);
    await tester.tap(find.text('Все'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Письмо №42'));
    await tester.pumpAndSettle();

    expect(find.text('Приглушено как спам'), findsOneWidget);
    expect(find.textContaining('бомбер'), findsOneWidget);
    await tester.tap(find.text('Не спам'));
    await tester.pumpAndSettle();

    expect(gw.requests, contains('POST /api/emails/10/not_spam'));
    expect(find.text('Ждёт решения'), findsOneWidget);
    // Осторожность остаётся: главная кнопка — «Отклонить»
    expect(find.widgetWithText(FilledButton, 'Отклонить'), findsOneWidget);
  });

  testWidgets('сессия протухла — назад на экран входа', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'old-token'});
    final gw = FakeGateway();
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Войти'), findsOneWidget);
    expect(
      await const FlutterSecureStorage().read(key: 'session_token'),
      isNull,
    );
  });

  testWidgets('предпросмотр показывает отправителя и передаёт preview_token', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok'});
    final gw = FakeGateway()..staleSendToken = true;
    gw.emails[7]!
      ..['status'] = 'draft_ready'
      ..['draft'] = 'Согласовано';
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Кино'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();

    expect(find.textContaining('От: owner@example.invalid'), findsOneWidget);
    expect(find.textContaining('Кому: friend@mail.ru'), findsOneWidget);
    expect(find.textContaining('Тема: Re: Кино'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Отправить').last);
    await tester.pumpAndSettle();

    expect(gw.sendTokens, ['tok-7-r1']);
    expect(
      find.text('письмо или черновик изменились, обновите предпросмотр'),
      findsOneWidget,
    );
    expect(gw.emails[7]!['status'], 'draft_ready');
    await tester.pump(const Duration(seconds: 5));
  });
  testWidgets('конфликт сохранения оставляет локальный черновик', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok'});
    final gw = FakeGateway();
    gw.emails[7]!
      ..['status'] = 'draft_ready'
      ..['draft'] = 'Исходный черновик';
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Кино'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Исходный черновик'),
      'Моя правка',
    );
    gw.emails[7]!
      ..['revision'] = 2
      ..['draft'] = 'Правка второго клиента';
    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Моя правка'), findsOneWidget);
    expect(gw.emails[7]!['draft'], 'Правка второго клиента');
    expect(gw.requests, isNot(contains('GET /api/emails/7/preview')));
    expect(gw.sendTokens, isEmpty);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
    'временная недоступность Core сохраняет локальную сессию и восстанавливается',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({'session_token': 'tok'});
      final gw = FakeGateway()..coreUnavailable = true;
      final api = ApiClient(httpClient: gw.client, baseUrl: 'https://gw');
      await tester.pumpWidget(SecretaryApp(api: api));
      await tester.pumpAndSettle();

      // Сессия НЕ удалена из-за сетевого сбоя, показан экран недоступности
      expect(find.text('Сервер временно недоступен'), findsOneWidget);
      expect(find.text('Войти'), findsNothing);
      expect(
        await const FlutterSecureStorage().read(key: 'session_token'),
        'tok',
      );
      expect(api.token, 'tok');

      // Core вернулся — повторное подключение открывает входящие без повторного входа
      gw.coreUnavailable = false;
      await tester.tap(find.text('Повторить подключение'));
      await tester.pumpAndSettle();
      expect(find.text('Входящие'), findsOneWidget);
      expect(find.text('Кино'), findsOneWidget);
    },
  );

  testWidgets('ошибка серверного logout не удаляет сессию и не скрывает сбой', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok'});
    final gw = FakeGateway()..failLogout = true;
    final api = ApiClient(httpClient: gw.client, baseUrl: 'https://gw');
    await tester.pumpWidget(SecretaryApp(api: api));
    await tester.pumpAndSettle();

    // Нажимаем выход и подтверждаем
    await tester.tap(find.byIcon(Icons.logout));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Выйти'));
    await tester.pumpAndSettle();

    // Сервер вернул 500 — локальная сессия сохранена, показан диалог о неподтверждённом выходе
    expect(find.text('Выход не подтверждён сервером'), findsOneWidget);
    expect(find.textContaining('оставаться активной'), findsOneWidget);
    expect(
      await const FlutterSecureStorage().read(key: 'session_token'),
      'tok',
    );
    expect(api.token, 'tok');

    // Сервер починился — повторный выход подтверждён и очищает локальную сессию
    gw.failLogout = false;
    await tester.tap(find.widgetWithText(FilledButton, 'Повторить выход'));
    await tester.pumpAndSettle();
    expect(find.text('Войти'), findsOneWidget);
    expect(
      await const FlutterSecureStorage().read(key: 'session_token'),
      isNull,
    );
    expect(api.token, isNull);
    expect(gw.loggedOutOnServer, isTrue);
  });

  test(
    'таймаут HTTP-запроса классифицируется как временный сетевой сбой',
    () async {
      final stalled = MockClient((_) => Completer<http.Response>().future);
      final api = ApiClient(
        httpClient: stalled,
        baseUrl: 'https://gw',
        requestTimeout: const Duration(milliseconds: 50),
      )..token = 'tok';

      await expectLater(
        HttpAuthRepository(api).identify(),
        throwsA(
          isA<ApiException>()
              .having((e) => e.kind, 'kind', ApiErrorKind.timeout)
              .having((e) => e.isTransientNetwork, 'isTransientNetwork', isTrue)
              .having((e) => e.isUnauthorized, 'isUnauthorized', isFalse),
        ),
      );
      expect(api.token, 'tok');
    },
  );

  testWidgets('ошибка добавления в календарь не показывает ложный успех', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'tok'});
    final gw = FakeGateway()..failCalendar = true;
    gw.emails[7]!
      ..['status'] = 'draft_ready'
      ..['draft'] = 'Давай в 15:00'
      ..['meeting_title'] = 'Кино'
      ..['meeting_start'] = '2026-11-17 15:00'
      ..['meeting_end'] = '2026-11-17 16:00';
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(httpClient: gw.client, baseUrl: 'https://gw'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Кино'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('В календарь'));
    await tester.pumpAndSettle();

    expect(find.textContaining('конфликт времени'), findsOneWidget);
    expect(find.text('Добавлено в календарь'), findsNothing);
    expect(find.text('✅ Уже в календаре'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
    'экран календаря показывает ошибку обновления после загрузки и восстанавливается',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({'session_token': 'tok'});
      final gw = FakeGateway();
      gw.calendarEvents.add({
        'id': 'ev-1',
        'title': 'Созвон команды',
        'start': '2026-11-17 15:00',
        'end': '2026-11-17 16:00',
        'weekday': 'вторник',
      });
      final api = ApiClient(httpClient: gw.client, baseUrl: 'https://gw');
      await tester.pumpWidget(SecretaryApp(api: api));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.calendar_month_outlined));
      await tester.pumpAndSettle();
      expect(find.text('Созвон команды'), findsOneWidget);

      // Core временно недоступен при обновлении календаря:
      // ранее загруженные события сохраняются, а сверху появляется баннер ошибки.
      gw.coreUnavailable = true;
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pumpAndSettle();
      expect(find.text('Созвон команды'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off), findsOneWidget);
      expect(find.text('Повторить'), findsOneWidget);

      // Core вернулся — повторное обновление снимает баннер ошибки.
      gw.coreUnavailable = false;
      await tester.tap(find.text('Повторить'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.cloud_off), findsNothing);
      expect(find.text('Созвон команды'), findsOneWidget);
    },
  );

  testWidgets('просроченная сессия (401) при старте очищается ровно один раз', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'session_token': 'expired-tok'});
    final gw = FakeGateway();
    final api = ApiClient(httpClient: gw.client, baseUrl: 'https://gw');
    var unauthorizedCallbacks = 0;
    await tester.pumpWidget(SecretaryApp(api: api));
    final originalHandler = api.onUnauthorized;
    api.onUnauthorized = () {
      unauthorizedCallbacks++;
      originalHandler?.call();
    };
    await tester.pumpAndSettle();

    expect(find.text('Войти'), findsOneWidget);
    expect(
      await const FlutterSecureStorage().read(key: 'session_token'),
      isNull,
    );
    expect(api.token, isNull);
    expect(unauthorizedCallbacks, 0);
  });

  testWidgets(
    'переключение пользователей очищает письма и календарь предыдущего владельца',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      var activeUser = 'alice';
      final client = MockClient((req) async {
        final path = req.url.path;
        if (path == '/api/login') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          activeUser = body['login'] as String;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'token': 'tok-$activeUser',
                'login': activeUser,
                'expires_at': '',
              }),
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        final auth = req.headers['Authorization'] ?? '';
        if (path == '/api/logout') {
          return http.Response('', 204);
        }
        if (path == '/api/settings') {
          return http.Response(jsonEncode({'onboarding_completed': true}), 200);
        }
        if (path == '/api/me') {
          final user = auth.replaceFirst('Bearer tok-', '');
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'login': user,
                'instance_id': 'fixture',
                'owner_id': 1,
              }),
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (path == '/api/events') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'events': [], 'last_id': 0})),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (path == '/api/emails') {
          final isAlice = auth == 'Bearer tok-alice';
          final list = [
            {
              'uid': isAlice ? 101 : 202,
              'id': isAlice ? 101 : 202,
              'account_id': isAlice ? 1 : 2,
              'revision': 1,
              'from': isAlice ? 'a@example.invalid' : 'b@example.invalid',
              'subject': isAlice ? 'Секрет Алисы' : 'Секрет Боба',
              'body': isAlice ? 'Только для Алисы' : 'Только для Боба',
              'received_at': '2026-11-16T10:00:00+03:00',
              'urgency': 'высокая',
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
            },
          ];
          return http.Response.bytes(
            utf8.encode(jsonEncode(list)),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (path == '/api/calendar') {
          final isAlice = auth == 'Bearer tok-alice';
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'events': [
                  {
                    'id': isAlice ? 'ev-a' : 'ev-b',
                    'title': isAlice ? 'Встреча Алисы' : 'Встреча Боба',
                    'start': '2026-11-17 10:00',
                    'end': '2026-11-17 11:00',
                    'weekday': 'вторник',
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('', 404);
      });

      final api = ApiClient(httpClient: client, baseUrl: 'https://gw');
      await tester.pumpWidget(SecretaryApp(api: api));
      await tester.pumpAndSettle();

      // Вход как Alice -> видит только письмо Алисы
      await tester.enterText(find.byType(TextField).at(0), 'alice');
      await tester.enterText(find.byType(TextField).at(1), 'secret-password');
      await tester.tap(find.text('Войти'));
      await tester.pumpAndSettle();
      expect(find.text('Секрет Алисы'), findsOneWidget);
      expect(find.text('Секрет Боба'), findsNothing);

      // Выход Alice -> вход Bob -> видит только письмо и календарь Боба
      await tester.tap(find.byIcon(Icons.logout));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Выйти'));
      await tester.pumpAndSettle();
      expect(find.text('Войти'), findsOneWidget);

      await tester.enterText(find.byType(TextField).at(0), 'bob');
      await tester.enterText(find.byType(TextField).at(1), 'secret-password');
      await tester.tap(find.text('Войти'));
      await tester.pumpAndSettle();
      expect(find.text('Секрет Боба'), findsOneWidget);
      expect(find.text('Секрет Алисы'), findsNothing);

      await tester.tap(find.byIcon(Icons.calendar_month_outlined));
      await tester.pumpAndSettle();
      expect(find.text('Встреча Боба'), findsOneWidget);
      expect(find.text('Встреча Алисы'), findsNothing);
    },
  );
  test('durable cursor resumes per owner and acknowledges events', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'events_cursor|https://gw|alice': 1,
      'events_cursor|https://gw|bob': 99,
    });
    final cursors = <String?>[];
    final acks = <int>[];
    final acknowledged = Completer<void>();
    final mock = MockClient((req) async {
      if (req.url.path == '/api/events/ack') {
        acks.add(jsonDecode(req.body)['after'] as int);
        if (!acknowledged.isCompleted) acknowledged.complete();
        return http.Response('', 204);
      }
      final after = req.url.queryParameters['after'];
      cursors.add(after);
      final events = after == '1'
          ? [
              {'id': 2, 'uid': 7, 'type': 'message.received'},
              {'id': 3, 'uid': 7, 'type': 'message.draft_ready'},
            ]
          : [];
      return http.Response(
        jsonEncode({'events': events, 'last_id': 3, 'durable': true}),
        200,
      );
    });
    final api = ApiClient(httpClient: mock, baseUrl: 'https://gw');
    final live = liveFor(api);
    final seen = <int>[];
    final sub = live.stream.listen((e) => seen.add(e.id));
    live.start();
    try {
      await acknowledged.future.timeout(const Duration(seconds: 4));
      expect(cursors, contains('1'));
      expect(seen, [2, 3]);
      expect(acks, [3]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('events_cursor|https://gw|alice'), 3);
      expect(prefs.getInt('events_cursor|https://gw|bob'), 99);
    } finally {
      live.stop();
      await sub.cancel();
      live.dispose();
    }
  });

  test(
    'persisted pending ACK is flushed after transient failure and restart',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({
        'events_cursor|https://gw|alice': 1,
      });
      var failAck = true;
      final acks = <int>[];
      final firstAckAttempted = Completer<void>();
      final secondAckSucceeded = Completer<void>();
      final mock = MockClient((req) async {
        if (req.url.path == '/api/events/ack') {
          final after = jsonDecode(req.body)['after'] as int;
          if (failAck) {
            if (!firstAckAttempted.isCompleted) firstAckAttempted.complete();
            return http.Response(
              jsonEncode({'error': 'temporary outage'}),
              503,
            );
          }
          acks.add(after);
          if (!secondAckSucceeded.isCompleted) secondAckSucceeded.complete();
          return http.Response('', 204);
        }
        final after = req.url.queryParameters['after'];
        final events = after == '1'
            ? [
                {'id': 2, 'uid': 7, 'type': 'message.received'},
              ]
            : [];
        return http.Response(
          jsonEncode({'events': events, 'last_id': 2, 'durable': true}),
          200,
        );
      });

      // Session 1: receives event 2, ACK fails with 503, then client stops (simulated reload/restart).
      final api1 = ApiClient(httpClient: mock, baseUrl: 'https://gw');
      final live1 = liveFor(api1);
      final seen1 = <int>[];
      final sub1 = live1.stream.listen((e) => seen1.add(e.id));
      live1.start();
      try {
        await firstAckAttempted.future.timeout(const Duration(seconds: 4));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      } finally {
        live1.stop();
        await sub1.cancel();
        live1.dispose();
      }
      expect(seen1, [2]);
      final prefsAfterCrash = await SharedPreferences.getInstance();
      expect(prefsAfterCrash.getInt('events_cursor|https://gw|alice'), 2);
      expect(prefsAfterCrash.getInt('events_ack_pending|https://gw|alice'), 2);

      // Session 2: Core recovers, new LiveUpdates instance flushes persisted ACK without duplicating event 2.
      failAck = false;
      final api2 = ApiClient(httpClient: mock, baseUrl: 'https://gw');
      final live2 = liveFor(api2);
      final seen2 = <int>[];
      final sub2 = live2.stream.listen((e) => seen2.add(e.id));
      live2.start();
      try {
        await secondAckSucceeded.future.timeout(const Duration(seconds: 4));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(acks, [2]);
        expect(seen2, isEmpty);
        final prefsAfterAck = await SharedPreferences.getInstance();
        expect(
          prefsAfterAck.getInt('events_ack_pending|https://gw|alice'),
          isNull,
        );
      } finally {
        live2.stop();
        await sub2.cancel();
        live2.dispose();
      }
    },
  );
}
