/// Событие из ленты GET /api/events
class AppEvent {
  AppEvent({
    required this.id,
    required this.type,
    required this.uid,
    this.accountId = 0,
    this.from = '',
    this.subject = '',
    this.status = '',
    this.text = '',
    this.important = false,
  });

  AppEvent.resync() : this(id: 0, type: 'resync', uid: 0);

  final int id;
  final String type;
  final int uid;
  final int accountId;
  final String from;
  final String subject;
  final String status;
  final String text;
  final bool important;
}
