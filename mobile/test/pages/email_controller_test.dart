import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/entities/email/email.dart';
import 'package:secretary_app/pages/email/model/email_command.dart';
import 'package:secretary_app/pages/email/model/email_controller.dart';
import 'package:secretary_app/pages/email/model/email_prompt.dart';

import '../support/fakes.dart';

void main() {
  late FakeEmails emails;
  late FakeDrafts drafts;
  late EmailController controller;
  late List<EmailPrompt> prompts;
  late List<String> notices;
  late bool answer;
  late Future<String?> Function(String name, Uint8List bytes) saveFile;

  EmailController create() => EmailController(
    uid: 7,
    emails: emails,
    drafts: drafts,
    ask: (prompt) async {
      prompts.add(prompt);
      return answer;
    },
    onNotice: (notice) => notices.add(notice.ru),
    saveFile: (name, bytes) => saveFile(name, bytes),
  );

  setUp(() {
    emails = FakeEmails();
    drafts = FakeDrafts();
    prompts = [];
    notices = [];
    answer = true;
    saveFile = (name, _) async => '/files/$name';
    controller = create();
  });

  tearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });

  Future<void> open(Email email) async {
    emails.current = email;
    await controller.load();
    emails.calls.clear();
  }

  Email ready({int revision = 1, String draft = 'Давай!'}) =>
      anEmail(status: 'draft_ready', draft: draft, revision: revision);

  group('чтение', () {
    test('показывает письмо и черновик сервера', () async {
      await open(ready());
      expect(controller.email!.subject, 'Кино');
      expect(controller.draft, 'Давай!');
      expect(controller.draftEdited, isFalse);
      expect(controller.showsDraft, isTrue);
    });

    test('ошибка сервера видна, после повтора письмо открывается', () async {
      emails.fail('get');
      await controller.load();
      expect(controller.error!.ru, 'отказ');
      emails.recover('get');
      await controller.load();
      expect(controller.error, isNull);
      expect(controller.email, isNotNull);
    });

    test('повреждённое хранилище черновиков не выглядит сбоем сети', () async {
      drafts.fail('read', StateError('ключ'));
      await controller.load();
      expect(controller.error!.ru, 'Не удалось прочитать защищённый черновик');
    });

    test('запоздавший ответ не затирает более новую версию', () async {
      await open(ready(revision: 5));
      emails.current = ready(revision: 4, draft: 'старое');
      await controller.load();
      expect(controller.draft, 'Давай!');
    });

    test('ответ на прошлый запрос не учитывается', () async {
      final slow = emails.hold('get');
      emails.current = ready(draft: 'медленный');
      final first = controller.load();
      emails.current = ready(draft: 'быстрый');
      await controller.load();
      slow.complete();
      await first;
      expect(controller.draft, 'быстрый');
    });

    test('ошибка прошлого запроса тоже не учитывается', () async {
      final slow = emails.hold('get');
      emails.fail('get');
      final first = controller.load();
      emails.recover('get');
      await controller.load();
      emails.fail('get', StateError('поздно'));
      slow.complete();
      await first;
      expect(controller.error, isNull);
    });

    test('после закрытия экрана ничего не происходит', () async {
      final slow = emails.hold('get');
      final loading = controller.load();
      controller.dispose();
      slow.complete();
      await loading;
      expect(controller.email, isNull);
    });
  });

  group('черновик на устройстве', () {
    test('правка сразу сохраняется, а возврат к исходному — стирает', () async {
      await open(ready(revision: 3));
      controller.editDraft('Не могу');
      expect(controller.draftEdited, isTrue);
      expect(drafts.calls.last, 'write Не могу@3');
      controller.editDraft('Давай!');
      expect(drafts.calls.last, 'clear');
      expect(controller.draftEdited, isFalse);
    });

    test('до загрузки письма ввод не сохраняется', () {
      controller.editDraft('рано');
      expect(controller.draft, isEmpty);
      expect(drafts.calls, isEmpty);
    });

    test('о сбое записи сообщаем, а сбой очистки не мешает', () async {
      await open(ready());
      drafts
        ..fail('write')
        ..fail('clear');
      controller.editDraft('Не могу');
      await pumpEventQueue();
      expect(notices, ['Не удалось сохранить правки на устройстве']);
      controller.editDraft('Давай!');
      await pumpEventQueue();
      expect(notices, hasLength(1));
    });

    test('после закрытия экрана о сбое записи молчим', () async {
      await open(ready());
      final slow = drafts.hold('write');
      drafts.fail('write');
      controller
        ..editDraft('Не могу')
        ..dispose();
      slow.complete();
      await pumpEventQueue();
      expect(notices, isEmpty);
    });

    test('правка возвращается при следующем открытии', () async {
      drafts.saved[7] = const LocalDraft('Не могу', revision: 1);
      await open(ready());
      expect(controller.draft, 'Не могу');
      expect(controller.restoredDraft, isTrue);
    });

    test('к отправленному письму правка не возвращается', () async {
      drafts.saved[7] = const LocalDraft('Не могу', revision: 1);
      await open(anEmail(status: 'sent', draft: 'Давай!'));
      expect(controller.draft, 'Давай!');
      expect(controller.restoredDraft, isFalse);
    });

    test('черновик старой версии поднимается только с согласия', () async {
      drafts.legacy = 'из прошлой версии';
      answer = false;
      await open(ready());
      expect(prompts.single, isA<RestoreLegacyDraft>());
      expect(controller.draft, 'Давай!');

      controller.dispose();
      answer = true;
      controller = create();
      await controller.load();
      expect(controller.draft, 'из прошлой версии');
      expect(drafts.calls.last, 'adoptLegacy из прошлой версии');
    });

    test('свежее письмо не стирает то, что пользователь печатает', () async {
      await open(ready());
      controller.editDraft('Не могу');
      emails.current = ready(revision: 2, draft: 'вариант ИИ');
      await controller.load();
      expect(controller.draft, 'Не могу');
    });
  });

  group('сохранение черновика', () {
    test('уходит с той версией, поверх которой правили', () async {
      await open(ready(revision: 3));
      controller.editDraft('Не могу');
      await controller.saveDraft();
      expect(emails.calls, ['saveDraft Не могу@3']);
      expect(notices, ['Черновик сохранён']);
      expect(controller.draftEdited, isFalse);
    });

    test('чужая правка на сервере затирается только с согласия', () async {
      await open(ready());
      controller.editDraft('Не могу');
      emails.current = ready(revision: 2, draft: 'правка с компьютера');
      await controller.load();
      emails.calls.clear();

      answer = false;
      await controller.saveDraft();
      expect(
        (prompts.single as OverwriteServerDraft).serverText,
        'правка с компьютера',
      );
      expect(emails.calls, isEmpty);

      answer = true;
      await controller.saveDraft();
      expect(emails.calls, ['saveDraft Не могу@2']);
    });

    test('пустой черновик не сохраняется', () async {
      await open(ready());
      controller.editDraft('  ');
      await controller.saveDraft();
      expect(emails.calls, isEmpty);
    });

    test('отказ сервера виден, письмо перечитывается', () async {
      await open(ready());
      controller.editDraft('Не могу');
      emails.fail('saveDraft', const Refusal('устарело', isConflict: true));
      await controller.saveDraft();
      expect(notices, ['устарело']);
      expect(emails.calls.last, 'get');
      expect(controller.draft, 'Не могу');
    });
  });

  group('отправка', () {
    test('уходит только после предпросмотра и согласия', () async {
      await open(ready());
      emails.current = anEmail(status: 'sending', draft: 'Давай!');
      await controller.send();
      expect((prompts.single as SendReply).preview.to, 'friend@mail.ru');
      expect(emails.calls, ['preview', 'send подпись']);
      expect(drafts.calls.last, 'clear');
      expect(controller.email!.status, 'sending');
    });

    test('без согласия не уходит', () async {
      await open(ready());
      answer = false;
      await controller.send();
      expect(emails.calls, ['preview']);
    });

    test('правки сначала сохраняются, чтобы ушло то, что на экране', () async {
      await open(ready());
      controller.editDraft('Не могу');
      await controller.send();
      expect(emails.calls, ['saveDraft Не могу@1', 'preview', 'send подпись']);
    });

    test('без подписи предпросмотра не отправляется', () async {
      await open(ready());
      emails.previewToken = '';
      await controller.send();
      expect(notices, ['Сервер не вернул токен предпросмотра']);
      expect(emails.calls, ['preview']);
    });

    test('сбой предпросмотра останавливает отправку', () async {
      await open(ready());
      emails.fail('preview');
      await controller.send();
      expect(notices, ['отказ']);
      expect(prompts, isEmpty);
    });

    test('отказ заменить черновик сервера останавливает отправку', () async {
      await open(ready());
      controller.editDraft('Не могу');
      emails.current = ready(revision: 2, draft: 'другое');
      await controller.load();
      emails.calls.clear();
      answer = false;
      await controller.send();
      expect(emails.calls, isEmpty);
    });

    test('до загрузки письма ничего не делает', () async {
      await controller.send();
      await controller.saveDraft();
      await controller.checkSentFolder();
      await controller.resolveSend(SendResolution.sent);
      expect(emails.calls, isEmpty);
    });

    for (final (before, after, text) in [
      ('sending', 'sent', 'Ответ отправлен'),
      (
        'sending',
        'send_unknown',
        'Исход отправки неизвестен — проверь почту перед повтором',
      ),
      ('sending', 'draft_ready', 'Не удалось отправить — попробуй ещё раз'),
      ('drafting', 'draft_failed', 'Черновик не получился — можно повторить'),
    ]) {
      test('сообщает о смене $before → $after', () async {
        await open(anEmail(status: before));
        emails.current = anEmail(status: after);
        await controller.load();
        expect(notices, [text]);
      });
    }

    testWidgets('пока сервер занят, письмо перечитывается само', (
      tester,
    ) async {
      emails.current = anEmail(status: 'drafting');
      await controller.load();
      emails
        ..calls.clear()
        ..current = ready();
      await tester.pump(const Duration(seconds: 2));
      expect(emails.calls, ['get']);
      expect(controller.draft, 'Давай!');
      controller.dispose();
    });
  });

  group('действия', () {
    test('решение по письму уходит на сервер', () async {
      await open(anEmail());
      emails.current = anEmail(status: 'rejected');
      await controller.act(EmailAction.reject);
      expect(emails.calls, ['act reject']);
      expect(controller.email!.status, 'rejected');
    });

    test('второе действие ждёт завершения первого', () async {
      await open(anEmail());
      final slow = emails.hold('act');
      final first = controller.act(EmailAction.confirm);
      expect(controller.working, isTrue);
      await controller.act(EmailAction.reject);
      await controller.redraft();
      await controller.saveDraft();
      await controller.send();
      slow.complete();
      await first;
      expect(emails.calls, ['act confirm']);
      expect(controller.working, isFalse);
    });

    test('переписать черновик с правками можно только с согласия', () async {
      await open(ready());
      controller.editDraft('Не могу');
      answer = false;
      await controller.redraft();
      expect(prompts.single, isA<DiscardEdits>());
      expect(emails.calls, isEmpty);
      answer = true;
      await controller.redraft();
      expect(emails.calls, ['act redraft']);
      expect(drafts.calls.last, 'clear');
    });

    test('ручной ответ открывает поле черновика', () async {
      await open(anEmail());
      expect(controller.showsDraft, isFalse);
      controller.writeManually();
      expect(controller.showsDraft, isTrue);
      emails.current = anEmail(status: 'sent', revision: 2);
      await controller.load();
      expect(controller.showsDraft, isFalse);
    });

    for (final (email, text) in [
      (
        anEmail(calendarStatus: 'unknown'),
        'Исход записи в календарь не подтверждён — выполните сверку',
      ),
      (anEmail(calendarEventId: 'e1'), 'Добавлено в календарь'),
      (
        anEmail(calendarStatus: 'adding'),
        'Запрос на добавление в календарь поставлен в очередь',
      ),
    ]) {
      test('встреча в календарь: $text', () async {
        await open(anEmail());
        emails.current = email;
        await controller.addToCalendar();
        expect(notices, [text]);
      });
    }

    test('отказ календаря не выглядит успехом', () async {
      await open(anEmail());
      emails.fail('act');
      await controller.addToCalendar();
      expect(notices, ['отказ']);
    });
  });

  group('вложение', () {
    final file = EmailAttachment(
      id: 3,
      filename: 'план.pdf',
      contentType: 'application/pdf',
      sizeBytes: 3,
      downloadable: true,
    );

    test('сохраняется после предупреждения', () async {
      await open(anEmail());
      await controller.download(file);
      expect((prompts.single as DownloadAttachment).attachment, file);
      expect(notices, ['/files/план.pdf']);
    });

    test('в браузере путь неизвестен', () async {
      await open(anEmail());
      saveFile = (_, _) async => null;
      await controller.download(file);
      expect(notices, ['Скачивание начато']);
    });

    test('без согласия не скачивается', () async {
      await open(anEmail());
      answer = false;
      await controller.download(file);
      expect(emails.calls, isEmpty);
    });

    test('сбой сети и сбой записи объясняются одинаково', () async {
      await open(anEmail());
      emails.fail('download');
      await controller.download(file);
      emails.recover('download');
      saveFile = (_, _) => throw StateError('нет места');
      await controller.download(file);
      expect(notices, [
        'Не удалось сохранить вложение',
        'Не удалось сохранить вложение',
      ]);
      expect(controller.working, isFalse);
    });

    test('закрытый экран сообщений не показывает', () async {
      await open(anEmail());
      final slow = emails.hold('download');
      final loading = controller.download(file);
      await pumpEventQueue();
      controller.dispose();
      slow.complete();
      await loading;
      expect(notices, isEmpty);
    });

    test('закрытый экран не сообщает и о сбое', () async {
      await open(anEmail());
      final slow = emails.hold('download');
      emails.fail('download');
      final loading = controller.download(file);
      await pumpEventQueue();
      controller.dispose();
      slow.complete();
      await loading;
      expect(notices, isEmpty);
    });
  });

  group('сверка', () {
    for (final (result, text) in [
      (SentCheckResult(detail: 'ответ сервера'), 'ответ сервера'),
      (
        SentCheckResult(found: true),
        'Письмо найдено в папке «Отправленные». Можно безопасно подтвердить статус «Отправлено».',
      ),
      (
        SentCheckResult(),
        'Письмо не найдено в папке «Отправленные». Проверьте ящик перед повторной отправкой.',
      ),
    ]) {
      test('папка «Отправленные»: $text', () async {
        await open(anEmail(status: 'send_unknown', revision: 4));
        emails.sentCheck = result;
        await controller.checkSentFolder();
        expect(emails.calls, ['checkSentFolder 4']);
        expect(controller.sentCheckNote!.ru, text);
      });
    }

    test('неудачная сверка письмо не перечитывает', () async {
      await open(anEmail(status: 'send_unknown'));
      emails.fail('checkSentFolder');
      await controller.checkSentFolder();
      expect(notices, ['отказ']);
      expect(emails.calls, ['checkSentFolder 1']);
    });

    test('исход отправки меняется только с согласия', () async {
      await open(anEmail(status: 'send_unknown', revision: 4));
      answer = false;
      await controller.resolveSend(SendResolution.sent);
      expect(emails.calls, isEmpty);
      answer = true;
      emails.current = anEmail(status: 'sent', revision: 5);
      await controller.resolveSend(SendResolution.sent);
      expect(emails.calls, ['resolveSend sent@4']);
      expect(controller.email!.status, 'sent');
    });

    for (final (check, text) in [
      (MeetingCheck.verify, 'Событие календаря подтверждено'),
      (MeetingCheck.confirmAbsent, 'Неопределённый статус календаря сброшен'),
    ]) {
      test('встреча сверена: $text', () async {
        await open(anEmail(calendarStatus: 'unknown'));
        emails.meetingCheck = CalendarReconcileResult(
          resolved: true,
          message: anEmail(revision: 2),
        );
        await controller.checkMeeting(check);
        expect(notices, [text]);
        expect(controller.email!.calendarUnknown, isFalse);
      });
    }

    for (final (result, text) in [
      (CalendarReconcileResult(nextHint: 'подсказка'), 'подсказка'),
      (CalendarReconcileResult(found: true), 'Событие найдено в календаре'),
      (CalendarReconcileResult(), 'Событие не найдено в Calendar MCP'),
    ]) {
      test('встреча не сверена: $text', () async {
        await open(anEmail(calendarStatus: 'unknown'));
        emails.meetingCheck = result;
        await controller.checkMeeting(MeetingCheck.verify);
        expect(controller.meetingCheckNote!.ru, text);
      });
    }

    test('закрытый экран о сверке не сообщает', () async {
      await open(anEmail(calendarStatus: 'unknown'));
      emails.meetingCheck = CalendarReconcileResult(resolved: true);
      final slow = emails.hold('checkMeeting');
      final checking = controller.checkMeeting(MeetingCheck.verify);
      controller.dispose();
      slow.complete();
      await checking;
      expect(notices, isEmpty);
    });
  });

  group('кнопки под письмом', () {
    for (final (email, commands) in [
      (
        anEmail(),
        [
          EmailCommand.generateDraft,
          EmailCommand.writeManually,
          EmailCommand.reject,
        ],
      ),
      (
        anEmail(suspicious: true),
        [EmailCommand.reject, EmailCommand.writeManually],
      ),
      (
        anEmail(status: 'draft_ready'),
        [EmailCommand.send, EmailCommand.redraft, EmailCommand.skip],
      ),
      (
        anEmail(status: 'draft_failed'),
        [
          EmailCommand.retryDraft,
          EmailCommand.writeManually,
          EmailCommand.skip,
        ],
      ),
      (anEmail(status: 'spam'), [EmailCommand.notSpam]),
      (anEmail(status: 'sent'), <EmailCommand>[]),
    ]) {
      test('${email.status}, подозрительное: ${email.suspicious}', () {
        expect(commandsFor(email), commands);
      });
    }
  });
}
