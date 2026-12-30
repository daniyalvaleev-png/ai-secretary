import '../../../shared/api/api_client.dart';
import '../model/job.dart';
import '../model/job_repository.dart';
import 'job_dto.dart';

class HttpJobRepository implements JobRepository {
  HttpJobRepository(this._api);

  final ApiClient _api;

  @override
  Future<JobsSnapshot> snapshot({String? status}) async => jobsSnapshotFromJson(
    await _api.sendForMap(
      'GET',
      status == null ? '/api/jobs' : '/api/jobs?status=$status',
    ),
  );

  @override
  Future<(DurableJob, List<JobAttempt>)> detail(int id) async {
    final data = await _api.sendForMap('GET', '/api/jobs/$id');
    return (
      durableJobFromJson(data['job'] as Map<String, dynamic>),
      _list(data['attempts'], jobAttemptFromJson),
    );
  }

  @override
  Future<List<WorkerInfo>> workers() async {
    final data = await _api.sendForMap('GET', '/api/jobs/workers');
    return _list(data['workers'], workerInfoFromJson);
  }

  @override
  Future<List<OutboxDelivery>> deliveries() async {
    final data = await _api.sendForMap('GET', '/api/events/deliveries');
    return _list(data['deliveries'], outboxDeliveryFromJson);
  }

  @override
  Future<void> cancel(int id) async {
    await _api.send('POST', '/api/jobs/$id/cancel');
  }

  static List<T> _list<T>(
    Object? items,
    T Function(Map<String, dynamic>) parse,
  ) => ((items as List?) ?? const [])
      .map((e) => parse(e as Map<String, dynamic>))
      .toList();
}
