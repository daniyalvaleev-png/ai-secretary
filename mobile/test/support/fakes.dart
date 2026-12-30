import 'dart:async';
import 'dart:typed_data';

import 'package:secretary_app/entities/app_event/app_event.dart';
import 'package:secretary_app/entities/calendar_event/calendar_event.dart';
import 'package:secretary_app/entities/email/email.dart';
import 'package:secretary_app/entities/job/job.dart';
import 'package:secretary_app/entities/mail_account/mail_account.dart';
import 'package:secretary_app/entities/session/session.dart';
import 'package:secretary_app/entities/system/system.dart';
import 'package:secretary_app/entities/telegram/telegram.dart';
import 'package:secretary_app/entities/user_settings/user_settings.dart';
import 'package:secretary_app/shared/core/app_failure.dart';
import 'package:secretary_app/shared/core/cancel_token.dart';
import 'package:secretary_app/shared/notifications/notifier.dart';

/// Отказ сервера в тестах логики: ей не важно, какой был код ответа.
class Refusal implements AppFailure {
  const Refusal(
    this.message, {
    this.isConflict = false,
    this.isUnauthorized = false,
    this.isSessionChanged = false,
  });

  @override
  final String message;
  @override
  final bool isConflict;
  @override
  final bool isUnauthorized;
  @override
  final bool isSessionChanged;
  @override
  bool get isTransientNetwork => false;
}

/// Записывает вызовы и по просьбе теста отказывает или задерживает ответ.
mixin Scripted {
  final calls = <String>[];
  final _failures = <String, Object>{};
  final _gates = <String, Completer<void>>{};

  /// Следующие вызовы [name] закончатся ошибкой, пока не позвать [recover].
  void fail(String name, [Object error = const Refusal('отказ')]) =>
      _failures[name] = error;

  void recover(String name) => _failures.remove(name);

  /// Ответ на [name] придёт, только когда тест завершит возвращённый объект.
  Completer<void> hold(String name) => _gates[name] = Completer<void>();

  Future<void> run(String name, [Object? argument]) async {
    calls.add(argument == null ? name : '$name $argument');
    final gate = _gates.remove(name);
    if (gate != null) await gate.future;
    final failure = _failures[name];
    if (failure != null) throw failure;
  }
}

Email anEmail({
  int uid = 7,
  int accountId = 1,
  int revision = 1,
  String status = 'pending',
  String draft = '',
  String subject = 'Кино',
  String body = 'Идём в кино?',
  String from = 'Друг <friend@mail.ru>',
  String urgency = '',
  bool suspicious = false,
  String calendarStatus = '',
  String calendarEventId = '',
  String meetingStart = '',
}) => Email(
  uid: uid,
  accountId: accountId,
  revision: revision,
  from: from,
  subject: subject,
  body: body,
  receivedAt: null,
  urgency: urgency,
  suggestedAction: '',
  status: status,
  draft: draft,
  suspicious: suspicious,
  suspicionReason: '',
  meetingTitle: '',
  meetingStart: meetingStart,
  meetingEnd: '',
  calendarNote: '',
  calendarEventId: calendarEventId,
  calendarStatus: calendarStatus,
);

class FakeEmails with Scripted implements EmailRepository {
  Email current = anEmail();
  EmailBatch batch = EmailBatch(items: const []);
  EmailCounts? fallbackCounts;
  String previewToken = 'подпись';
  SentCheckResult sentCheck = SentCheckResult();
  CalendarReconcileResult meetingCheck = CalendarReconcileResult();
  final queries = <EmailQuery>[];

  @override
  Future<EmailBatch> page(EmailQuery query) async {
    queries.add(query);
    final answer = batch;
    await run('page');
    return answer;
  }

  @override
  Future<EmailCounts?> counts({int? accountId}) async {
    await run('counts', accountId);
    return fallbackCounts;
  }

  @override
  Future<Email> get(int uid) async {
    final answer = current;
    await run('get');
    return answer;
  }

  @override
  Future<Email> act(int uid, EmailAction action) async {
    await run('act', action.name);
    return current;
  }

