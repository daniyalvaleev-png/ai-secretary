import '../../../shared/api/api_client.dart';
import '../../../shared/core/cancel_token.dart';
import '../model/event_feed.dart';
import 'app_event_dto.dart';

class HttpEventFeed implements EventFeed {
  HttpEventFeed(this._api);

  final ApiClient _api;

  @override
  Future<EventBatch> tail({CancelToken? cancelToken}) async => _batch(
    await _api.sendForMap('GET', '/api/events', cancelToken: cancelToken),
  );

  @override
  Future<EventBatch> after(int lastId, {CancelToken? cancelToken}) async =>
      _batch(
        await _api.sendForMap(
          'GET',
          '/api/events?after=$lastId',
          timeout: _api.longPollTimeout,
          cancelToken: cancelToken,
        ),
      );

  @override
  Future<void> acknowledge(int lastId) async {
    await _api.send('POST', '/api/events/ack', body: {'after': lastId});
  }

  EventBatch _batch(Map<String, dynamic> json) => EventBatch(
    events: (json['events'] as List)
        .map((e) => appEventFromJson(e as Map<String, dynamic>))
        .toList(),
    lastId: (json['last_id'] as num).toInt(),
    resyncRequired: json['resync_required'] as bool? ?? false,
    durable: json['durable'] == true,
  );
}
