import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/features/edit_mail_account/model/account_editor_controller.dart';

import '../support/fakes.dart';

void main() {
  late FakeAccounts accounts;
  late AccountEditorController controller;

  setUp(() {
    accounts = FakeAccounts();
    controller = AccountEditorController(accounts);
  });

  tearDown(() => controller.dispose());

  test('новый ящик создаётся, существующий — обновляется', () async {
    expect(await controller.submit(anAccountDraft()), isTrue);
    final editor = AccountEditorController(accounts, existing: anAccount());
    expect(await editor.submit(anAccountDraft()), isTrue);
    expect(accounts.calls, ['create me@mail.ru', 'update 1']);
    editor.dispose();
  });

  test('адрес без собаки на сервер не уходит', () async {
    expect(await controller.submit(anAccountDraft(sender: 'почта')), isFalse);
    expect(controller.error!.ru, 'Укажите корректный email отправителя');
    expect(accounts.calls, isEmpty);
  });

  test('отказ виден, повторное нажатие ждёт ответа', () async {
    accounts.fail('create');
    final slow = accounts.hold('create');
    final first = controller.submit(anAccountDraft());
    expect(controller.saving, isTrue);
    expect(await controller.submit(anAccountDraft()), isFalse);
    slow.complete();
    expect(await first, isFalse);
    expect(controller.error!.ru, 'отказ');
    expect(accounts.calls, hasLength(1));
  });
}
