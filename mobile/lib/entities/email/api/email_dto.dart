import '../model/email.dart';

EmailAttachment emailAttachmentFromJson(Map<String, dynamic> j) =>
    EmailAttachment(
      id: (j['id'] as num).toInt(),
      filename: j['filename'] as String? ?? 'attachment',
      contentType: j['content_type'] as String? ?? 'application/octet-stream',
      sizeBytes: (j['size_bytes'] as num?)?.toInt() ?? 0,
      sha256: j['sha256'] as String? ?? '',
      disposition: j['disposition'] as String? ?? 'attachment',
      blockedReason: j['blocked_reason'] as String? ?? '',
      downloadable: j['downloadable'] as bool? ?? false,
    );

MailAuthResults mailAuthResultsFromJson(Map<String, dynamic> j) =>
    MailAuthResults(
      trusted: j['trusted'] as bool? ?? false,
      source: j['source'] as String? ?? 'none',
      authServId: j['authserv_id'] as String? ?? '',
      spf: j['spf'] as String? ?? '',
      dkim: j['dkim'] as String? ?? '',
      dmarc: j['dmarc'] as String? ?? '',
      cryptographicallyVerified:
          j['cryptographically_verified'] as bool? ?? false,
      warning: j['warning'] as String? ?? '',
    );

EmailCounts emailCountsFromJson(Map<String, dynamic> j) => EmailCounts(
  waiting: (j['waiting'] as num?)?.toInt() ?? 0,
  all: (j['all'] as num?)?.toInt() ?? 0,
  drafts: (j['drafts'] as num?)?.toInt() ?? 0,
  urgent: (j['urgent'] as num?)?.toInt() ?? 0,
  sent: (j['sent'] as num?)?.toInt() ?? 0,
  spam: (j['spam'] as num?)?.toInt() ?? 0,
  unread: (j['unread'] as num?)?.toInt() ?? 0,
  sendUnknown: (j['send_unknown'] as num?)?.toInt() ?? 0,
  calendarUnknown: (j['calendar_unknown'] as num?)?.toInt() ?? 0,
);

SentCheckResult sentCheckResultFromJson(Map<String, dynamic> j) =>
    SentCheckResult(
      checked: j['checked'] as bool? ?? false,
      supported: j['supported'] as bool? ?? false,
      found: j['found'] as bool? ?? false,
      resolved: j['resolved'] as bool? ?? false,
      folder: j['folder'] as String? ?? '',
      detail: j['detail'] as String? ?? '',
      message: j['message'] is Map<String, dynamic>
          ? emailFromJson(j['message'] as Map<String, dynamic>)
          : null,
    );

CalendarReconcileResult calendarReconcileResultFromJson(
  Map<String, dynamic> j,
) => CalendarReconcileResult(
  verified: j['verified'] as bool? ?? false,
  found: j['found'] as bool? ?? false,
  resolved: j['resolved'] as bool? ?? false,
  nextHint: j['next_hint'] as String? ?? '',
  message: j['message'] is Map<String, dynamic>
      ? emailFromJson(j['message'] as Map<String, dynamic>)
      : null,
);

Email emailFromJson(Map<String, dynamic> j) => Email(
  uid: (j['id'] ?? j['uid']) as int,
  accountId: (j['account_id'] as num?)?.toInt() ?? 0,
  revision: (j['revision'] as num?)?.toInt() ?? 1,
  analysisStatus: j['analysis_status'] as String? ?? 'done',
  from: j['from'] as String? ?? '',
  subject: j['subject'] as String? ?? '',
  body: j['body'] as String? ?? '',
  receivedAt: DateTime.tryParse(j['received_at'] as String? ?? '')?.toLocal(),
  urgency: j['urgency'] as String? ?? '',
  suggestedAction: j['suggested_action'] as String? ?? '',
  status: j['status'] as String? ?? '',
  draft: j['draft'] as String? ?? '',
  suspicious: j['suspicious'] as bool? ?? false,
  suspicionReason: j['suspicion_reason'] as String? ?? '',
  meetingTitle: j['meeting_title'] as String? ?? '',
  meetingStart: j['meeting_start'] as String? ?? '',
  meetingEnd: j['meeting_end'] as String? ?? '',
  calendarNote: j['calendar_note'] as String? ?? '',
  calendarEventId: j['calendar_event_id'] as String? ?? '',
  calendarStatus: j['calendar_status'] as String? ?? '',
  isUnread: j['is_unread'] as bool? ?? false,
  remoteDeleted: j['remote_deleted'] as bool? ?? false,
  attachmentCount: (j['attachment_count'] as num?)?.toInt() ?? 0,
  attachments: ((j['attachments'] as List?) ?? const [])
      .whereType<Map<String, dynamic>>()
      .map(emailAttachmentFromJson)
      .toList(),
  authResults: j['auth_results'] is Map<String, dynamic>
      ? mailAuthResultsFromJson(j['auth_results'] as Map<String, dynamic>)
      : null,
);

MailPreview mailPreviewFromJson(Map<String, dynamic> j) => MailPreview(
  messageId: (j['message_id'] as num).toInt(),
  accountId: (j['account_id'] as num? ?? 0).toInt(),
  revision: (j['revision'] as num? ?? 1).toInt(),
  from: j['from'] as String? ?? '',
  to: j['to'] as String? ?? '',
  subject: j['subject'] as String? ?? '',
  draft: j['draft'] as String? ?? '',
  previewToken: j['preview_token'] as String? ?? '',
);

List<Email> emailsFromJson(List<dynamic> list) =>
    list.map((e) => emailFromJson(e as Map<String, dynamic>)).toList();

EmailBatch emailBatchFromJson(Map<String, dynamic> j) {
  final items = emailsFromJson((j['items'] as List?) ?? const []);
  final counts = j['counts'];
  return EmailBatch(
    items: items,
    nextCursor: j['next_cursor'] as String? ?? '',
    hasMore: j['has_more'] as bool? ?? false,
    totalMatching: (j['total_matching'] as num?)?.toInt() ?? items.length,
    counts: counts is Map<String, dynamic> ? emailCountsFromJson(counts) : null,
  );
}
