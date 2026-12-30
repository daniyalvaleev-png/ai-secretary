import 'job.dart';

abstract interface class JobRepository {
  /// [status] — отбор списка задач. Счётчики всегда по всем задачам.
  Future<JobsSnapshot> snapshot({String? status});

  Future<(DurableJob, List<JobAttempt>)> detail(int id);

  Future<List<WorkerInfo>> workers();

  Future<List<OutboxDelivery>> deliveries();

  Future<void> cancel(int id);
}
