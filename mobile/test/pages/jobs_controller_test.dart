import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/pages/jobs/model/jobs_controller.dart';

import '../support/fakes.dart';

void main() {
  late FakeJobs jobs;
  late JobsController controller;
  late List<(int, int)> counts;
  late List<String> notices;

  setUp(() {
    jobs = FakeJobs();
    counts = [];
    notices = [];
    controller = JobsController(
      jobs,
      onCounts: (active, dead) => counts.add((active, dead)),
      onNotice: (n) => notices.add(n.ru),
    );
  });

  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });

  test('показывает задачи и передаёт счётчики', () async {
    await controller.load();
    expect(controller.snapshot!.jobs, hasLength(1));
    expect(controller.workers, isEmpty);
    expect(controller.deliveries, isEmpty);
    expect(counts, [(2, 1)]);
  });

  test('отбор по состоянию уходит на сервер', () {
    controller.selectStatus('dead');
    expect(controller.statusFilter, 'dead');
    expect(jobs.calls, ['snapshot dead']);
  });

  test('ошибка видна, но не при смене сессии', () async {
    jobs.fail('snapshot', const Refusal('чужое', isSessionChanged: true));
    await controller.load();
    expect(controller.error, isNull);
    jobs.fail('snapshot');
    await controller.load();
    expect(controller.error, 'отказ');
  });

  test('ответ на прошлый запрос не учитывается', () async {
    final slow = jobs.hold('snapshot');
    final first = controller.load();
    await controller.load();
    slow.complete();
    await first;
    expect(counts, hasLength(1));
  });

  testWidgets('опрашивает сервер, только пока открыт', (tester) async {
    controller.onServerEvent();
    await tester.pump(const Duration(seconds: 11));
    expect(jobs.calls, isEmpty);

    controller
      ..setActive(true)
      ..setActive(true);
    expect(jobs.calls, hasLength(1));
    await tester.pump(const Duration(seconds: 10));
    expect(jobs.calls, hasLength(2));

    controller
      ..onServerEvent()
      ..onServerEvent();
    await tester.pump(const Duration(milliseconds: 300));
    expect(jobs.calls, hasLength(3));

    controller
      ..onServerEvent()
      ..setActive(false);
    await tester.pump(const Duration(seconds: 20));
    expect(jobs.calls, hasLength(3));

    controller
      ..setActive(true)
      ..onServerEvent()
      ..dispose();
    await tester.pump(const Duration(seconds: 20));
    expect(jobs.calls, hasLength(4));
  });

  test('отмена задачи', () async {
    final job = aJob();
    final slow = jobs.hold('cancel');
    final first = controller.cancel(job);
    expect(controller.isCancelling(job), isTrue);
    await controller.cancel(job);
    slow.complete();
    await first;
    expect(controller.isCancelling(job), isFalse);
    expect(jobs.calls, ['cancel 1', 'snapshot']);

    jobs.fail('cancel');
    await controller.cancel(job);
    expect(notices, ['Отмена задачи #1 запрошена', 'отказ']);
  });

  test('подробности открываются по одной', () async {
    final slow = jobs.hold('detail');
    final first = controller.openDetail(aJob());
    expect(await controller.openDetail(aJob(id: 2)), isNull);
    slow.complete();
    expect((await first)!.$1.id, 1);

    jobs.fail('detail');
    expect(await controller.openDetail(aJob()), isNull);
    expect(notices, ['отказ']);
  });

  test('закрытый экран сообщений не показывает', () async {
    final cancelling = jobs.hold('cancel');
    final action = controller.cancel(aJob());
    final failing = jobs.hold('detail');
    jobs.fail('detail');
    final detail = controller.openDetail(aJob());
    controller.dispose();
    cancelling.complete();
    failing.complete();
    await action;
    expect(await detail, isNull);
    expect(notices, isEmpty);
  });
}
