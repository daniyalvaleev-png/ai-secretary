import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../../shared/api/api_client.dart';
import '../../../shared/api/api_exception.dart';
import '../model/email.dart';
import '../model/email_repository.dart';
import 'email_dto.dart';

class HttpEmailRepository implements EmailRepository {
  HttpEmailRepository(this._api);

  static const _maxAttachmentBytes = 2 * 1024 * 1024;

  final ApiClient _api;

  @override
  Future<EmailBatch> page(EmailQuery query) async {
    final accountId = query.accountId ?? 0;
    final params = {
      'limit': '${query.limit}',
      'category': query.category.name,
      if (query.text.isNotEmpty) 'q': query.text,
      if (accountId > 0) 'account_id': '$accountId',
      if (query.cursor.isNotEmpty) 'cursor': query.cursor,
      'envelope': '1',
    };
    final response = await _api.sendRaw(
      'GET',
      '/api/emails?${Uri(queryParameters: params).query}',
    );
    final data = _api.decode(response);
    if (data is Map<String, dynamic>) return emailBatchFromJson(data);

    // Старые серверы отдают просто список, а разметку страниц — в заголовках.
    final items = emailsFromJson(data as List);
    final headers = response.headers;
    return EmailBatch(
      items: items,
      nextCursor: headers['x-next-cursor'] ?? '',
      hasMore: headers['x-has-more'] == '1',
      totalMatching:
          int.tryParse(headers['x-total-matching'] ?? '') ?? items.length,
    );
  }

  @override
  Future<EmailCounts?> counts({int? accountId}) async {
    final suffix = (accountId ?? 0) > 0 ? '?account_id=$accountId' : '';
    try {
      return emailCountsFromJson(
        await _api.sendForMap('GET', '/api/emails/counts$suffix'),
      );
    } on ApiException catch (e) {
      if (e.isNotFound) return null;
      rethrow;
    }
  }

  @override
  Future<Email> get(int uid) async =>
      emailFromJson(await _api.sendForMap('GET', '/api/emails/$uid'));

  @override
  Future<Email> act(int uid, EmailAction action) async {
    final data = await _api.sendForMap(
      'POST',
      '/api/emails/$uid/${_actionPath(action)}',
    );
    final message = data['message'];
    return emailFromJson(message is Map<String, dynamic> ? message : data);
  }

  static String _actionPath(EmailAction action) => switch (action) {
    EmailAction.confirm => 'confirm',
    EmailAction.reject => 'reject',
    EmailAction.skip => 'skip',
    EmailAction.redraft => 'redraft',
    EmailAction.notSpam => 'not_spam',
    EmailAction.addToCalendar => 'calendar',
  };

  @override
  Future<Email> saveDraft(
    int uid,
    String text, {
    required int expectedRevision,
  }) async => emailFromJson(
    await _api.sendForMap(
      'POST',
      '/api/emails/$uid/draft',
      body: {'draft': text, 'expected_revision': expectedRevision},
    ),
  );

  @override
  Future<MailPreview> preview(int uid) async => mailPreviewFromJson(
    await _api.sendForMap('GET', '/api/emails/$uid/preview'),
  );

  @override
  Future<Email> send(int uid, {required String previewToken}) async =>
      emailFromJson(
        await _api.sendForMap(
          'POST',
          '/api/emails/$uid/send',
          body: {'preview_token': previewToken},
        ),
      );

  @override
  Future<SentCheckResult> checkSentFolder(
    int uid, {
    required int revision,
  }) async => sentCheckResultFromJson(
    await _api.sendForMap(
      'POST',
      '/api/emails/$uid/reconcile',
      body: {
        'action': 'check_sent',
        'apply': false,
        'expected_revision': revision,
      },
    ),
  );

  @override
  Future<Email> resolveSend(
    int uid,
    SendResolution resolution, {
    required int revision,
  }) async => emailFromJson(
    await _api.sendForMap(
      'POST',
      '/api/emails/$uid/reconcile',
      body: {
        'resolution': switch (resolution) {
          SendResolution.sent => 'sent',
          SendResolution.notSent => 'draft_ready',
        },
        'expected_revision': revision,
      },
    ),
  );

  @override
  Future<CalendarReconcileResult> checkMeeting(
    int uid,
    MeetingCheck check, {
    required int revision,
  }) async => calendarReconcileResultFromJson(
    await _api.sendForMap(
      'POST',
      '/api/emails/$uid/calendar/reconcile',
      body: {
        'action': switch (check) {
          MeetingCheck.verify => 'verify',
          MeetingCheck.confirmAbsent => 'confirm_absent',
        },
        'apply': check == MeetingCheck.verify,
        'expected_revision': revision,
      },
    ),
  );

  @override
  Future<Uint8List> downloadAttachment(
    int uid,
    EmailAttachment attachment,
  ) async {
    if (!attachment.downloadable || attachment.blockedReason.isNotEmpty) {
      throw ApiException(403, 'Attachment blocked');
    }
    final response = await _api.sendRaw(
      'GET',
      '/api/emails/$uid/attachments/${attachment.id}',
    );
    if (response.statusCode >= 400) _api.decode(response);
    final data = response.bodyBytes;
    if (response.statusCode != 200 ||
        response.headers['content-type'] != 'application/octet-stream' ||
        data.isEmpty ||
        data.length > _maxAttachmentBytes ||
        data.length != attachment.sizeBytes) {
      throw ApiException(
        0,
        'Invalid attachment',
        kind: ApiErrorKind.invalidResponse,
      );
    }
    if (await _sha256(data) != attachment.sha256) {
      throw ApiException(
        0,
        'Attachment integrity check failed',
        kind: ApiErrorKind.invalidResponse,
      );
    }
    return data;
  }

  static Future<String> _sha256(Uint8List data) async {
    final hash = await Sha256().hash(data);
    return hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
