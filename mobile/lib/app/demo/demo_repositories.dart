import 'dart:typed_data';

import '../../entities/app_event/app_event.dart';
import '../../entities/calendar_event/calendar_event.dart';
import '../../entities/email/email.dart';
import '../../entities/job/job.dart';
import '../../entities/mail_account/mail_account.dart';
import '../../entities/session/session.dart';
import '../../entities/system/system.dart';
import '../../entities/telegram/telegram.dart';
import '../../entities/user_settings/user_settings.dart';
import '../../shared/core/cancel_token.dart';
import '../../shared/notifications/notifier.dart';
import 'demo_data.dart';
import 'demo_server.dart';

/// Действие, которому для показа нужен настоящий сервер.
Never _needsServer() =>
    throw const DemoFailure('В демо это недоступно: нужен настоящий сервер');

class DemoAuthRepository implements AuthRepository {
  DemoAuthRepository(this._server);

  final DemoServer _server;

  @override
  String get serverAddress => 'demo';
  @override
  void useServer(String address) {}
  @override
  bool get sessionBelongsToServer => false;
  @override
  set onSessionLost(void Function()? handler) {}

  @override
  Future<SetupStatus> setupStatus() async =>
      SetupStatus(initialized: true, multiUserEnabled: false, version: 'demo');
  @override
  Future<String> signIn({
    required String login,
    required String password,
  }) async => demoLogin;
  @override
  Future<String> createOwner({
    required String login,
    required String password,
    required String setupCode,
  }) async => demoLogin;
  @override
  Future<void> remember() async {}
  @override
  Future<String> identify() async => demoLogin;
  @override
  Future<String?> restore() async => demoLogin;
  @override
  Future<void> signOut() async {}
  @override
  Future<void> signOutEverywhere() async {}
  @override
  Future<void> forget() async => _server.stop();

  @override
  Future<List<SessionInfo>> sessions() async => [
    SessionInfo(
      id: 1,
      deviceLabel: 'Демо',
      createdAt: null,
      expiresAt: null,
      current: true,
    ),
  ];
  @override
  Future<void> revokeSession(int id) async {}
  @override
  Future<void> changePassword({
    required String current,
    required String next,
  }) async => _needsServer();
}

class DemoSettingsRepository implements SettingsRepository {
  DemoSettingsRepository(this._server);

  final DemoServer _server;

  @override
  Future<UserSettings> load() async => _server.settings;

  @override
  Future<UserSettings> save(
    SettingsPatch patch, {
    required int expectedVersion,
  }) async {
    final s = _server.settings;
    return _server.settings = UserSettings(
      version: s.version + 1,
      displayName: patch.displayName ?? s.displayName,
      themeMode: patch.themeMode ?? s.themeMode,
      onboardingCompleted: patch.onboardingCompleted ?? s.onboardingCompleted,
      language: patch.language ?? s.language,
      timezone: patch.timezone ?? s.timezone,
      defaultSyncIntervalSeconds:
          patch.defaultSyncIntervalSeconds ?? s.defaultSyncIntervalSeconds,
      notificationsEnabled:
          patch.notificationsEnabled ?? s.notificationsEnabled,
      urgentOnly: patch.urgentOnly ?? s.urgentOnly,
      quietHoursEnabled: patch.quietHoursEnabled ?? s.quietHoursEnabled,
      quietHoursStart: patch.quietHoursStart ?? s.quietHoursStart,
      quietHoursEnd: patch.quietHoursEnd ?? s.quietHoursEnd,
      autoAnalyze: patch.autoAnalyze ?? s.autoAnalyze,
      replyTone: patch.replyTone ?? s.replyTone,
      signature: patch.signature ?? s.signature,
      autoSyncEnabled: patch.autoSyncEnabled ?? s.autoSyncEnabled,
      extractMeetings: patch.extractMeetings ?? s.extractMeetings,
      accountsTotal: s.accountsTotal,
      accountsEnabled: s.accountsEnabled,
    );
  }
}

class DemoEmailRepository implements EmailRepository {
  DemoEmailRepository(this._server);

  final DemoServer _server;

  @override
  Future<EmailBatch> page(EmailQuery query) async {
    final text = query.text.toLowerCase();
    final items =
        _server.emails.values
            .where(query.category.contains)
            .where(
              (e) => '${e.from}\n${e.subject}\n${e.body}'
                  .toLowerCase()
                  .contains(text),
            )
            .toList()
          ..sort((a, b) => b.receivedAt!.compareTo(a.receivedAt!));
    return EmailBatch(
      items: items,
      totalMatching: items.length,
      counts: await counts(),
    );
  }

  @override
  Future<EmailCounts> counts({int? accountId}) async {
    int count(MailCategory category) =>
        _server.emails.values.where(category.contains).length;
    return EmailCounts(
      waiting: count(MailCategory.waiting),
      all: count(MailCategory.all),
      drafts: count(MailCategory.drafts),
      urgent: count(MailCategory.urgent),
      sent: count(MailCategory.sent),
      spam: count(MailCategory.spam),
    );
  }