  @override
  Future<Email> saveDraft(
    int uid,
    String text, {
    required int expectedRevision,
  }) async {
    await run('saveDraft', '$text@$expectedRevision');
    return current = anEmail(
      uid: uid,
      revision: expectedRevision + 1,
      status: 'draft_ready',
      draft: text,
    );
  }

  @override
  Future<MailPreview> preview(int uid) async {
    await run('preview');
    return MailPreview(
      messageId: uid,
      accountId: 1,
      revision: current.revision,
      from: 'me@mail.ru',
      to: 'friend@mail.ru',
      subject: 'Re: Кино',
      draft: current.draft,
      previewToken: previewToken,
    );
  }

  @override
  Future<Email> send(int uid, {required String previewToken}) async {
    await run('send', previewToken);
    return current;
  }

  @override
  Future<SentCheckResult> checkSentFolder(
    int uid, {
    required int revision,
  }) async {
    await run('checkSentFolder', revision);
    return sentCheck;
  }

  @override
  Future<Email> resolveSend(
    int uid,
    SendResolution resolution, {
    required int revision,
  }) async {
    await run('resolveSend', '${resolution.name}@$revision');
    return current;
  }

  @override
  Future<CalendarReconcileResult> checkMeeting(
    int uid,
    MeetingCheck check, {
    required int revision,
  }) async {
    await run('checkMeeting', check.name);
    return meetingCheck;
  }

  @override
  Future<Uint8List> downloadAttachment(
    int uid,
    EmailAttachment attachment,
  ) async {
    await run('download', attachment.id);
    return Uint8List.fromList([1, 2, 3]);
  }
}

class FakeDrafts with Scripted implements LocalDrafts {
  final saved = <int, LocalDraft>{};
  String? legacy;

  @override
  Future<LocalDraft?> read(int uid, {required int accountId}) async {
    await run('read');
    return saved[uid];
  }

  @override
  Future<void> write(
    int uid,
    LocalDraft draft, {
    required int accountId,
  }) async {
    await run('write', '${draft.text}@${draft.revision}');
    saved[uid] = draft;
  }

  @override
  Future<void> clear(int uid) async {
    await run('clear');
    saved.remove(uid);
  }

  @override
  Future<void> clearAccount(int accountId) => run('clearAccount', accountId);

  @override
  Future<String?> readLegacy(int uid, {required int accountId}) async => legacy;

  @override
  Future<void> adoptLegacy(int uid, String text, {required int accountId}) =>
      run('adoptLegacy', text);
}

CalendarEvent anEvent({
  String id = 'e1',
  String title = 'Планёрка',
  String start = '2026-11-16 10:00',
  String end = '2026-11-16 10:30',
  String description = '',
  int revision = 1,
}) => CalendarEvent(
  id: id,
  title: title,
  start: start,
  end: end,
  weekday: 'понедельник',
  description: description,
  revision: revision,
);

class FakeCalendar with Scripted implements CalendarRepository {
  List<CalendarEvent> items = [];
  List<CalendarUnknownOp> unknown = [];
  List<CalendarEvent> overlapping = [];
  List<FreeSlot> slots = [];
  bool resolved = true;
  CalendarEventDraft? saved;

  @override
  Future<List<CalendarEvent>> events({String? from, String? to}) async {
    await run('events', '$from..$to');
    return items;
  }

  @override
  Future<CalendarEvent> create(
    CalendarEventDraft draft, {
    required String timezone,
  }) async {
    saved = draft;
    await run('create', timezone);
    return anEvent();
  }

  @override
  Future<CalendarEvent> update(
    String id,
    CalendarEventDraft draft, {
    required int expectedRevision,
  }) async {
    saved = draft;
    await run('update', '$id@$expectedRevision');
    return anEvent();
  }

  @override
  Future<void> delete(String id) => run('delete', id);

  @override
  Future<CalendarConflictResult> conflicts({
    required String start,
    required String end,
    String? excludeEventId,
  }) async {
    await run('conflicts', '$start..$end без $excludeEventId');
    return CalendarConflictResult(
      hasConflicts: overlapping.isNotEmpty,
      conflicts: overlapping,
    );
  }

  @override
  Future<List<FreeSlot>> freeSlots({
    required String date,
    int durationMinutes = 60,
  }) async {
    await run('freeSlots', date);
    return slots;
  }

