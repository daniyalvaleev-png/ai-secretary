import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secretary_app/app/workspace/workspace_controller.dart';
import 'package:secretary_app/entities/app_event/app_event.dart';
import 'package:secretary_app/entities/calendar_event/calendar_event.dart';
import 'package:secretary_app/entities/email/email.dart';
import 'package:secretary_app/entities/job/job.dart';
import 'package:secretary_app/entities/mail_account/mail_account.dart';
import 'package:secretary_app/entities/user_settings/user_settings.dart';
import 'package:secretary_app/pages/accounts/accounts.dart';
import 'package:secretary_app/pages/calendar/calendar.dart';
import 'package:secretary_app/pages/email/email.dart';
import 'package:secretary_app/pages/inbox/inbox.dart';
import 'package:secretary_app/pages/jobs/jobs.dart';
import 'package:secretary_app/pages/settings/settings.dart';
import 'package:secretary_app/shared/i18n/l10n.dart';

import '../support/fakes.dart';

const _s = S(false);

/// Экраны по отдельности: что нажал человек и что ушло в логику.
void main() {
  late FakeFeed feed;
  late LiveUpdates live;

  setUp(() {
    feed = FakeFeed()..start = const EventBatch(lastId: 0);
    live = LiveUpdates(feed);
  });

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    Size size = const Size(390, 1600),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(live.dispose);
    await tester.pumpWidget(MaterialApp(home: page));
    await tester.pumpAndSettle();
  }

  /// Закрывает экран, чтобы не осталось его таймеров.
  Future<void> close(WidgetTester tester) => tester.pumpWidget(Container());

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  group('входящие', () {
    late FakeEmails emails;
    late FakeNotifier notifier;
    late List<int> opened;
    late List<String> pressed;

    setUp(() {
      emails = FakeEmails()
        ..batch = EmailBatch(
          items: [
            anEmail(uid: 1, subject: 'Отчёт'),
            anEmail(uid: 2, accountId: 2),
          ],
          counts: EmailCounts(all: 2, urgent: 1),
        );
      notifier = FakeNotifier();
      opened = [];
      pressed = [];
    });

    Widget page({
      List<MailAccount>? accounts,
      CategoryRequest? request,
      bool isActive = true,
    }) => InboxPage(
      emails: emails,
      live: live,
      notifier: notifier,
      s: _s,
      login: 'daniyal',
      accounts: accounts ?? [anAccount(), anAccount(id: 2, name: 'Личная')],
      isActive: isActive,
      categoryRequest: request,
      onCounts: (_) {},
      onOpenEmail: (uid) async => opened.add(uid),
      onOpenAccounts: () => pressed.add('ящики'),
      onOpenSettings: () => pressed.add('настройки'),
      onSignOut: () => pressed.add('выход'),
    );

    void receive({String text = 'Новое письмо', bool important = true}) =>
        feed.push(
          EventBatch(
            lastId: 1,
            events: [
              AppEvent(
                id: 1,
                type: 'new_email',
                uid: 7,
                from: 'Анна <a@mail.ru>',
                subject: 'Созвон',
                text: text,
                important: important,
              ),
            ],
          ),
        );

    testWidgets('отбор по ящику включается и снимается', (tester) async {
      await show(tester, page());
      expect(find.text('Личная'), findsOneWidget);
      await tester.tap(find.byTooltip('Фильтр по аккаунту'));
      await tester.pumpAndSettle();
      await tapText(tester, 'Личная');
      expect(emails.queries.last.accountId, 2);

      await tester.tap(find.byTooltip('Фильтр по аккаунту'));
      await tester.pumpAndSettle();
      await tapText(tester, 'Все аккаунты');
      expect(emails.queries.last.accountId, isNull);
      await close(tester);
    });

    testWidgets('открытое приложение показывает плашку со ссылкой', (
      tester,
    ) async {
      await show(tester, page());
      live.start();
      receive();
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Новое письмо\n«Созвон»'), findsOneWidget);
      expect(notifier.shown, isEmpty);
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      expect(opened, [7]);
      await close(tester);
    });

    testWidgets('свёрнутое — уведомляет в шторке, а вернувшись, обновляется', (
      tester,
    ) async {
      await show(tester, page());
      live.start();
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      receive();
      await tester.pump();
      expect(notifier.shown, ['7: Новое письмо — Анна — Созвон']);
      expect(find.byType(SnackBar), findsNothing);
      notifier.tap!(7);
      await tester.pump();
      expect(opened, [7]);

      final before = emails.queries.length;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      expect(emails.queries, hasLength(before + 1));
      await close(tester);
      expect(notifier.tap, isNull);
    });

    testWidgets('раз в минуту обновляется, только пока вкладка открыта', (
      tester,
    ) async {
      await show(tester, page());
      final before = emails.queries.length;
      await tester.pump(const Duration(seconds: 60));
      expect(emails.queries, hasLength(before + 1));
      await tester.pumpWidget(MaterialApp(home: page(isActive: false)));
      await tester.pump(const Duration(seconds: 60));
      final hidden = emails.queries.length;
      await tester.pump(const Duration(seconds: 60));
      expect(emails.queries, hasLength(hidden));
      await close(tester);
    });

    testWidgets('раздел можно открыть с другого экрана', (tester) async {
      await show(tester, page());
      await tester.pumpWidget(
        MaterialApp(
          home: page(request: const CategoryRequest(MailCategory.urgent)),
        ),
      );
      await tester.pumpAndSettle();
      expect(emails.queries.last.category, MailCategory.urgent);
      await close(tester);
    });

    testWidgets('поиск без результата предлагает сбросить его', (tester) async {
      await show(tester, page());
      emails.batch = EmailBatch(items: const [], counts: EmailCounts());
      await tester.enterText(find.byType(TextField), 'нет такого');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('Ничего не нашлось'), findsOneWidget);
      await tapText(tester, 'Сбросить поиск');
      await tester.pump(const Duration(milliseconds: 300));
      expect(emails.queries.last.text, isEmpty);

      await tester.enterText(find.byType(TextField), 'ещё раз');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byTooltip('Очистить'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(emails.queries.last.text, isEmpty);
      await close(tester);
    });

    testWidgets('пустая почта подсказывает следующий шаг', (tester) async {
      emails.batch = EmailBatch(items: const [], counts: EmailCounts());
      await show(tester, page(accounts: const []));
      await tapText(tester, 'Подключить почтовый аккаунт');
      await tapText(tester, 'Настройки');
      await tester.tap(find.byIcon(Icons.logout));
      expect(pressed, ['ящики', 'настройки', 'выход']);
      await tapText(tester, 'Все (0)');
      expect(find.text('Писем пока нет'), findsOneWidget);
      await close(tester);
    });

    testWidgets('разрешение на уведомления просим по кнопке', (tester) async {
      notifier.needsPermission = true;
      await show(tester, page());
      await tester.tap(find.byTooltip('Включить уведомления'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Включить уведомления'), findsNothing);
      await close(tester);
    });

    testWidgets('ошибка показана вместе с кнопкой повтора', (tester) async {
      emails.fail('page');
      await show(tester, page());
      expect(find.text('отказ'), findsOneWidget);
      emails.recover('page');
      await tapText(tester, 'Повторить');
      expect(find.text('Отчёт'), findsOneWidget);
      await close(tester);
    });
  });

  group('письмо', () {
    late FakeEmails emails;
    late FakeDrafts drafts;

    setUp(() {
      emails = FakeEmails();
      drafts = FakeDrafts();
    });

    Widget page() => EmailPage(
      uid: 7,
      emails: emails,
      drafts: drafts,
      live: live,
      s: _s,
      accountLabel: (_) => 'Работа',
    );

    Future<void> open(WidgetTester tester, Email email) {
      emails.current = email;
      return show(tester, page());
    }

    testWidgets('старый черновик, замена и переписывание — с вопросом', (
      tester,
    ) async {
      drafts.legacy = 'из прошлой версии';
      emails.current = anEmail(status: 'draft_ready', draft: 'ИИ');
      await tester.pumpWidget(MaterialApp(home: page()));
      // Под вопросом крутится индикатор загрузки, поэтому ждём по времени.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Восстановить старый черновик?'), findsOneWidget);
      await tapText(tester, 'Восстановить');
      expect(find.text('из прошлой версии'), findsOneWidget);

      await tapText(tester, 'Переписать');
      expect(find.text('Переписать черновик?'), findsOneWidget);
      await tapText(tester, 'Отмена');

      emails.current = anEmail(
        status: 'draft_ready',
        draft: 'с компьютера',
        revision: 2,
      );
      await tester.tap(find.byTooltip('Обновить'));
      await tester.pumpAndSettle();
      await tapText(tester, 'Сохранить');
      expect(find.text('Черновик изменён на сервере'), findsOneWidget);
      expect(find.textContaining('с компьютера'), findsOneWidget);
      await tapText(tester, 'Использовать мои правки');
      expect(emails.calls, contains('saveDraft из прошлой версии@2'));
    });

    testWidgets('неясный исход отправки и записи в календарь', (tester) async {
      await open(
        tester,
        anEmail(status: 'send_unknown', calendarStatus: 'unknown'),
      );
      await tapText(tester, 'Письмо ушло (Отправлено)');
      expect(find.text('Подтвердить, что письмо ушло?'), findsOneWidget);
      await tapText(tester, 'Подтвердить');
      expect(emails.calls, contains('resolveSend sent@1'));

      await tapText(tester, 'Не ушло (Вернуть черновик)');
      expect(find.text('Вернуть к черновику?'), findsOneWidget);
      await tapText(tester, 'Отмена');

      await tapText(tester, 'Проверить «Отправленные»');
      expect(find.textContaining('Письмо не найдено в папке'), findsOneWidget);
      await tapText(tester, 'Проверить в календаре');
      expect(find.text('Событие не найдено в Calendar MCP'), findsOneWidget);
      await tapText(tester, 'События нет (Сбросить)');
      expect(emails.calls, contains('checkMeeting confirmAbsent'));
    });

    testWidgets('событие ленты обновляет открытое письмо', (tester) async {
      live.start();
      await open(tester, anEmail());
      emails.current = anEmail(status: 'rejected');
      feed.push(
        EventBatch(
          events: [AppEvent(id: 1, type: 'status', uid: 7)],
          lastId: 1,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Отклонено'), findsOneWidget);
    });

    testWidgets('письмо не открылось — есть повтор', (tester) async {
      emails.fail('get');
      await open(tester, anEmail());
      expect(find.text('отказ'), findsOneWidget);
      emails.recover('get');
      await tapText(tester, 'Повторить');
      expect(find.text('Кино'), findsOneWidget);
    });
  });

  group('ящики', () {
    late FakeAccounts accounts;

    setUp(() => accounts = FakeAccounts());

    Widget page() => AccountsPage(
      accounts: accounts,
      drafts: FakeDrafts(),
      s: _s,
      defaultInterval: 300,
      isActive: true,
      onAccountsChanged: (_) {},
    );

    testWidgets('новый ящик: готовые адреса и сохранение', (tester) async {
      accounts.items = [];
      await show(tester, page());
      await tapText(tester, 'Добавить аккаунт');
      await tapText(tester, 'Mail.ru');
      expect(find.text('imap.mail.ru'), findsOneWidget);
      await tapText(tester, 'Сохранить');
      expect(find.text('Укажите корректный email отправителя'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'Email отправителя'),
        'me@mail.ru',
      );
      accounts.items = [anAccount()];
      await tapText(tester, 'Сохранить');
      expect(accounts.calls, contains('create me@mail.ru'));
      expect(find.text('Работа'), findsOneWidget);
    });

    testWidgets('действия с ящиком', (tester) async {
      accounts.items = [anAccount(), anAccount(id: 2, archived: true)];
      await show(tester, page());
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tapText(tester, 'Проверить');
      expect(find.text('Проверка подключения: ОК'), findsOneWidget);
      await tapText(tester, 'Синхронизировать');
      await tapText(tester, 'Сделать основным');

      await tapText(tester, 'Архивировать');
      expect(find.text('Архивировать аккаунт?'), findsOneWidget);
      await tapText(tester, 'Отмена');
      expect(accounts.calls, isNot(contains('archive 1')));

      await tapText(tester, 'Удалить навсегда');
      expect(find.textContaining('me2@mail.ru'), findsWidgets);
      await tapText(tester, 'Удалить');
      expect(
        accounts.calls,
        containsAll([
          'setEnabled 1=false',
          'testConnection 1',
          'requestSync 1',
          'makeDefault 1',
          'purge 2',
        ]),
      );

      await tapText(tester, 'Изменить');
      expect(find.text('Настройки аккаунта'), findsOneWidget);
      await tapText(tester, 'Отмена');
    });
  });

  group('календарь', () {
    late FakeCalendar calendar;

    setUp(() => calendar = FakeCalendar());

    Widget page() => CalendarPage(
      calendar: calendar,
      live: live,
      s: _s,
      timezone: 'Europe/Moscow',
      isActive: true,
      summaryBuilder: (today) => Text('встреч сегодня: $today'),
    );

    testWidgets('пересечение: свободное время подставляется в форму', (
      tester,
    ) async {
      calendar
        ..overlapping = [anEvent()]
        ..slots = [
          FreeSlot(start: '2026-11-16 12:00', end: '2026-11-16 13:00'),
        ];
      await show(tester, page());
      await tapText(tester, 'Новое событие');
      await tester.enterText(
        find.widgetWithText(TextField, 'Название'),
        'Обед',
      );
      await tapText(tester, 'Проверить конфликты');
      expect(find.text('Найдены пересечения'), findsOneWidget);
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      await tapText(tester, '12:00–13:00');
      expect(find.text('Найдены пересечения'), findsNothing);
      await tapText(tester, 'Сохранить');
      expect(calendar.saved!.start, endsWith(' 12:00'));
      expect(calendar.saved!.end, endsWith(' 13:00'));
      expect(calendar.saved!.allowConflicts, isFalse);
    });

    testWidgets('дата окончания следует за началом, пока её не тронули', (
      tester,
    ) async {
      calendar.items = [anEvent()];
      await show(tester, page());
      await tester.tap(find.byTooltip('Изменить'));
      await tester.pumpAndSettle();
      final start = find.widgetWithText(TextField, 'Дата начала');
      final end = find.widgetWithText(TextField, 'Дата окончания');
      await tester.enterText(start, '2026-12-01');
      expect(tester.widget<TextField>(end).controller!.text, '2026-12-01');
      await tester.enterText(end, '2026-12-05');
      await tester.enterText(start, '2026-12-02');
      expect(tester.widget<TextField>(end).controller!.text, '2026-12-05');
      await tapText(tester, 'Сохранить');
      expect(calendar.calls, contains('update e1@1'));
    });

    testWidgets('исход потерянной операции подтверждает человек', (
      tester,
    ) async {
      calendar.unknown = [
        CalendarUnknownOp(id: 4, operation: 'create', title: 'Обед'),
      ];
      await show(tester, page());
      await tapText(tester, 'Не выполнено');
      expect(find.textContaining('Повтор может создать дубликат'), findsOne);
      await tapText(tester, 'Отмена');
      await tapText(tester, 'Выполнено');
      await tapText(tester, 'Подтвердить');
      await tapText(tester, 'Проверить');
      expect(calendar.calls.where((c) => c.startsWith('check')), [
        'checkOperation confirmApplied',
        'checkOperation verify',
      ]);
    });

    testWidgets('удаление — с вопросом', (tester) async {
      calendar.items = [anEvent(end: '2026-11-17 01:00')];
      await show(tester, page());
      expect(find.text('2026-11-16 → 2026-11-17'), findsOneWidget);
      await tester.tap(find.byTooltip('Удалить'));
      await tester.pumpAndSettle();
      expect(find.text('Удалить событие?'), findsOneWidget);
      await tapText(tester, 'Удалить');
      expect(calendar.calls, contains('delete e1'));
    });
  });

  testWidgets('задача: подробности и отмена из них', (tester) async {
    final jobs = FakeJobs();
    await show(
      tester,
      JobsPage(
        jobs: jobs,
        live: live,
        s: _s,
        isActive: true,
        onCounts: (_, _) {},
      ),
    );
    await tapText(tester, '#1 · Синхронизация почты');
    expect(find.text('Попыток ещё не было'), findsOneWidget);
    await tapText(tester, 'Отменить задачу');
    expect(jobs.calls, contains('cancel 1'));
    await tapText(tester, 'Активные');
    expect(jobs.calls.last, 'snapshot running');
    await close(tester);
  });

  group('настройки', () {
    late FakeSettings settings;
    late FakeAuth auth;
    late UserSettings current;

    setUp(() {
      settings = FakeSettings();
      auth = FakeAuth();
      current = settings.current;
    });

    Widget page() => StatefulBuilder(
      builder: (context, setState) => SettingsPage(
        settingsRepository: settings,
        auth: auth,
        system: FakeSystem(),
        telegram: FakeTelegram(),
        login: 'daniyal',
        settings: current,
        accounts: const [],
        isActive: true,
        onSettingsChanged: (s) => setState(() => current = s),
        onOpenAccounts: () {},
        onOpenOnboarding: () {},
        onSignOut: () {},
        onSignOutEverywhere: () {},
      ),
    );

    const tall = Size(500, 6000);

    testWidgets('каждая правка уходит в своё поле', (tester) async {
      await show(tester, page(), size: tall);
      Future<SettingsPatch> after(String text) async {
        await tapText(tester, text);
        return settings.patch!;
      }

      expect((await after('Asia/Almaty')).timezone, 'Asia/Almaty');
      expect((await after('15 мин')).defaultSyncIntervalSeconds, 900);
      expect((await after('Официальный')).replyTone, 'formal');
      expect((await after('Тёмная')).themeMode, 'dark');
      expect((await after('Уведомления включены')).notificationsEnabled, false);
      expect((await after('Только срочные письма')).urgentOnly, true);
      expect((await after('Включить тихие часы')).quietHoursEnabled, true);
      expect(
        (await after('Фоновая автосинхронизация почты')).autoSyncEnabled,
        false,
      );
      expect(
        (await after('Извлечение встреч при генерации черновика'))
            .extractMeetings,
        false,
      );
      expect(
        (await after('Автоматический ИИ-анализ новых писем')).autoAnalyze,
        false,
      );
      expect((await after('English (en)')).language, 'en');
    });

    testWidgets('поля ввода сохраняются своей кнопкой', (tester) async {
      await show(tester, page(), size: tall);
      Future<SettingsPatch> save(String label, String text) async {
        final field = find.widgetWithText(TextField, label);
        await tester.enterText(field, text);
        await tester.tap(
          find
              .descendant(
                of: find.ancestor(of: field, matching: find.byType(Card)).first,
                matching: find.widgetWithText(FilledButton, 'Сохранить'),
              )
              .last,
        );
        await tester.pumpAndSettle();
        return settings.patch!;
      }

      expect((await save('Отображаемое имя', 'Павел')).displayName, 'Павел');
      expect((await save('IANA-пояс', 'UTC')).timezone, 'UTC');
      expect((await save('Подпись к черновикам', 'П.')).signature, 'П.');
      expect(
        (await save(
          'Интервал по умолчанию (30–86400 сек)',
          '45',
        )).defaultSyncIntervalSeconds,
        45,
      );
      expect((await save('Начало (ЧЧ:ММ)', '21:00')).quietHoursStart, '21:00');
    });

    testWidgets('после смены пароля поля очищаются', (tester) async {
      await show(tester, page(), size: tall);
      final next = find.widgetWithText(
        TextField,
        'Новый пароль (мин. 10 символов)',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Текущий пароль'),
        'старый',
      );
      await tester.enterText(next, '1234567890');
      await tapText(tester, 'Обновить пароль');
      expect(auth.calls, contains('changePassword'));
      expect(tester.widget<TextField>(next).controller!.text, isEmpty);
    });

    testWidgets('выгрузка копируется в буфер', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      await show(tester, page(), size: tall);
      await tapText(tester, 'Экспорт настроек и метаданных (без секретов)');
      await tapText(tester, 'Копировать JSON');
      expect(copied, contains('"version": 1'));
      expect(find.text('JSON скопирован в буфер обмена'), findsOneWidget);
    });
  });

  group('общее для вкладок', () {
    late FakeAccounts accounts;
    late FakeJobs jobs;
    late WorkspaceController workspace;

    setUp(() {
      accounts = FakeAccounts();
      jobs = FakeJobs();
      workspace = WorkspaceController(
        accountsRepository: accounts,
        jobs: jobs,
        live: live,
        onboardingCompleted: () => false,
      );
    });

    testWidgets('мастер показывается только новому пользователю', (
      tester,
    ) async {
      accounts.fail('list');
      await workspace.load();
      expect(workspace.onboarding, isFalse);
      accounts
        ..recover('list')
        ..items = [];
      workspace.setInboxCounts((waiting: 1, urgent: 0, drafts: 0));
      await workspace.load();
      expect(workspace.onboarding, isFalse);
      workspace.setInboxCounts((waiting: 0, urgent: 0, drafts: 0));
      await workspace.load();
      expect(workspace.onboarding, isTrue);
      workspace.dispose();
    });

    testWidgets('события обновляют счётчик задач один раз за пачку', (
      tester,
    ) async {
      workspace.start();
      await tester.pump();
      expect(workspace.activeJobs, 2);
      expect(workspace.deadJobs, 1);
      jobs.current = JobsSnapshot(
        jobs: const [],
        counts: const {'running': 5},
        retries: 0,
        lastStartedAtMs: 0,
      );
      feed.push(
        EventBatch(
          lastId: 2,
          events: [
            AppEvent(id: 1, type: 'a', uid: 0),
            AppEvent(id: 2, type: 'b', uid: 0),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(workspace.activeJobs, 5);
      expect(jobs.calls, hasLength(2));
      workspace.openCategory(MailCategory.drafts);
      expect(workspace.tab, WorkspaceTab.inbox);
      expect(workspace.categoryRequest!.category, MailCategory.drafts);
      workspace.dispose();
      live.dispose();
    });
  });
}