  @override
  Future<Email> get(int uid) async => _server.email(uid);
  @override
  Future<Email> act(int uid, EmailAction action) async =>
      _server.act(uid, action);
  @override
  Future<Email> saveDraft(
    int uid,
    String text, {
    required int expectedRevision,
  }) async => _server.saveDraft(uid, text, expectedRevision);

  @override
  Future<MailPreview> preview(int uid) async {
    final email = _server.email(uid);
    return MailPreview(
      messageId: uid,
      accountId: email.accountId,
      revision: email.revision,
      from: _server.account(email.accountId).sender,
      to: senderAddress(email.from),
      subject: 'Re: ${email.subject}',
      draft: email.draft,
      previewToken: 'demo',
    );
  }

  @override
  Future<Email> send(int uid, {required String previewToken}) async =>
      _server.send(uid);
  @override
  Future<SentCheckResult> checkSentFolder(
    int uid, {
    required int revision,
  }) async => _needsServer();
  @override
  Future<Email> resolveSend(
    int uid,
    SendResolution resolution, {
    required int revision,
  }) async => _needsServer();
  @override
  Future<CalendarReconcileResult> checkMeeting(
    int uid,
    MeetingCheck check, {
    required int revision,
  }) async => _needsServer();
  @override
  Future<Uint8List> downloadAttachment(
    int uid,
    EmailAttachment attachment,
  ) async => _needsServer();
}

/// Правки живут, пока открыт показ.
class DemoLocalDrafts implements LocalDrafts {
  final _drafts = <int, LocalDraft>{};

  @override
  Future<LocalDraft?> read(int uid, {required int accountId}) async =>
      _drafts[uid];
  @override
  Future<void> write(
    int uid,
    LocalDraft draft, {
    required int accountId,
  }) async => _drafts[uid] = draft;
  @override
  Future<void> clear(int uid) async => _drafts.remove(uid);
  @override
  Future<void> clearAccount(int accountId) async => _drafts.clear();
  @override
  Future<String?> readLegacy(int uid, {required int accountId}) async => null;
  @override
  Future<void> adoptLegacy(
    int uid,
    String text, {
    required int accountId,
  }) async {}
}

class DemoCalendarRepository implements CalendarRepository {
  DemoCalendarRepository(this._server);

  final DemoServer _server;
  int _created = 0;

  @override
  Future<List<CalendarEvent>> events({String? from, String? to}) async =>
      _server.calendar
          .where((e) => to == null || dayOf(e.start).compareTo(to) <= 0)
          .toList();

  CalendarEvent _event(String id, CalendarEventDraft draft, int revision) =>
      CalendarEvent(
        id: id,
        title: draft.title,
        start: draft.start,
        end: draft.end,
        weekday: '',
        description: draft.description,
        revision: revision,
      );

  @override
  Future<CalendarEvent> create(
    CalendarEventDraft draft, {
    required String timezone,
  }) => _save(_event('demo-${++_created}', draft, 1), draft);

  @override
  Future<CalendarEvent> update(
    String id,
    CalendarEventDraft draft, {
    required int expectedRevision,
  }) => _save(_event(id, draft, expectedRevision + 1), draft);

  Future<CalendarEvent> _save(
    CalendarEvent event,
    CalendarEventDraft draft,
  ) async {
    final found = await conflicts(
      start: event.start,
      end: event.end,
      excludeEventId: event.id,
    );
    if (found.hasConflicts && !draft.allowConflicts) {
      throw const DemoFailure(
        'Время пересекается с другим событием. Проверьте конфликты',
        isConflict: true,
      );
    }
    _server.saveEvent(event);
    return event;
  }

  @override
  Future<void> delete(String id) async => _server.deleteEvent(id);

  @override
  Future<CalendarConflictResult> conflicts({
    required String start,
    required String end,
    String? excludeEventId,
  }) async {
    // Даты в одном формате, поэтому их порядок совпадает с порядком строк.
    final found = _server.calendar
        .where((e) => e.id != excludeEventId)
        .where((e) => e.start.compareTo(end) < 0 && start.compareTo(e.end) < 0)
        .toList();
    return CalendarConflictResult(
      hasConflicts: found.isNotEmpty,
      conflicts: found,
    );
  }

  @override
  Future<List<FreeSlot>> freeSlots({
    required String date,
    int durationMinutes = 60,
  }) async => [
    FreeSlot(start: '$date 12:00', end: '$date 13:00'),
    FreeSlot(start: '$date 16:00', end: '$date 17:00'),
  ];

  @override
  Future<List<CalendarUnknownOp>> unknownOperations() async => const [];
  @override
  Future<bool> checkOperation(
    CalendarUnknownOp operation,
    OperationCheck check,
  ) async => _needsServer();
}