  @override
  Future<List<CalendarUnknownOp>> unknownOperations() async => unknown;

  @override
  Future<bool> checkOperation(
    CalendarUnknownOp operation,
    OperationCheck check,
  ) async {
    await run('checkOperation', check.name);
    return resolved;
  }
}

MailAccount anAccount({
  int id = 1,
  String name = 'Работа',
  bool archived = false,
  bool enabled = true,
}) => MailAccount(
  id: id,
  provider: 'imap',
  displayName: name,
  sender: 'me$id@mail.ru',
  archived: archived,
  enabled: enabled,
);

MailAccountDraft anAccountDraft({String sender = 'me@mail.ru'}) =>
    MailAccountDraft.fromForm(
      sender: sender,
      displayName: 'Почта',
      imapHost: 'imap.mail.ru',
      imapPort: '993',
      smtpHost: 'smtp.mail.ru',
      smtpPort: '465',
      syncIntervalSeconds: 120,
    );

class FakeAccounts with Scripted implements MailAccountRepository {
  List<MailAccount> items = [anAccount()];
  bool connectionOk = true;

  @override
  Future<List<MailAccount>> list({bool includeArchived = false}) async {
    await run('list');
    return items;
  }

  @override
  Future<MailAccount> create(MailAccountDraft draft) async {
    await run('create', draft.sender);
    return anAccount(id: 5);
  }

  @override
  Future<MailAccount> update(int id, MailAccountDraft draft) async {
    await run('update', id);
    return anAccount(id: id);
  }

  @override
  Future<void> setEnabled(int id, {required bool enabled}) =>
      run('setEnabled', '$id=$enabled');
  @override
  Future<void> makeDefault(int id) => run('makeDefault', id);
  @override
  Future<void> archive(int id) => run('archive', id);
  @override
  Future<void> purge(int id) => run('purge', id);
  @override
  Future<void> requestSync(int id) => run('requestSync', id);

  @override
  Future<ConnectionTestResult> testConnection(int id) async {
    await run('testConnection', id);
    final result = ConnectionEndpointResult(tested: true, ok: connectionOk);
    return ConnectionTestResult(
      accountId: id,
      ok: connectionOk,
      imap: result,
      smtp: result,
    );
  }
}

DurableJob aJob({int id = 1, String status = 'running'}) =>
    DurableJob(id: id, kind: 'sync', status: status);

class FakeJobs with Scripted implements JobRepository {
  JobsSnapshot current = JobsSnapshot(
    jobs: [aJob()],
    counts: const {'running': 2, 'dead': 1},
    retries: 0,
    lastStartedAtMs: 0,
  );

  @override
  Future<JobsSnapshot> snapshot({String? status}) async {
    await run('snapshot', status);
    return current;
  }

  @override
  Future<(DurableJob, List<JobAttempt>)> detail(int id) async {
    await run('detail', id);
    return (aJob(id: id), const <JobAttempt>[]);
  }

  @override
  Future<List<WorkerInfo>> workers() async => const [];
  @override
  Future<List<OutboxDelivery>> deliveries() async => const [];
  @override
  Future<void> cancel(int id) => run('cancel', id);
}

class FakeSettings with Scripted implements SettingsRepository {
  UserSettings current = UserSettings();
  SettingsPatch? patch;

  @override
  Future<UserSettings> load() async {
    final answer = current;
    await run('load');
    return answer;
  }

  @override
  Future<UserSettings> save(
    SettingsPatch patch, {
    required int expectedVersion,
  }) async {
    this.patch = patch;
    await run('save', expectedVersion);
    return current = UserSettings(
      version: expectedVersion + 1,
      onboardingCompleted:
          patch.onboardingCompleted ?? current.onboardingCompleted,
    );
  }
}

class FakeAuth with Scripted implements AuthRepository {
  @override
  String serverAddress = 'https://gw';
  @override
  bool sessionBelongsToServer = false;
  void Function()? lost;
  String? savedLogin = 'daniyal';
  bool initialized = true;

  @override
  set onSessionLost(void Function()? handler) => lost = handler;
  @override
  void useServer(String address) => serverAddress = address;

