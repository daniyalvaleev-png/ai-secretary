import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/entities/app_event/app_event.dart';

import '../support/fakes.dart';

void main() {
  late FakeFeed feed;
  late FakeCursors cursors;
  late LiveUpdates live;
  late List<String> seen;

  AppEvent event(int id) => AppEvent(id: id, type: 'new_email', uid: 7);

  void open({bool remembers = true}) {
    live = LiveUpdates(feed, cursors: remembers ? cursors : null);
    live.stream.listen((e) => seen.add('${e.type} ${e.id}'));
    live
      ..start()
      ..start();
  }

  setUp(() {
    feed = FakeFeed();
    cursors = FakeCursors();
    seen = [];
  });

  testWidgets('продолжает с сохранённого места и подтверждает доставку', (
    tester,
  ) async {
    cursors.cursor = 4;
    feed.start = const EventBatch(lastId: 9, durable: true);
    open();
    await tester.pump();
    expect(feed.calls, ['tail', 'after 4']);

    feed.push(
      EventBatch(events: [event(4), event(5)], lastId: 5, durable: true),
    );
    await tester.pump();
    expect(seen, ['new_email 5']);
    expect(cursors.cursor, 5);
    expect(cursors.pending, isNull);
    expect(feed.calls, contains('ack 5'));
    live.dispose();
  });

  testWidgets('неподтверждённое подтверждает в следующий раз', (tester) async {
    open();
    await tester.pump();
    feed
      ..fail('ack')
      ..push(EventBatch(events: [event(1)], lastId: 1, durable: true));
    await tester.pump();
    expect(cursors.pending, 1);

    feed
      ..recover('ack')
      ..push(const EventBatch(lastId: 1, durable: true));
    await tester.pump();
    expect(cursors.pending, isNull);
    await tester.pump(const Duration(seconds: 1));
    live.dispose();
  });

  testWidgets('если сервер начал нумерацию заново, экраны перечитываются', (
    tester,
  ) async {
    feed.start = const EventBatch(lastId: 50);
    open(remembers: false);
    await tester.pump();
    feed.push(EventBatch(events: [event(2)], lastId: 2, durable: true));
    await tester.pump();
    expect(seen, ['resync 0', 'new_email 2']);
    expect(feed.calls.where((c) => c.startsWith('ack')), isEmpty);
    live.dispose();
  });

  testWidgets('после сбоя пробует снова через пять секунд', (tester) async {
    feed.fail('tail');
    open();
    await tester.pump();
    feed.fail('tail', StateError('разбор'));
    await tester.pump(const Duration(seconds: 5));
    feed.recover('tail');
    await tester.pump(const Duration(seconds: 5));
    expect(feed.calls, ['tail', 'tail', 'tail', 'after 0']);
    live.dispose();
  });

  testWidgets('отозванная сессия останавливает опрос', (tester) async {
    feed.fail('tail', const Refusal('', isUnauthorized: true));
    open();
    await tester.pump(const Duration(seconds: 30));
    expect(feed.calls, ['tail']);
    live.dispose();
  });

  testWidgets('отзыв сессии во время подтверждения тоже', (tester) async {
    open();
    await tester.pump();
    feed
      ..fail('ack', const Refusal('', isUnauthorized: true))
      ..push(EventBatch(events: [event(1)], lastId: 1, durable: true));
    await tester.pump(const Duration(seconds: 30));
    expect(feed.calls, ['tail', 'after 0', 'ack 1']);
    live.dispose();
  });

  testWidgets('после остановки ответ не раздаётся', (tester) async {
    open();
    await tester.pump();
    live.stop();
    feed.push(EventBatch(events: [event(1)], lastId: 1));
    await tester.pump();
    expect(seen, isEmpty);

    final slow = feed.hold('tail');
    final other = LiveUpdates(feed)..start();
    await tester.pump();
    other.stop();
    slow.complete();
    await tester.pump();
    expect(feed.calls, ['tail', 'after 0', 'tail']);

    final failing = feed.hold('tail');
    feed.fail('tail', StateError('поздно'));
    final last = LiveUpdates(feed)..start();
    await tester.pump();
    last.stop();
    failing.complete();
    await tester.pump(const Duration(seconds: 30));
    expect(feed.calls, hasLength(4));
  });

  testWidgets('остановка прерывает паузу', (tester) async {
    open();
    await tester.pump();
    feed.push(const EventBatch(lastId: 0));
    await tester.pump();
    live.dispose();
    await tester.pump(const Duration(seconds: 5));
    expect(feed.calls, ['tail', 'after 0']);
  });

  testWidgets('остановка во время записи места не шлёт подтверждение', (
    tester,
  ) async {
    open();
    await tester.pump();
    live.stream.listen((_) => live.stop());
    feed.push(EventBatch(events: [event(1)], lastId: 1, durable: true));
    await tester.pump(const Duration(seconds: 2));
    expect(feed.calls.where((c) => c.startsWith('ack')), isEmpty);
    expect(cursors.pending, 1);
  });
}
