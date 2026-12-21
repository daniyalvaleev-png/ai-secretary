import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../l10n.dart';
import '../live.dart';
import '../models.dart';
import '../ui.dart';

/// Мониторинг Durable Jobs и Transactional Outbox:
/// счётчики статусов, активные воркеры, история попыток, понятные объяснения ошибок,
/// безопасная отмена задач и состояние доставок Outbox.
class JobsScreen extends StatefulWidget {
  const JobsScreen({
    super.key,
    required this.api,
    this.settings,
    this.live,
    this.onCountsChanged,
  });

  final ApiClient api;
  final UserSettings? settings;
  final LiveUpdates? live;
  final void Function(int active, int dead)? onCountsChanged;

  @override
  State<JobsScreen> createState() => _JobsScreenState();
}

class _JobsScreenState extends State<JobsScreen> {
  JobsSnapshot? _snapshot;
  List<WorkerInfo> _workers = const [];
  List<OutboxDelivery> _deliveries = const [];
  String? _statusFilter;
  bool _showDeliveries = false;
  String? _error;
  Timer? _autoRefresh;
  Timer? _refreshTimer;
  StreamSubscription<AppEvent>? _liveSub;

  @override
  void initState() {
    super.initState();
    _load();
    _autoRefresh = Timer.periodic(const Duration(seconds: 10), (_) => _load());
    _liveSub = widget.live?.stream.listen((_) {
      _refreshTimer ??= Timer(const Duration(milliseconds: 300), () {
        _refreshTimer = null;
        _load();
      });
    });
  }

  @override
  void dispose() {
    _autoRefresh?.cancel();
    _refreshTimer?.cancel();
    _liveSub?.cancel();
    super.dispose();
  }

