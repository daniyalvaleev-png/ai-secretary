import 'dart:async';

import '../../entities/app_event/app_event.dart';
import '../../entities/calendar_event/calendar_event.dart';
import '../../entities/email/email.dart';
import '../../entities/mail_account/mail_account.dart';
import '../../entities/user_settings/user_settings.dart';
import '../../shared/core/app_failure.dart';
import '../../shared/core/cancel_token.dart';
import 'demo_data.dart';

/// Отказ выдуманного сервера, понятный экранам так же, как настоящий.
class DemoFailure implements AppFailure {
  const DemoFailure(this.message, {this.isConflict = false});

  @override
  final String message;
  @override
  final bool isConflict;
  @override
  bool get isUnauthorized => false;
  @override
  bool get isSessionChanged => false;
  @override
  bool get isTransientNetwork => false;
}

/// Сервер в памяти телефона для показа без сети. Письма выдуманные, ответы
/// никуда не уходят, после выхода всё начинается заново.
class DemoServer {
  DemoServer({DateTime Function() now = DateTime.now}) : _now = now {
    for (final email in demoEmails(now())) {
      emails[email.uid] = email;
    }
    calendar.addAll(demoCalendar(now()));
  }

  /// Столько «думает» ИИ и отправляется письмо.
  static const workTime = Duration(milliseconds: 1500);

  /// Когда придёт новое письмо, чтобы было видно живую ленту.
  static const newEmailDelay = Duration(seconds: 20);
  static const _longPoll = Duration(seconds: 25);

  final DateTime Function() _now;
  final emails = <int, Email>{};
  final calendar = <CalendarEvent>[];
  final accounts = <MailAccount>[demoAccount()];
  UserSettings settings = demoSettings();

  final _events = <AppEvent>[];
  final _timers = <Timer>{};
  Completer<void>? _waiting;
  bool _running = false;

  /// Включается, когда экран впервые спросил ленту.
  int start() {
    if (!_running) {
      _running = true;
      _later(newEmailDelay, () {
        final email = demoIncomingEmail(_now());
        emails[email.uid] = email;
        _publish(email, 'new_email', 'Срочное письмо', important: true);
      });
    }
    return _events.length;
  }

  void stop() {
    _running = false;
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
    _wake();
  }

  void _later(Duration delay, void Function() work) {
    late final Timer timer;
    timer = Timer(delay, () {
      _timers.remove(timer);
      work();
    });
    _timers.add(timer);
  }

  // --- Лента ---

  Future<List<AppEvent>> eventsAfter(int id, CancelToken? cancel) async {
    if (_events.length <= id) {
      final waiting = _waiting ??= Completer<void>();
      cancel?.addListener(_wake);
      late final Timer timeout;
      timeout = Timer(_longPoll, _wake);
      _timers.add(timeout);
      await waiting.future;
      timeout.cancel();
      _timers.remove(timeout);
    }
    return _events.skip(id).toList();
  }

  void _wake() {
    final waiting = _waiting;
    _waiting = null;
    waiting?.complete();
  }

  void _publish(
    Email? email,
    String type,
    String text, {
    bool important = false,
  }) {
    _events.add(
      AppEvent(
        id: _events.length + 1,
        type: type,
        uid: email?.uid ?? 0,
        accountId: email?.accountId ?? 0,
        from: email?.from ?? '',
        subject: email?.subject ?? '',
        status: email?.status ?? '',
        text: text,
        important: important,
      ),
    );
    _wake();
  }

  // --- Письма ---

  Email email(int uid) =>
      emails[uid] ?? (throw const DemoFailure('Письмо не найдено'));

  Email _store(Email email) => emails[email.uid] = email;

  /// Те же переходы между состояниями, что и на настоящем сервере.
  Email act(int uid, EmailAction action) {
    final email = this.email(uid);
    Email move(List<String> from, String to) {
      if (!from.contains(email.status)) {
        throw DemoFailure(
          'Сейчас нельзя: письмо в статусе ${email.status}',
          isConflict: true,
        );
      }
      return _store(email.changed(status: to));
    }

    const answered = ['draft_ready', 'draft_failed'];
    switch (action) {
      case EmailAction.confirm:
        final next = move(['pending'], 'drafting');
        _later(workTime, () => _finishDraft(uid));
        return next;
      case EmailAction.redraft:
        final next = move(answered, 'drafting');
        _later(workTime, () => _finishDraft(uid));
        return next;
      case EmailAction.reject:
        return move(['pending'], 'rejected');
      case EmailAction.skip:
        return move(answered, 'skipped');
      case EmailAction.notSpam:
        return move(['spam'], 'pending');
      case EmailAction.addToCalendar:
        return _addMeeting(email);
    }
  }

  void _finishDraft(int uid) {
    final email = this.email(uid);
    final draft = email.draft.isEmpty
        ? demoReply
        : '${email.draft}\n\nЕсли удобнее другое время, напишите.';
    _publish(
      _store(email.changed(status: 'draft_ready', draft: draft)),
      'draft_ready',
      'Черновик готов — можно отправлять',
      important: true,
    );
  }

  Email _addMeeting(Email email) {
    final event = CalendarEvent(
      id: 'email-${email.uid}',
      title: email.meetingTitle,
      start: email.meetingStart,
      end: email.meetingEnd,
      weekday: '',
    );
    saveEvent(event);
    return _store(email.changed(calendarEventId: event.id));
  }

  Email saveDraft(int uid, String text, int expectedRevision) {
    final email = this.email(uid);
    if (email.revision != expectedRevision) {
      throw const DemoFailure('Письмо успело измениться', isConflict: true);
    }
    return _store(email.changed(status: 'draft_ready', draft: text.trim()));
  }

  Email send(int uid) {
    final next = _store(email(uid).changed(status: 'sending'));
    _later(
      workTime,
      () => _publish(
        _store(email(uid).changed(status: 'sent')),
        'sent',
        'Ответ отправлен',
      ),
    );
    return next;
  }

  // --- Календарь ---

  void saveEvent(CalendarEvent event) {
    calendar
      ..removeWhere((e) => e.id == event.id)
      ..add(event)
      ..sort((a, b) => a.start.compareTo(b.start));
    _publish(null, 'calendar.changed', '');
  }

  void deleteEvent(String id) {
    calendar.removeWhere((e) => e.id == id);
    _publish(null, 'calendar.changed', '');
  }

  // --- Ящики ---

  MailAccount account(int id) => accounts.firstWhere(
    (a) => a.id == id,
    orElse: () => throw const DemoFailure('Ящик не найден'),
  );

  void replaceAccount(MailAccount account) =>
      accounts[accounts.indexWhere((a) => a.id == account.id)] = account;
}

extension ChangedEmail on Email {
  /// Копия с новой версией: так же сервер отмечает каждую правку.
  Email changed({String? status, String? draft, String? calendarEventId}) =>
      Email(
        uid: uid,
        accountId: accountId,
        revision: revision + 1,
        analysisStatus: analysisStatus,
        from: from,
        subject: subject,
        body: body,
        receivedAt: receivedAt,
        urgency: urgency,
        suggestedAction: suggestedAction,
        status: status ?? this.status,
        draft: draft ?? this.draft,
        suspicious: suspicious,
        suspicionReason: suspicionReason,
        meetingTitle: meetingTitle,
        meetingStart: meetingStart,
        meetingEnd: meetingEnd,
        calendarNote: calendarNote,
        calendarEventId: calendarEventId ?? this.calendarEventId,
        attachments: attachments,
        attachmentCount: attachmentCount,
        authResults: authResults,
      );
}