class DemoMailAccountRepository implements MailAccountRepository {
  DemoMailAccountRepository(this._server);

  final DemoServer _server;

  @override
  Future<List<MailAccount>> list({bool includeArchived = false}) async => [
    ..._server.accounts,
  ];
  @override
  Future<MailAccount> create(MailAccountDraft draft) async => _needsServer();
  @override
  Future<MailAccount> update(int id, MailAccountDraft draft) async =>
      _needsServer();

  @override
  Future<void> setEnabled(int id, {required bool enabled}) async {
    final a = _server.account(id);
    _server.replaceAccount(
      MailAccount(
        id: a.id,
        provider: a.provider,
        displayName: a.displayName,
        sender: a.sender,
        enabled: enabled,
        isDefault: a.isDefault,
        imapHost: a.imapHost,
        imapUsername: a.imapUsername,
        hasImapPassword: a.hasImapPassword,
        smtpHost: a.smtpHost,
        smtpUsername: a.smtpUsername,
        hasSmtpPassword: a.hasSmtpPassword,
        sync: AccountSyncState(
          status: enabled ? 'idle' : 'disabled',
          syncedMessages: a.sync.syncedMessages,
        ),
      ),
    );
  }

  @override
  Future<void> makeDefault(int id) async {}
  @override
  Future<void> archive(int id) async => _needsServer();
  @override
  Future<void> purge(int id) async => _needsServer();
  @override
  Future<ConnectionTestResult> testConnection(int id) async {
    final ok = ConnectionEndpointResult(tested: true, ok: true);
    return ConnectionTestResult(accountId: id, ok: true, imap: ok, smtp: ok);
  }

  @override
  Future<void> requestSync(int id) async {}
}

class DemoJobRepository implements JobRepository {
  DemoJobRepository({DateTime Function() now = DateTime.now})
    : _jobs = demoJobs(now());

  final List<DurableJob> _jobs;

  @override
  Future<JobsSnapshot> snapshot({String? status}) async => JobsSnapshot(
    jobs: _jobs.where((j) => status == null || j.status == status).toList(),
    counts: {'completed': _jobs.length},
    retries: 0,
    lastStartedAtMs: _jobs.first.updatedAtMs,
  );
  @override
  Future<(DurableJob, List<JobAttempt>)> detail(int id) async {
    final job = _jobs.firstWhere((j) => j.id == id);
    return (
      job,
      [
        JobAttempt(
          attempt: 1,
          workerId: 'demo',
          startedAtMs: job.createdAtMs,
          finishedAtMs: job.updatedAtMs,
          outcome: 'ok',
          errorCode: '',
        ),
      ],
    );
  }

  @override
  Future<List<WorkerInfo>> workers() async => const [];
  @override
  Future<List<OutboxDelivery>> deliveries() async => const [];
  @override
  Future<void> cancel(int id) async => _needsServer();
}

class DemoSystemRepository implements SystemRepository {
  DemoSystemRepository(this._server);

  final DemoServer _server;

  @override
  Future<Map<String, String>> status() async => {'demo': 'ok'};
  @override
  Future<BackupStatus> backup() async => BackupStatus(
    version: 'demo',
    schemaVersion: 0,
    accountsActive: _server.accounts.length,
    accountsArchived: 0,
    messagesCount: _server.emails.length,
    outboxEvents: 0,
    activeJobs: 0,
    deadJobs: 0,
    backupCommand: '—',
    restoreCommand: '—',
  );
  @override
  Future<Map<String, dynamic>> exportMetadata() async => {
    'demo': true,
    'emails': _server.emails.length,
  };
}

class DemoTelegramRepository implements TelegramRepository {
  const DemoTelegramRepository();

  @override
  Future<TelegramStatus?> status() async => null;
  @override
  Future<TelegramLinkToken> createLink() async => _needsServer();
  @override
  Future<void> unlink() async => _needsServer();
}

class DemoEventFeed implements EventFeed {
  DemoEventFeed(this._server);

  final DemoServer _server;

  @override
  Future<EventBatch> tail({CancelToken? cancelToken}) async =>
      EventBatch(lastId: _server.start());
  @override
  Future<EventBatch> after(int lastId, {CancelToken? cancelToken}) async {
    final events = await _server.eventsAfter(lastId, cancelToken);
    return EventBatch(events: events, lastId: lastId + events.length);
  }

  @override
  Future<void> acknowledge(int lastId) async {}
}

/// Выдуманные письма в шторку телефона не попадают.
class SilentNotifier implements Notifier {
  const SilentNotifier();

  @override
  set onTap(void Function(int id)? handler) {}
  @override
  Future<void> init() async {}
  @override
  bool get needsPermission => false;
  @override
  Future<void> askPermission() async {}
  @override
  Future<void> show({
    required int id,
    required String title,
    String body = '',
  }) async {}
}