  S get _s => S.fromLanguage(widget.settings?.language);

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        widget.api.jobs(status: _statusFilter),
        widget.api.workers(),
        widget.api.deliveries(),
      ]);
      if (!mounted) return;
      final snap = results[0] as JobsSnapshot;
      widget.onCountsChanged?.call(snap.activeTotal, snap.count('dead'));
      setState(() {
        _snapshot = snap;
        _workers = results[1] as List<WorkerInfo>;
        _deliveries = results[2] as List<OutboxDelivery>;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _cancelJob(DurableJob j) async {
    try {
      await widget.api.cancelJob(j.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _s.t(
              'Отмена задачи #${j.id} запрошена',
              'Cancellation requested for job #${j.id}',
            ),
          ),
        ),
      );
      _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _openDetail(DurableJob j) async {
    try {
      final (job, attempts) = await widget.api.jobDetail(j.id);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('#${job.id} · ${humanJobKind(job.kind, isEn: _s.isEn)}'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Pill(
                        label: humanJobStatus(job.status, isEn: _s.isEn),
                        bg: statusColors(context, job.status).$1,
                        fg: statusColors(context, job.status).$2,
                      ),
                      Pill(
                        label:
                            '${_s.t("Попытки", "Attempts")}: ${job.attempts}/${job.maxAttempts}',
                        bg: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest,
                        fg: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '${_s.t("Создана", "Created")}: ${formatEpochMs(job.createdAtMs)}\n'
                    '${_s.t("Обновлена", "Updated")}: ${formatEpochMs(job.updatedAtMs)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (job.errorCode.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    InlineAlert(
                      title: '${_s.t("Код", "Code")}: ${job.errorCode}',
                      message: humanErrorCode(job.errorCode, isEn: _s.isEn),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Text(
                    _s.t('История выполнения', 'Attempt history'),
                    style: Theme.of(context).textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  if (attempts.isEmpty)
                    Text(
                      _s.t('Попыток ещё не было', 'No attempts recorded yet'),
                      style: Theme.of(context).textTheme.bodySmall,
                    )
                  else
                    for (final a in attempts)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme
                                .surfaceContainerLow,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: Theme.of(context)
                                  .colorScheme
                                  .outlineVariant,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    '${_s.t("Попытка", "Attempt")} #${a.attempt}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13,
                                    ),
                                  ),
                                  const Spacer(),
                                  Pill(
                                    label: a.outcome,
                                    bg: statusColors(context, a.outcome).$1,
                                    fg: statusColors(context, a.outcome).$2,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${_s.t("Старт", "Started")}: ${formatEpochMs(a.startedAtMs)}'
                                '${a.finishedAtMs > 0 ? ' · ${_s.t("Финиш", "Finished")}: ${formatEpochMs(a.finishedAtMs)}' : ''}',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              if (a.errorCode.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    '${a.errorCode}: ${humanErrorCode(a.errorCode, isEn: _s.isEn)}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: statusColors(context, 'error').$2,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ),
          actions: [
            if (job.canCancel)
              OutlinedButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  _cancelJob(job);
                },
                child: Text(_s.t('Отменить задачу', 'Cancel job')),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(_s.close),
            ),
          ],
        ),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(_s.t('Задачи и Outbox', 'Durable Jobs & Outbox')),
        actions: [
          IconButton(
            tooltip: _s.refresh,
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: snap == null
          ? (_error != null
                ? Center(
                    child: EmptyState(
                      icon: Icons.cloud_off,
                      title: _error!,
                      action: TextButton(
                        onPressed: _load,
                        child: Text(_s.retry),
                      ),
                    ),
                  )
                : const SkeletonList(count: 4))
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  if (_error != null) ...[
                    InlineAlert(
                      message: _error!,
                      actionLabel: _s.retry,
                      onAction: _load,
                    ),
                    const SizedBox(height: 12),
                  ],
                  // KPI summary grid
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _statTile(
                        _s.t('Активные', 'Running'),
                        snap.count('running'),
                        'running',
                      ),
                      _statTile(
                        _s.t('Ожидают', 'Pending'),
                        snap.count('pending'),
                        'pending',
                      ),
                      _statTile(
                        _s.t('Повторы', 'Retrying'),
                        snap.count('retrying'),
                        'retrying',
                      ),
                      _statTile(
                        _s.t('Завершены', 'Done'),
                        snap.count('completed'),
                        'completed',
                      ),
                      _statTile(
                        _s.t('Ошибки', 'Failed'),
                        snap.count('failed'),
                        'failed',
                      ),
                      _statTile('DLQ', snap.count('dead'), 'dead'),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '${_s.t("Последний запуск", "Last run")}: ${formatEpochMs(snap.lastStartedAtMs)} · '
                    '${_s.t("Всего повторов", "Total retries")}: ${snap.retries} · '
                    '${_s.t("Активных воркеров", "Active workers")}: ${_workers.length}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (_workers.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    SectionCard(
                      icon: Icons.memory,
                      title: _s.t('Активные воркеры', 'Active Workers'),
                      child: Column(
                        children: [
                          for (final w in _workers)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Row(
                                children: [
                                  Pill(
                                    label: 'Job #${w.jobId}',
                                    bg: statusColors(context, 'running').$1,
                                    fg: statusColors(context, 'running').$2,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'worker ${w.workerId.length > 8 ? w.workerId.substring(0, 8) : w.workerId} · '
                                      'heartbeat ${formatEpochMs(w.heartbeatAtMs)}',
                                      style: theme.textTheme.bodySmall,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  SegmentedButton<bool>(
                    segments: [
                      ButtonSegment(
                        value: false,
                        icon: const Icon(Icons.work_outline, size: 16),
                        label: Text(_s.t('Задачи', 'Jobs')),
                      ),
                      ButtonSegment(
                        value: true,
                        icon: const Icon(Icons.outbox_outlined, size: 16),
                        label: Text(
                          '${_s.t("Доставки Outbox", "Outbox Deliveries")} (${_deliveries.length})',
                        ),
                      ),
                    ],
                    selected: {_showDeliveries},
                    onSelectionChanged: (v) =>
                        setState(() => _showDeliveries = v.first),
                  ),
                  const SizedBox(height: 12),
                  if (!_showDeliveries) ...[
                    SizedBox(
                      height: 38,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          for (final pair in <(String?, String)>[
                            (null, _s.t('Все', 'All')),
                            ('running', _s.t('Активные', 'Running')),
                            ('pending', _s.t('Ожидают', 'Pending')),
                            ('retrying', _s.t('Повторы', 'Retrying')),
                            ('completed', _s.t('Завершены', 'Completed')),
                            ('failed', _s.t('Ошибки', 'Failed')),
                            ('dead', 'DLQ'),
                          ]) ...[
                            ChoiceChip(
                              label: Text(pair.$2),
                              selected: _statusFilter == pair.$1,
                              onSelected: (_) {
                                setState(() => _statusFilter = pair.$1);
                                _load();
                              },
                            ),
                            const SizedBox(width: 6),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (snap.jobs.isEmpty)
                      EmptyState(
                        icon: Icons.check_circle_outline,
                        title: _s.t(
                          'Задач в этой категории нет',
                          'No jobs in this filter',
                        ),
                      )
                    else
                      for (final j in snap.jobs) ...[
                        Card(
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => _openDetail(j),
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              '#${j.id} · ${humanJobKind(j.kind, isEn: _s.isEn)}',
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Pill(
                                              label: humanJobStatus(
                                                j.status,
                                                isEn: _s.isEn,
                                              ),
                                              bg: statusColors(
                                                context,
                                                j.status,
                                              ).$1,
                                              fg: statusColors(
                                                context,
                                                j.status,
                                              ).$2,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          '${_s.t("Попытки", "Attempts")}: ${j.attempts}/${j.maxAttempts} · ${formatEpochMs(j.updatedAtMs)}',
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: scheme.onSurfaceVariant,
                                              ),
                                        ),
                                        if (j.errorCode.isNotEmpty) ...[
                                          const SizedBox(height: 4),
                                          Text(
                                            humanErrorCode(
                                              j.errorCode,
                                              isEn: _s.isEn,
                                            ),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: statusColors(
                                                context,
                                                'error',
                                              ).$2,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (j.canCancel)
                                    IconButton(
                                      tooltip: _s.t(
                                        'Отменить задачу',
                                        'Cancel',
                                      ),
                                      icon: const Icon(
                                        Icons.cancel_outlined,
                                        size: 20,
                                      ),
                                      onPressed: () => _cancelJob(j),
                                    ),
                                  const Icon(Icons.chevron_right, size: 18),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                  ] else ...[
                    if (_deliveries.isEmpty)
                      EmptyState(
                        icon: Icons.outbox_outlined,
                        title: _s.t(
                          'Нет записей доставки для текущей сессии',
                          'No outbox deliveries for this session yet',
                        ),
                      )
                    else
                      for (final d in _deliveries) ...[
                        Card(
                          child: ListTile(
                            dense: true,
                            title: Text(
                              '${_s.t("Событие Outbox", "Outbox event")} #${d.eventId}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${_s.t("Попыток доставки", "Delivery attempts")}: ${d.attempts}',
                            ),
                            trailing: Pill(
                              label: d.status,
                              bg: statusColors(context, d.status).$1,
                              fg: statusColors(context, d.status).$2,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                      ],
                  ],
                ],
              ),
            ),
    );
  }

  Widget _statTile(String label, int value, String statusKey) {
    final (bg, fg) = statusColors(context, statusKey);
    return Container(
      width: 108,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                '$value',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: value > 0
                      ? fg
                      : Theme.of(context).colorScheme.onSurface,
                ),
              ),
              if (value > 0) ...[
                const SizedBox(width: 6),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
