import 'dart:async';

import '../../../entities/job/job.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';
import '../../../shared/i18n/l10n.dart';

/// Фоновые задачи сервера и доставка событий. Пока экран открыт, данные
/// обновляются сами.
class JobsController extends Controller {
  JobsController(this._jobs, {required this.onCounts, required this.onNotice});

  static const _refreshEvery = Duration(seconds: 10);
  static const _eventDelay = Duration(milliseconds: 300);

  final JobRepository _jobs;
  final void Function(int active, int dead) onCounts;
  final void Function(Phrase notice) onNotice;

  JobsSnapshot? _snapshot;
  List<WorkerInfo> _workers = const [];
  List<OutboxDelivery> _deliveries = const [];
  String? _statusFilter;
  String? _error;
  bool _active = false;
  bool _openingDetail = false;
  int _request = 0;
  final Set<int> _cancelling = {};
  Timer? _autoRefresh;
  Timer? _eventRefresh;

  JobsSnapshot? get snapshot => _snapshot;
  List<WorkerInfo> get workers => _workers;
  List<OutboxDelivery> get deliveries => _deliveries;
  String? get statusFilter => _statusFilter;
  String? get error => _error;
  bool isCancelling(DurableJob job) => _cancelling.contains(job.id);

  /// Скрытый экран сервер не опрашивает.
  void setActive(bool active) {
    if (_active == active) return;
    _active = active;
    _autoRefresh?.cancel();
    _autoRefresh = null;
    if (!active) return;
    _autoRefresh = Timer.periodic(_refreshEvery, (_) => load());
    load();
  }

  void onServerEvent() {
    if (!_active) return;
    _eventRefresh ??= Timer(_eventDelay, () {
      _eventRefresh = null;
      if (_active) load();
    });
  }

  void selectStatus(String? status) {
    update(() => _statusFilter = status);
    load();
  }

  Future<void> load() async {
    final request = ++_request;
    try {
      final snapshotRequest = _jobs.snapshot(status: _statusFilter);
      final workersRequest = _jobs.workers();
      final deliveriesRequest = _jobs.deliveries();
      await Future.wait([snapshotRequest, workersRequest, deliveriesRequest]);
      final snapshot = await snapshotRequest;
      final workers = await workersRequest;
      final deliveries = await deliveriesRequest;
      if (isDisposed || request != _request) return;
      onCounts(snapshot.activeTotal, snapshot.count('dead'));
      update(() {
        _snapshot = snapshot;
        _workers = workers;
        _deliveries = deliveries;
        _error = null;
      });
    } on AppFailure catch (e) {
      if (request != _request || e.isSessionChanged) return;
      update(() => _error = e.message);
    }
  }

  Future<void> cancel(DurableJob job) async {
    if (isCancelling(job)) return;
    update(() => _cancelling.add(job.id));
    try {
      await _jobs.cancel(job.id);
      if (isDisposed) return;
      onNotice(
        Phrase(
          'Отмена задачи #${job.id} запрошена',
          'Cancellation requested for job #${job.id}',
        ),
      );
      load();
    } on AppFailure catch (e) {
      if (!isDisposed) onNotice(Phrase.plain(e.message));
    } finally {
      update(() => _cancelling.remove(job.id));
    }
  }

  /// `null`, если подробности уже открываются или сервер не ответил.
  Future<(DurableJob, List<JobAttempt>)?> openDetail(DurableJob job) async {
    if (_openingDetail) return null;
    _openingDetail = true;
    try {
      return await _jobs.detail(job.id);
    } on AppFailure catch (e) {
      if (!isDisposed) onNotice(Phrase.plain(e.message));
      return null;
    } finally {
      _openingDetail = false;
    }
  }

  @override
  void dispose() {
    _autoRefresh?.cancel();
    _eventRefresh?.cancel();
    super.dispose();
  }
}
