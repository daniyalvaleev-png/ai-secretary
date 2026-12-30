import 'email.dart';

/// Разделы входящих. Имена совпадают с параметром `category` сервера.
enum MailCategory {
  waiting,
  all,
  drafts,
  urgent,
  sent,
  spam;

  static const _drafts = {'drafting', 'draft_ready', 'draft_failed'};
  static const _sent = {'sent', 'sending', 'send_unknown'};

  /// То же правило, что на сервере. Нужно для старых серверов, которые отдают
  /// весь список без отбора.
  bool contains(Email email) => switch (this) {
    waiting => email.needsDecision || email.busy,
    all => true,
    drafts => _drafts.contains(email.status),
    urgent => email.isUrgent && email.status != 'spam',
    sent => _sent.contains(email.status),
    spam => email.status == 'spam',
  };
}
