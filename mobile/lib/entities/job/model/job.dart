class DurableJob {
  DurableJob({
    required this.id,
    this.accountId = 0,
    this.messageId = 0,
    required this.kind,
    this.priority = 0,
    required this.status,
    this.attempts = 0,
    this.maxAttempts = 1,
    this.runAtMs = 0,
    this.leaseUntilMs = 0,
    this.workerId = '',
    this.cancelRequested = false,
    this.errorCode = '',
    this.createdAtMs = 0,
    this.updatedAtMs = 0,
  });

  final int id;
  final int accountId;
  final int messageId;
  final String kind;
  final int priority;
  final String status;
  final int attempts;
  final int maxAttempts;
  final int runAtMs;
  final int leaseUntilMs;
  final String workerId;
  final bool cancelRequested;
  final String errorCode;
  final int createdAtMs;
  final int updatedAtMs;

  bool get canCancel =>
      !cancelRequested &&
      const {'pending', 'running', 'retrying'}.contains(status);
}

class JobAttempt {
  JobAttempt({
    required this.attempt,
    required this.workerId,
    required this.startedAtMs,
    required this.finishedAtMs,
    required this.outcome,
    required this.errorCode,
  });

  final int attempt;
  final String workerId;
  final int startedAtMs;
  final int finishedAtMs;
  final String outcome;
  final String errorCode;
}

class WorkerInfo {
  WorkerInfo({
    required this.jobId,
    required this.workerId,
    required this.leaseUntilMs,
    required this.heartbeatAtMs,
    required this.expired,
  });

  final int jobId;
  final String workerId;
  final int leaseUntilMs;
  final int heartbeatAtMs;
  final bool expired;
}

class JobsSnapshot {
  JobsSnapshot({
    required this.jobs,
    required this.counts,
    required this.retries,
    required this.lastStartedAtMs,
  });

  final List<DurableJob> jobs;
  final Map<String, int> counts;
  final int retries;
  final int lastStartedAtMs;

  int count(String status) => counts[status] ?? 0;
  int get activeTotal =>
      count('running') + count('pending') + count('retrying');
}

class OutboxDelivery {
  OutboxDelivery({
    required this.eventId,
    required this.status,
    required this.attempts,
    required this.lastAttemptAt,
    required this.ackedAt,
  });

  final int eventId;
  final String status;
  final int attempts;
  final int lastAttemptAt;
  final int ackedAt;
}