  @override
  Future<SetupStatus> setupStatus() async {
    await run('setupStatus');
    return SetupStatus(
      initialized: initialized,
      multiUserEnabled: false,
      version: '',
    );
  }

  @override
  Future<String> signIn({
    required String login,
    required String password,
  }) async {
    await run('signIn', login);
    return login;
  }

  @override
  Future<String> createOwner({
    required String login,
    required String password,
    required String setupCode,
  }) async {
    await run('createOwner', '$login $setupCode');
    return login;
  }

  @override
  Future<void> remember() => run('remember');
  @override
  Future<String> identify() async {
    await run('identify');
    return savedLogin!;
  }

  @override
  Future<String?> restore() async {
    await run('restore');
    return savedLogin;
  }

  @override
  Future<void> signOut() => run('signOut');
  @override
  Future<void> signOutEverywhere() => run('signOutEverywhere');
  @override
  Future<void> forget() => run('forget');
  @override
  Future<List<SessionInfo>> sessions() async {
    await run('sessions');
    return [aSession()];
  }

  @override
  Future<void> revokeSession(int id) => run('revokeSession', id);
  @override
  Future<void> changePassword({
    required String current,
    required String next,
  }) => run('changePassword');
}

SessionInfo aSession({int id = 1, bool current = false}) => SessionInfo(
  id: id,
  deviceLabel: 'Телефон',
  createdAt: null,
  expiresAt: null,
  current: current,
);

class FakeSystem with Scripted implements SystemRepository {
  @override
  Future<Map<String, String>> status() async {
    await run('status');
    return {'core': 'ok'};
  }

  @override
  Future<BackupStatus> backup() async {
    await run('backup');
    return BackupStatus(
      version: '',
      schemaVersion: 1,
      accountsActive: 0,
      accountsArchived: 0,
      messagesCount: 0,
      outboxEvents: 0,
      activeJobs: 0,
      deadJobs: 0,
      backupCommand: '',
      restoreCommand: '',
    );
  }

  @override
  Future<Map<String, dynamic>> exportMetadata() async {
    await run('export');
    return {'version': 1};
  }
}

class FakeTelegram with Scripted implements TelegramRepository {
  TelegramStatus? current = TelegramStatus(configured: true);

  @override
  Future<TelegramStatus?> status() async {
    final answer = current;
    await run('status');
    return answer;
  }

  @override
  Future<TelegramLinkToken> createLink() async {
    await run('createLink');
    return TelegramLinkToken(code: 'ABC');
  }

  @override
  Future<void> unlink() => run('unlink');
}

/// Лента, в которую тест сам кладёт порции.
class FakeFeed with Scripted implements EventFeed {
  EventBatch start = const EventBatch(lastId: 0, durable: true);
  final _batches = StreamController<EventBatch>();
  late final _queue = StreamIterator(_batches.stream);

  void push(EventBatch batch) => _batches.add(batch);

  @override
  Future<EventBatch> tail({CancelToken? cancelToken}) async {
    await run('tail');
    return start;
  }

  @override
  Future<EventBatch> after(int lastId, {CancelToken? cancelToken}) async {
    await run('after', lastId);
    await _queue.moveNext();
    return _queue.current;
  }

  @override
  Future<void> acknowledge(int lastId) => run('ack', lastId);
}

class FakeCursors implements EventCursorStore {
  int? cursor;
  int? pending;

  @override
  Future<int?> readCursor() async => cursor;
  @override
  Future<int?> readPendingAck() async => pending;
  @override
  Future<void> saveCursor(int lastId) async => cursor = lastId;
  @override
  Future<void> savePendingAck(int? lastId) async => pending = lastId;
}

class FakeNotifier implements Notifier {
  void Function(int id)? tap;
  final shown = <String>[];
  @override
  bool needsPermission = false;

  @override
  set onTap(void Function(int id)? handler) => tap = handler;
  @override
  Future<void> init() async {}
  @override
  Future<void> askPermission() async => needsPermission = false;
  @override
  Future<void> show({
    required int id,
    required String title,
    String body = '',
  }) async => shown.add('$id: $title — $body');
}
