import '../model/app_event.dart';

AppEvent appEventFromJson(Map<String, dynamic> j) => AppEvent(
  id: (j['id'] as num).toInt(),
  type: j['type'] as String? ?? '',
  uid: (j['uid'] as num? ?? 0).toInt(),
  accountId: (j['account_id'] as num? ?? 0).toInt(),
  from: j['from'] as String? ?? '',
  subject: j['subject'] as String? ?? '',
  status: j['status'] as String? ?? '',
  text: j['text'] as String? ?? '',
  important: j['important'] as bool? ?? false,
);
