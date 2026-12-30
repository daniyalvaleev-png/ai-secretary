import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/pages/accounts/model/accounts_controller.dart';

import '../support/fakes.dart';

void main() {
  late FakeAccounts accounts;
  late FakeDrafts drafts;
  late AccountsController controller;
  late List<List<int>> changes;
  late List<String> notices;
  final account = anAccount();

  setUp(() {
    accounts = FakeAccounts();
    drafts = FakeDrafts();
    changes = [];
    notices = [];
    controller = AccountsController(
      accounts,
      drafts: drafts,
      onChanged: (active) => changes.add([for (final a in active) a.id]),
      onNotice: (n) => notices.add(n.ru),
    );
  });

  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });

  test('архивные ящики отдельно и другим экранам не видны', () async {
    expect(controller.loaded, isFalse);
    expect(controller.isEmpty, isTrue);
    expect(controller.active, isEmpty);
    expect(controller.archived, isEmpty);
    accounts.items = [anAccount(), anAccount(id: 2, archived: true)];
    await controller.load();
    expect(controller.active.single.id, 1);
    expect(controller.archived.single.id, 2);
    expect(controller.isEmpty, isFalse);
    expect(changes, [
      [1],
    ]);
  });

  test('ошибка загрузки видна, прошлый запрос не учитывается', () async {
    accounts.fail('list');
    await controller.load();
    expect(controller.error, 'отказ');

    final slow = accounts.hold('list');
    final first = controller.load();
    accounts.recover('list');
    await controller.load();
    accounts.fail('list');
    slow.complete();
    await first;
    expect(controller.error, isNull);

    accounts.recover('list');
    final late = accounts.hold('list');
    final second = controller.load();
    await controller.load();
    late.complete();
    await second;
    expect(changes, hasLength(2));
  });

  test('проверка соединения запоминает итог', () async {
    await controller.testConnection(account);
    expect(controller.testOf(account)!.ok, isTrue);
    accounts.connectionOk = false;
    await controller.testConnection(account);
    expect(notices, ['Соединение подтверждено', 'Проверка выявила ошибку']);
  });

  test('каждое действие уходит на сервер и обновляет список', () async {
    await controller.requestSync(account);
    await controller.setEnabled(account, false);
    await controller.makeDefault(account);
    await controller.archive(account);
    expect(accounts.calls, [
      'requestSync 1',
      'list',
      'setEnabled 1=false',
      'list',
      'makeDefault 1',
      'list',
      'archive 1',
      'list',
    ]);
    expect(notices, [
      'Синхронизация поставлена в очередь',
      'Основной аккаунт обновлён',
      'Аккаунт архивирован, секреты удалены',
    ]);
  });

  test('с ящиком удаляются и его черновики на устройстве', () async {
    await controller.purge(account);
    expect(accounts.calls, ['purge 1', 'list']);
    expect(drafts.calls, ['clearAccount 1']);
  });

  test('если сервер не удалил ящик, черновики остаются', () async {
    accounts.fail('purge');
    await controller.purge(account);
    expect(drafts.calls, isEmpty);
    expect(notices, ['отказ']);
  });

  test('у занятого ящика второе действие не начинается', () async {
    final slow = accounts.hold('archive');
    final first = controller.archive(account);
    expect(controller.isBusy(account), isTrue);
    await controller.makeDefault(account);
    slow.complete();
    await first;
    expect(accounts.calls, ['archive 1', 'list']);
  });

  test('закрытый экран сообщений не показывает', () async {
    final slow = accounts.hold('makeDefault');
    final action = controller.makeDefault(account);
    controller.dispose();
    slow.complete();
    await action;
    expect(notices, isEmpty);
  });
}
