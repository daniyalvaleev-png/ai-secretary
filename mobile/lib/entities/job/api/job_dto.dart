import '../model/job.dart';

DurableJob durableJobFromJson(Map<String, dynamic> j) => DurableJob(
  id: (j['id'] as num).toInt(),
  accountId: (j['account_id'] as num?)?.toInt() ?? 0,
  messageId: (j['message_id'] as num?)?.toInt() ?? 0,
  kind: j['kind'] as String? ?? '',
  priority: (j['priority'] as num?)?.toInt() ?? 0,
  status: j['status'] as String? ?? '',
  attempts: (j['attempts'] as num?)?.toInt() ?? 0,
  maxAttempts: (j['max_attempts'] as num?)?.toInt() ?? 1,
  runAtMs: (j['run_at_ms'] as num?)?.toInt() ?? 0,
  leaseUntilMs: (j['lease_until_ms'] as num?)?.toInt() ?? 0,
  workerId: j['worker_id'] as String? ?? '',
  cancelRequested: j['cancel_requested'] as bool? ?? false,
  errorCode: j['error_code'] as String? ?? '',
  createdAtMs: (j['created_at_ms'] as num?)?.toInt() ?? 0,
  updatedAtMs: (j['updated_at_ms'] as num?)?.toInt() ?? 0,
);

JobAttempt jobAttemptFromJson(Map<String, dynamic> j) => JobAttempt(
  attempt: (j['attempt'] as num?)?.toInt() ?? 1,
  workerId: j['worker_id'] as String? ?? '',
  startedAtMs: (j['started_at_ms'] as num?)?.toInt() ?? 0,
  finishedAtMs: (j['finished_at_ms'] as num?)?.toInt() ?? 0,
  outcome: j['outcome'] as String? ?? '',
  errorCode: j['error_code'] as String? ?? '',
);

WorkerInfo workerInfoFromJson(Map<String, dynamic> j) => WorkerInfo(
  jobId: (j['job_id'] as num?)?.toInt() ?? 0,
  workerId: j['worker_id'] as String? ?? '',
  leaseUntilMs: (j['lease_until_ms'] as num?)?.toInt() ?? 0,
  heartbeatAtMs: (j['heartbeat_at_ms'] as num?)?.toInt() ?? 0,
  expired: j['expired'] as bool? ?? false,
);

JobsSnapshot jobsSnapshotFromJson(Map<String, dynamic> j) {
  final rawCounts = j['counts'] as Map<String, dynamic>? ?? const {};
  final counts = <String, int>{
    for (final e in rawCounts.entries) e.key: (e.value as num).toInt(),
  };
  return JobsSnapshot(
    jobs: ((j['jobs'] as List?) ?? const [])
        .map((e) => durableJobFromJson(e as Map<String, dynamic>))
        .toList(),
    counts: counts,
    retries: (j['retries'] as num?)?.toInt() ?? 0,
    lastStartedAtMs: (j['last_started_at_ms'] as num?)?.toInt() ?? 0,
  );
}

OutboxDelivery outboxDeliveryFromJson(Map<String, dynamic> j) => OutboxDelivery(
  eventId: (j['event_id'] as num?)?.toInt() ?? 0,
  status: j['status'] as String? ?? '',
  attempts: (j['attempts'] as num?)?.toInt() ?? 0,
  lastAttemptAt: (j['last_attempt_at'] as num?)?.toInt() ?? 0,
  ackedAt: (j['acked_at'] as num?)?.toInt() ?? 0,
);
