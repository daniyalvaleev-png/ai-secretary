/// Вложение письма из GET /api/emails/{uid}
class EmailAttachment {
  EmailAttachment({
    required this.id,
    required this.filename,
    required this.contentType,
    required this.sizeBytes,
    this.sha256 = '',
    this.disposition = 'attachment',
    this.blockedReason = '',
    this.downloadable = false,
  });

  final int id;
  final String filename;
  final String contentType;
  final int sizeBytes;
  final String sha256;
  final String disposition;
  final String blockedReason;
  final bool downloadable;
}

class MailAuthResults {
  MailAuthResults({
    this.trusted = false,
    this.source = 'none',
    this.authServId = '',
    this.spf = '',
    this.dkim = '',
    this.dmarc = '',
    this.cryptographicallyVerified = false,
    this.warning = '',
  });

  final bool trusted;
  final String source;
  final String authServId;
  final String spf;
  final String dkim;
  final String dmarc;
  final bool cryptographicallyVerified;
  final String warning;
}

class EmailCounts {
  EmailCounts({
    this.waiting = 0,
    this.all = 0,
    this.drafts = 0,
    this.urgent = 0,
    this.sent = 0,
    this.spam = 0,
    this.unread = 0,
    this.sendUnknown = 0,
    this.calendarUnknown = 0,
  });

  final int waiting;
  final int all;
  final int drafts;
  final int urgent;
  final int sent;
  final int spam;
  final int unread;
  final int sendUnknown;
  final int calendarUnknown;
}

/// Страница списка писем.
class EmailBatch {
  EmailBatch({
    required this.items,
    this.nextCursor = '',
    this.hasMore = false,
    this.totalMatching = 0,
    this.counts,
  });

  final List<Email> items;
  final String nextCursor;
  final bool hasMore;
  final int totalMatching;
  final EmailCounts? counts;
}

class SentCheckResult {
  SentCheckResult({
    this.checked = false,
    this.supported = false,
    this.found = false,
    this.resolved = false,
    this.folder = '',
    this.detail = '',
    this.message,
  });

  final bool checked;
  final bool supported;
  final bool found;
  final bool resolved;
  final String folder;
  final String detail;
  final Email? message;
}

class CalendarReconcileResult {
  CalendarReconcileResult({
    this.verified = false,
    this.found = false,
    this.resolved = false,
    this.nextHint = '',
    this.message,
  });

  final bool verified;
  final bool found;
  final bool resolved;
  final String nextHint;
  final Email? message;
}

/// Письмо — ровно то, что отдаёт GET /api/emails/{uid}
class Email {
  Email({
    required this.uid,
    this.accountId = 0,
    this.revision = 1,
    this.analysisStatus = 'done',
    required this.from,
    required this.subject,
    required this.body,
    required this.receivedAt,
    required this.urgency,
    required this.suggestedAction,
    required this.status,
    required this.draft,
    required this.suspicious,
    required this.suspicionReason,
    required this.meetingTitle,
    required this.meetingStart,
    required this.meetingEnd,
    required this.calendarNote,
    required this.calendarEventId,
    this.calendarStatus = '',
    this.isUnread = false,
    this.remoteDeleted = false,
    this.attachmentCount = 0,
    this.attachments = const [],
    this.authResults,
  });

  final int uid;
  final int accountId;
  final int revision;
  final String analysisStatus;
  final String from;
  final String subject;
  final String body;
  final DateTime? receivedAt;
  final String urgency;
  final String suggestedAction;
  final String status;
  final String draft;
  final bool suspicious;
  final String suspicionReason;
  final String meetingTitle;
  final String meetingStart;
  final String meetingEnd;
  final String calendarNote;
  final String calendarEventId;
  final String calendarStatus;
  final bool isUnread;
  final bool remoteDeleted;
  final int attachmentCount;
  final List<EmailAttachment> attachments;
  final MailAuthResults? authResults;

  /// Ход за владельцем: письмо ждёт решения, черновик ждёт отправки или требуется сверка
  bool get needsDecision =>
      const {
        'pending',
        'draft_ready',
        'draft_failed',
        'send_unknown',
      }.contains(status) ||
      calendarStatus == 'unknown';

  /// Сервер сейчас что-то делает — экран письма сам перечитывает его, пока статус не сменится
  bool get busy => status == 'drafting' || status == 'sending';

  bool get isUrgent {
    final u = urgency.toLowerCase().trim();
    return u.startsWith('высок') ||
        u.startsWith('срочн') ||
        u == 'high' ||
        u == 'urgent';
  }

  bool get hasDraft =>
      draft.trim().isNotEmpty ||
      status == 'draft_ready' ||
      status == 'drafting';

  /// Ответ можно править: письмо ещё не ушло и сервер над ним не работает.
  bool get draftEditable =>
      const {'pending', 'draft_ready', 'draft_failed'}.contains(status);

  bool get calendarUnknown => calendarStatus == 'unknown';

  bool get canAddToCalendar =>
      meetingStart.isNotEmpty &&
      calendarEventId.isEmpty &&
      calendarStatus != 'unknown' &&
      calendarStatus != 'adding';
}

/// Подписанный сервером предпросмотр отправки из GET /api/emails/{id}/preview
class MailPreview {
  MailPreview({
    required this.messageId,
    required this.accountId,
    required this.revision,
    required this.from,
    required this.to,
    required this.subject,
    required this.draft,
    required this.previewToken,
  });

  final int messageId;
  final int accountId;
  final int revision;
  final String from;
  final String to;
  final String subject;
  final String draft;
  final String previewToken;
}
