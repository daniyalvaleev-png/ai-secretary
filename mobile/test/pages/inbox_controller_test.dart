import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/entities/email/email.dart';
import 'package:secretary_app/pages/inbox/model/inbox_controller.dart';

import '../support/fakes.dart';

void main() {
  late FakeEmails emails;
  late InboxController controller;
  late List<InboxCounts> counts;

  setUp(() {
    emails = FakeEmails();
    counts = [];
    controller = InboxController(emails, onCounts: counts.add);
  });

  tearDown(() => controller.dispose());

  EmailBatch pageOf(List<int> uids, {String next = '', EmailCounts? counts}) =>
      EmailBatch(
        items: [for (final uid in uids) anEmail(uid: uid)],
        nextCursor: next,
        hasMore: next.isNotEmpty,
        counts: counts,
      );

  List<int> visible() => [for (final e in controller.visible) e.uid];

  test('показывает письма и передаёт счётчики сервера', () async {
    emails.batch = pageOf([
      1,
      2,
    ], counts: EmailCounts(waiting: 5, urgent: 2, drafts: 1, all: 9));
    await controller.load();
    expect(visible(), [1, 2]);
    expect(controller.loading, isFalse);
    expect(controller.waitingCount, 5);
    expect(controller.urgentCount, 2);
    expect(controller.draftsCount, 1);
    expect(counts.single, (waiting: 5, urgent: 2, drafts: 1));
  });

  test('без счётчиков сервера считает по списку', () async {
    emails.batch = EmailBatch(
      items: [
        anEmail(uid: 1, urgency: 'высокая'),
        anEmail(uid: 2, status: 'draft_ready'),
        anEmail(uid: 3, status: 'spam', urgency: 'high'),
      ],
    );
    await controller.load();
    expect(counts.single, (waiting: 2, urgent: 1, drafts: 1));
    expect(controller.waitingCount, 2);
    expect(controller.draftsCount, 1);
    expect(controller.urgentCount, 0);
    expect(controller.hasAnyEmails, isTrue);
  });

  test('старый сервер не отбирает письма — это делает приложение', () async {
    emails.batch = EmailBatch(
      items: [
        anEmail(uid: 1, subject: 'Отчёт'),
        anEmail(uid: 2, accountId: 9, subject: 'отчёт'),
        anEmail(uid: 3, body: 'пришли отчёт'),
        anEmail(uid: 4, from: 'отчёт@mail.ru'),
        anEmail(uid: 5, status: 'sent', subject: 'отчёт'),
        anEmail(uid: 6),
      ],
    );
    controller
      ..selectAccount(1)
      ..search('отчёт');
    await controller.load();
    expect(visible(), [1, 3, 4]);
    expect(controller.searching, isTrue);
  });

  test('раздел, ящик и поиск уходят на сервер', () async {
    controller
      ..selectCategory(MailCategory.sent)
      ..selectAccount(3)
      ..search(' план ');
    await controller.load();
    final query = emails.queries.last;
    expect(query.category, MailCategory.sent);
    expect(query.accountId, 3);
    expect(query.text, 'план');
  });

  test('повторный выбор того же раздела сервер не тревожит', () {
    controller.selectCategory(MailCategory.waiting);
    expect(emails.queries, isEmpty);
  });

  test('отбор по удалённому ящику сбрасывается', () {
    controller
      ..selectAccount(3)
      ..keepAccounts([3]);
    expect(controller.accountId, 3);
    controller.keepAccounts([1]);
    expect(controller.accountId, isNull);
  });

  test('ошибка не прячет уже показанные письма', () async {
    emails.batch = pageOf([1], counts: EmailCounts());
    await controller.load();
    emails.fail('page');
    await controller.load();
    expect(controller.error, 'отказ');
    expect(visible(), [1]);
  });

  test('ответ на прошлый запрос не учитывается', () async {
    final slow = emails.hold('page');
    emails.batch = pageOf([1], counts: EmailCounts());
    final first = controller.load();
    emails.batch = pageOf([2], counts: EmailCounts());
    await controller.load();
    slow.complete();
    await first;
    expect(visible(), [2]);

    final late = emails.hold('page');
    emails.fail('page');
    final failing = controller.load();
    emails.recover('page');
    await controller.load();
    emails.fail('page');
    late.complete();
    await failing;
    expect(controller.error, isNull);
  });

  group('следующая страница', () {
    setUp(() async {
      emails.batch = pageOf([1, 2], next: 'c1', counts: EmailCounts());
      await controller.load();
    });

    test('дополняет список без повторов', () async {
      emails.batch = pageOf([2, 3]);
      await controller.loadMore();
      expect(emails.queries.last.cursor, 'c1');
      expect(visible(), [1, 2, 3]);
      expect(controller.hasMore, isFalse);
      await controller.loadMore();
      expect(emails.queries, hasLength(2));
    });

    test('при ошибке остаётся возможность повторить', () async {
      emails.fail('page');
      await controller.loadMore();
      expect(controller.error, 'отказ');
      expect(controller.loadingMore, isFalse);
      expect(controller.hasMore, isTrue);
    });

    test('не подмешивается, если список уже обновили', () async {
      final slow = emails.hold('page');
      emails.batch = pageOf([3]);
      final more = controller.loadMore();
      expect(controller.loadingMore, isTrue);
      emails.batch = pageOf([9], counts: EmailCounts());
      await controller.load();
      slow.complete();
      await more;
      expect(visible(), [9]);
    });

    test('ошибка прошлой страницы новому списку не мешает', () async {
      final slow = emails.hold('page');
      emails.fail('page');
      final more = controller.loadMore();
      emails.recover('page');
      await controller.load();
      emails.fail('page');
      slow.complete();
      await more;
      expect(controller.error, isNull);
    });
  });

  testWidgets('поиск ждёт паузы в наборе, события — конца пачки', (
    tester,
  ) async {
    controller
      ..search('п')
      ..search('пл')
      ..search('план');
    await tester.pump(const Duration(milliseconds: 250));
    expect(emails.queries.map((q) => q.text), ['план']);

    controller
      ..reloadSoon()
      ..reloadSoon();
    await tester.pump(const Duration(milliseconds: 300));
    expect(emails.queries, hasLength(2));
  });

  test('после закрытия экрана сервер не спрашиваем', () async {
    final closed = InboxController(emails, onCounts: counts.add)..dispose();
    await closed.load();
    expect(emails.queries, isEmpty);
  });

  test(
    'раздел, открытый с другого экрана, уходит в следующий запрос',
    () async {
      controller.openCategory(MailCategory.drafts);
      await controller.load();
      expect(emails.queries.single.category, MailCategory.drafts);
    },
  );
}
