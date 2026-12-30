import 'dart:typed_data';

import 'email.dart';
import 'mail_category.dart';

/// Решение владельца по письму.
enum EmailAction { confirm, reject, skip, redraft, notSpam, addToCalendar }

/// Что на самом деле случилось с письмом, исход отправки которого неизвестен.
enum SendResolution { sent, notSent }

/// Сверка встречи, исход записи которой неизвестен.
enum MeetingCheck { verify, confirmAbsent }

/// Отбор писем для одного экрана списка.
class EmailQuery {
  const EmailQuery({
    this.category = MailCategory.all,
    this.accountId,
    this.text = '',
    this.cursor = '',
    this.limit = 40,
  });

  final MailCategory category;
  final int? accountId;
  final String text;
  final String cursor;
  final int limit;
}

abstract interface class EmailRepository {
  Future<EmailBatch> page(EmailQuery query);

  /// `null` — сервер старый и счётчиков не отдаёт.
  Future<EmailCounts?> counts({int? accountId});

  Future<Email> get(int uid);

  Future<Email> act(int uid, EmailAction action);

  /// [expectedRevision] — версия письма, которую видел пользователь.
  Future<Email> saveDraft(
    int uid,
    String text, {
    required int expectedRevision,
  });

  /// Подписанный сервером предпросмотр. Без него отправка невозможна.
  Future<MailPreview> preview(int uid);

  Future<Email> send(int uid, {required String previewToken});

  /// Ищет письмо в папке «Отправленные», ничего не меняя.
  Future<SentCheckResult> checkSentFolder(int uid, {required int revision});

  Future<Email> resolveSend(
    int uid,
    SendResolution resolution, {
    required int revision,
  });

  Future<CalendarReconcileResult> checkMeeting(
    int uid,
    MeetingCheck check, {
    required int revision,
  });

  /// Содержимое вложения с проверенным размером и контрольной суммой.
  Future<Uint8List> downloadAttachment(int uid, EmailAttachment attachment);
}
