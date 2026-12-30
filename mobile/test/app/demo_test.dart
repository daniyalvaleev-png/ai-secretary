import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secretary_app/app/app.dart';
import 'package:secretary_app/app/demo/demo_dependencies.dart';
import 'package:secretary_app/app/demo/demo_server.dart';
import 'package:secretary_app/app/di/app_dependencies.dart';
import 'package:secretary_app/entities/calendar_event/calendar_event.dart';
import 'package:secretary_app/entities/email/email.dart';
import 'package:secretary_app/entities/session/session.dart';
import 'package:secretary_app/entities/user_settings/user_settings.dart';
import 'package:secretary_app/shared/api/api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fakes.dart';

const _banner = 'Демо: письма выдуманные, ответы никуда не уходят';

void main() {
  late int requests;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    requests = 0;
  });

  Future<void> openDemo(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      SecretaryApp(
        api: ApiClient(
          baseUrl: 'https://gw',
          httpClient: MockClient((_) async {
            requests++;
            return http.Response('', 500);
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Посмотреть без сервера'));
    await tester.pumpAndSettle();
  }

  Future<void> leaveDemo(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.logout));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Выйти'));
    await tester.pumpAndSettle();
  }

  testWidgets('письмо от чтения до отправки, без единого запроса в сеть', (
    tester,
  ) async {
    await openDemo(tester);
    expect(find.text(_banner), findsOneWidget);
    expect(find.text('Созвон по проекту'), findsOneWidget);

    await tester.tap(find.text('Созвон по проекту'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Подтвердить'));
    await tester.pump();
    expect(find.text('Пишу черновик…'), findsWidgets);
    await tester.pump(DemoServer.workTime);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();
    expect(find.text('Отправить ответ?'), findsOneWidget);
    expect(find.textContaining('Кому: anna@company.example'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Отправить').last);
    await tester.pump();
    await tester.pump(DemoServer.workTime);
    await tester.pumpAndSettle();
    expect(find.text('Отправлено'), findsWidgets);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await leaveDemo(tester);
    expect(find.text(_banner), findsNothing);
    expect(find.text('Войти'), findsOneWidget);
    expect(requests, 0);
  });

  testWidgets('новое письмо приходит само, все вкладки открываются', (
    tester,
  ) async {
    await openDemo(tester);
    await tester.pump(DemoServer.newEmailDelay);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.textContaining('Можно перенести встречу?'), findsWidgets);
    await tester.pump(const Duration(seconds: 6));

    for (final (tab, content) in [
      ('Календарь', 'Планёрка'),
      ('Аккаунты', 'Рабочая почта'),
      ('Задачи', 'Завершено'),
      ('Настройки', 'Профиль пользователя'),
    ]) {
      await tester.tap(find.text(tab).last);
      await tester.pumpAndSettle();
      expect(find.text(content), findsWidgets, reason: tab);
    }
    await tester.tap(find.text('Почта').last);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
    expect(requests, 0);
  });

  group('сервер в памяти', () {
    late AppDependencies demo;

    setUp(() => demo = demoDependencies());
    tearDown(() => demo.auth.forget());

    final refused = throwsA(isA<DemoFailure>());

    test('переходы между состояниями — как у настоящего', () async {
      final emails = demo.emails;
      expect((await emails.act(101, EmailAction.reject)).status, 'rejected');
      await expectLater(emails.act(101, EmailAction.confirm), refused);
      expect((await emails.act(102, EmailAction.skip)).status, 'skipped');
      expect((await emails.act(104, EmailAction.redraft)).status, 'drafting');
      expect((await emails.act(106, EmailAction.notSpam)).status, 'pending');
      await expectLater(emails.get(1), refused);
    });

    test('встреча из письма попадает в календарь', () async {
      final email = await demo.emails.act(102, EmailAction.addToCalendar);
      expect(email.canAddToCalendar, isFalse);
      final events = await demo.calendar.events();
      expect(events.last.title, 'Кино с Мишей');
    });

    test('правка поверх чужой версии не проходит', () async {
      final emails = demo.emails;
      final email = await emails.get(102);
      await emails.saveDraft(102, 'раз', expectedRevision: email.revision);
      await expectLater(
        emails.saveDraft(102, 'два', expectedRevision: email.revision),
        refused,
      );
    });

    test('разделы и поиск', () async {
      final spam = await demo.emails.page(
        const EmailQuery(category: MailCategory.spam),
      );
      expect(spam.items.single.uid, 106);
      expect(spam.counts!.all, 6);
      final found = await demo.emails.page(const EmailQuery(text: 'КИНО'));
      expect(found.items.single.uid, 102);
    });

    test('календарь не даёт поставить два дела на одно время', () async {
      final calendar = demo.calendar;
      final [first, ...] = await calendar.events();
      CalendarEventDraft draft({bool allow = false}) => CalendarEventDraft(
        title: 'Обед',
        start: first.start,
        end: first.end,
        allowConflicts: allow,
      );
      await expectLater(calendar.create(draft(), timezone: ''), refused);
      final saved = await calendar.create(draft(allow: true), timezone: '');
      await calendar.update(
        saved.id,
        draft(allow: true),
        expectedRevision: saved.revision,
      );
      expect(await calendar.events(), hasLength(3));
      await calendar.delete(saved.id);
      expect(await calendar.events(to: dayOf(first.start)), hasLength(1));
      expect(await calendar.freeSlots(date: '2026-11-16'), hasLength(2));
      expect(await calendar.unknownOperations(), isEmpty);
    });

    test('настройки меняются до конца показа', () async {
      final saved = await demo.settings.save(
        const SettingsPatch(language: 'en'),
        expectedVersion: 1,
      );
      expect(saved.language, 'en');
      expect(await demo.settings.load(), saved);
    });

    test('ящик можно выключить и проверить', () async {
      await demo.accounts.setEnabled(1, enabled: false);
      final [account] = await demo.accounts.list();
      expect(account.enabled, isFalse);
      expect((await demo.accounts.testConnection(1)).ok, isTrue);
      await demo.accounts.makeDefault(1);
      await demo.accounts.requestSync(1);
      await expectLater(demo.accounts.setEnabled(9, enabled: true), refused);
    });

    test('остальные данные есть, чтобы экраны не пустовали', () async {
      final auth = demo.auth..useServer('другой');
      expect(auth.serverAddress, 'demo');
      expect(auth.sessionBelongsToServer, isFalse);
      expect(await auth.signIn(login: 'a', password: 'b'), 'demo');
      expect(
        await auth.createOwner(login: 'a', password: 'b', setupCode: 'c'),
        'demo',
      );
      expect((await auth.setupStatus()).initialized, isTrue);
      expect(await auth.identify(), 'demo');
      await auth.remember();
      await auth.revokeSession(1);
      await auth.signOutEverywhere();
      expect((await auth.sessions()).single.current, isTrue);
      expect(await demo.system.status(), isNotEmpty);
      expect((await demo.system.backup()).messagesCount, 6);
      expect(await demo.system.exportMetadata(), isNotEmpty);
      expect(await demo.telegram.status(), isNull);
      final (job, attempts) = await demo.jobs.detail(1);
      expect(job.kind, 'sync');
      expect(attempts, hasLength(1));
      expect(await demo.jobs.workers(), isEmpty);
      expect(await demo.jobs.deliveries(), isEmpty);
      expect((await demo.jobs.snapshot(status: 'dead')).jobs, isEmpty);
      final notifier = demo.notifier..onTap = null;
      expect(notifier.needsPermission, isFalse);
      await notifier.init();
      await notifier.askPermission();
      await notifier.show(id: 1, title: '');
      await demo.events.acknowledge(1);
    });

    test('черновики живут, пока открыт показ', () async {
      final drafts = demo.draftsOf('demo');
      await drafts.write(1, const LocalDraft('текст'), accountId: 1);
      expect((await drafts.read(1, accountId: 1))!.text, 'текст');
      await drafts.clear(1);
      expect(await drafts.read(1, accountId: 1), isNull);
      await drafts.clearAccount(1);
      await drafts.adoptLegacy(1, '', accountId: 1);
      expect(await drafts.readLegacy(1, accountId: 1), isNull);
      expect(demo.cursorsOf('demo'), isNull);
    });

    test('чему нужен сервер, то честно отказывает', () async {
      final operation = CalendarUnknownOp(id: 1, operation: '');
      final file = EmailAttachment(
        id: 1,
        filename: '',
        contentType: '',
        sizeBytes: 0,
      );
      final AuthRepository auth = demo.auth;
      for (final request in <Future<Object?> Function()>[
        () => auth.changePassword(current: '', next: ''),
        () => demo.accounts.create(anAccountDraft()),
        () => demo.accounts.update(1, anAccountDraft()),
        () => demo.accounts.archive(1),
        () => demo.accounts.purge(1),
        () => demo.jobs.cancel(1),
        () => demo.telegram.createLink(),
        () => demo.telegram.unlink(),
        () => demo.emails.checkSentFolder(1, revision: 1),
        () => demo.emails.resolveSend(1, SendResolution.sent, revision: 1),
        () => demo.emails.checkMeeting(1, MeetingCheck.verify, revision: 1),
        () => demo.emails.downloadAttachment(1, file),
        () => demo.calendar.checkOperation(operation, OperationCheck.verify),
      ]) {
        await expectLater(
          request(),
          throwsA(
            isA<DemoFailure>()
                .having((e) => e.message, 'текст', contains('демо'))
                .having((e) => e.isUnauthorized, 'сессия', false)
                .having((e) => e.isSessionChanged, 'смена', false)
                .having((e) => e.isTransientNetwork, 'сеть', false),
          ),
        );
      }
    });
  });
}
