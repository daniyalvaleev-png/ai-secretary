import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/entities/calendar_event/calendar_event.dart';
import 'package:secretary_app/entities/email/email.dart';
import 'package:secretary_app/entities/job/job.dart';
import 'package:secretary_app/entities/mail_account/mail_account.dart';
import 'package:secretary_app/entities/session/session.dart';
import 'package:secretary_app/entities/user_settings/user_settings.dart';

import '../support/fakes.dart';

void main() {
  group('письмо', () {
    test('ждёт решения, если ход за владельцем', () {
      for (final status in [
        'pending',
        'draft_ready',
        'draft_failed',
        'send_unknown',
      ]) {
        expect(anEmail(status: status).needsDecision, isTrue, reason: status);
      }
      expect(anEmail(status: 'sent').needsDecision, isFalse);
      expect(
        anEmail(status: 'sent', calendarStatus: 'unknown').needsDecision,
        isTrue,
      );
    });

    test('срочность понимает оба языка', () {
      for (final urgency in ['Высокая', ' срочно', 'high', 'URGENT']) {
        expect(anEmail(urgency: urgency).isUrgent, isTrue, reason: urgency);
      }
      expect(anEmail(urgency: 'средняя').isUrgent, isFalse);
    });

    test('встречу нельзя добавить дважды', () {
      const start = '2026-11-16 15:00';
      expect(anEmail(meetingStart: start).canAddToCalendar, isTrue);
      expect(anEmail().canAddToCalendar, isFalse);
      expect(
        anEmail(meetingStart: start, calendarEventId: 'e').canAddToCalendar,
        isFalse,
      );
      for (final status in ['unknown', 'adding']) {
        expect(
          anEmail(meetingStart: start, calendarStatus: status).canAddToCalendar,
          isFalse,
        );
      }
    });

    test('разделы входящих', () {
      final expected = {
        MailCategory.waiting: {'pending', 'drafting', 'draft_ready'},
        MailCategory.drafts: {'drafting', 'draft_ready'},
        MailCategory.sent: {'sending', 'sent'},
        MailCategory.spam: {'spam'},
      };
      const statuses = [
        'pending',
        'drafting',
        'draft_ready',
        'sending',
        'sent',
        'spam',
        'rejected',
      ];
      for (final MapEntry(:key, :value) in expected.entries) {
        final found = statuses.where((s) => key.contains(anEmail(status: s)));
        expect(
          found.toSet()..remove('sending'),
          value..remove('sending'),
          reason: key.name,
        );
      }
      expect(MailCategory.all.contains(anEmail(status: 'rejected')), isTrue);
      expect(MailCategory.urgent.contains(anEmail(urgency: 'high')), isTrue);
      expect(
        MailCategory.urgent.contains(anEmail(urgency: 'high', status: 'spam')),
        isFalse,
      );
    });

    test('имя и адрес отправителя', () {
      expect(senderName('"Анна" <a@mail.ru>'), 'Анна');
      expect(senderName('<a@mail.ru>'), 'a');
      expect(senderName('без адреса'), 'без адреса');
      expect(senderAddress('Анна <a@mail.ru>'), 'a@mail.ru');
    });
  });

  group('календарь', () {
    test('день и время берутся из строки сервера', () {
      expect(dayOf('2026-11-16 10:00'), '2026-11-16');
      expect(clockOf('2026-11-16T10:00:00+05:00'), '10:00');
      expect(dayOf('скоро'), isEmpty);
      expect(clockOf('2026-11-16'), isEmpty);
    });

    test('событие на несколько дней', () {
      expect(spansSeveralDays(anEvent()), isFalse);
      expect(spansSeveralDays(anEvent(end: '2026-11-17 01:00')), isTrue);
      expect(spansSeveralDays(anEvent(end: '')), isFalse);
    });

    test('поиск по названию и описанию', () {
      final events = [
        anEvent(title: 'Врач'),
        anEvent(description: 'взять справку от ВРАЧА'),
        anEvent(),
      ];
      expect(searchEvents(events, ' врач '), hasLength(2));
      expect(searchEvents(events, ''), events);
    });

    test('группы по дням сохраняют порядок', () {
      final days = groupByDay([
        anEvent(id: '1'),
        anEvent(id: '2', start: '2026-11-17 09:00'),
        anEvent(id: '3'),
        anEvent(id: '4', start: 'скоро'),
      ]);
      expect(days.keys, ['2026-11-16', '2026-11-17', 'скоро']);
      expect(days['2026-11-16']!.map((e) => e.id), ['1', '3']);
    });
  });

  group('настройки ящика', () {
    test('пустые поля получают разумные значения', () {
      final draft = MailAccountDraft.fromForm(
        sender: ' me@mail.ru ',
        displayName: ' ',
        imapHost: ' imap ',
        imapPort: 'порт',
        smtpHost: 'smtp',
        smtpPort: '',
        syncIntervalSeconds: 60,
        folder: ' ',
        initialBackfillDays: '9000',
        sentFolder: ' Sent ',
        trustedAuthHosts: ' mx ',
      );
      expect(draft.sender, 'me@mail.ru');
      expect(draft.imapHost, 'imap');
      expect(draft.imapPort, 993);
      expect(draft.smtpPort, 465);
      expect(draft.imapUsername, 'me@mail.ru');
      expect(draft.folder, 'INBOX');
      expect(draft.initialBackfillDays, 365);
      expect(draft.sentFolder, 'Sent');
      expect(draft.trustedAuthHosts, 'mx');
    });

    test('введённые значения сохраняются', () {
      final draft = MailAccountDraft.fromForm(
        sender: 'me@mail.ru',
        displayName: 'Почта',
        imapHost: 'imap',
        imapPort: '143',
        imapUsername: ' login ',
        smtpHost: 'smtp',
        smtpPort: '587',
        syncIntervalSeconds: 60,
        initialBackfillDays: 'много',
      );
      expect(draft.imapPort, 143);
      expect(draft.smtpPort, 587);
      expect(draft.imapUsername, 'login');
      expect(draft.smtpUsername, 'me@mail.ru');
      expect(draft.initialBackfillDays, 30);
      expect(draft.folder, isNull);
    });

    test('без названия ящик подписан адресом', () {
      expect(anAccount(name: '').label, 'me1@mail.ru');
      expect(anAccount().label, 'Работа');
    });
  });

  test('пароль считается в символах, а не в байтах', () {
    expect(isPasswordLongEnough('парольпаро'), isTrue);
    expect(isPasswordLongEnough('парольпар'), isFalse);
    expect(isPasswordLongEnough('😀😀😀😀😀'), isFalse);
  });

  test('время суток и интервал', () {
    expect(isClockTime('00:00'), isTrue);
    expect(isClockTime('23:59'), isTrue);
    expect(isClockTime('24:00'), isFalse);
    expect(isClockTime('9:00'), isFalse);
    expect(parseSyncInterval('86400'), 86400);
    expect(parseSyncInterval('0'), isNull);
  });

  test('отменить можно только незаконченную задачу', () {
    for (final status in ['pending', 'running', 'retrying']) {
      expect(aJob(status: status).canCancel, isTrue);
    }
    expect(aJob(status: 'completed').canCancel, isFalse);
    expect(
      DurableJob(
        id: 1,
        kind: 'sync',
        status: 'running',
        cancelRequested: true,
      ).canCancel,
      isFalse,
    );
  });
}
