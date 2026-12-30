import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../entities/app_event/app_event.dart';
import '../../../entities/job/job.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_tokens.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/load_failure.dart';
import '../model/jobs_controller.dart';
import 'delivery_card.dart';
import 'job_card.dart';
import 'job_detail_dialog.dart';
import 'job_stats.dart';
import 'workers_card.dart';

/// Фоновые задачи сервера: счётчики, исполнители, история и отмена.
class JobsPage extends StatefulWidget {
  const JobsPage({
    super.key,
    required this.jobs,
    required this.live,
    required this.s,
    required this.isActive,
    required this.onCounts,
  });

  final JobRepository jobs;
  final LiveUpdates live;
  final S s;
  final bool isActive;
  final void Function(int active, int dead) onCounts;

  @override
  State<JobsPage> createState() => _JobsPageState();
}

class _JobsPageState extends State<JobsPage> {
  late final _controller = JobsController(
    widget.jobs,
    onCounts: (active, dead) => widget.onCounts(active, dead),
    onNotice: (notice) {
      if (mounted) showToast(context, notice.of(_s));
    },
  );
  late final StreamSubscription<AppEvent> _events;
  bool _showDeliveries = false;

  S get _s => widget.s;

  @override
  void initState() {
    super.initState();
    _controller.setActive(widget.isActive);
    _events = widget.live.stream.listen((_) => _controller.onServerEvent());
  }

  @override
  void didUpdateWidget(covariant JobsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.setActive(widget.isActive);
  }

  @override
  void dispose() {
    _events.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _open(DurableJob job) async {
    final detail = await _controller.openDetail(job);
    if (detail == null || !mounted) return;
    final (fresh, attempts) = detail;
    await showJobDetail(
      context,
      s: _s,
      job: fresh,
      attempts: attempts,
      onCancel: () => _controller.cancel(fresh),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(_s.t('Задачи и Outbox', 'Durable Jobs & Outbox')),
      actions: [
        IconButton(
          tooltip: _s.refresh,
          icon: const Icon(Icons.refresh),
          onPressed: _controller.load,
        ),
        const SizedBox(width: 4),
      ],
    ),
    body: CenteredContent(
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final snapshot = _controller.snapshot;
          final error = _controller.error;
          if (snapshot != null) return _content(context, snapshot, error);
          return error == null
              ? const SkeletonList(count: 4)
              : LoadFailure(s: _s, message: error, onRetry: _controller.load);
        },
      ),
    ),
  );

  Widget _content(BuildContext context, JobsSnapshot snapshot, String? error) =>
      RefreshIndicator(
        onRefresh: _controller.load,
        child: ListView(
          padding: AppSpacing.pagePadding(context),
          children: [
            if (error != null) ...[
              InlineAlert(
                message: error,
                actionLabel: _s.retry,
                onAction: _controller.load,
              ),
              const SizedBox(height: 12),
            ],
            JobStats(s: _s, snapshot: snapshot),
            const SizedBox(height: 10),
            _totals(context, snapshot),
            if (_controller.workers.isNotEmpty) ...[
              const SizedBox(height: 12),
              WorkersCard(s: _s, workers: _controller.workers),
            ],
            const SizedBox(height: 14),
            _switcher(context),
            const SizedBox(height: 12),
            if (_showDeliveries)
              ..._deliveries()
            else ...[
              _statusFilter(),
              const SizedBox(height: 10),
              ..._jobs(snapshot),
            ],
          ],
        ),
      );

  Widget _totals(BuildContext context, JobsSnapshot snapshot) {
    final theme = Theme.of(context);
    return Text(
      [
        '${_s.t('Последний запуск', 'Last run')}: ${formatEpochMs(snapshot.lastStartedAtMs, isEn: _s.isEn)}',
        '${_s.t('Всего повторов', 'Total retries')}: ${snapshot.retries}',
        '${_s.t('Активных воркеров', 'Active workers')}: ${_controller.workers.length}',
      ].join(' · '),
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }

  Widget _switcher(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 420;
    ButtonSegment<bool> segment(bool value, IconData icon, String label) =>
        ButtonSegment(
          value: value,
          icon: narrow ? null : Icon(icon, size: 16),
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        );
    return SegmentedButton<bool>(
      showSelectedIcon: false,
      segments: [
        segment(false, Icons.work_outline, _s.t('Задачи', 'Jobs')),
        segment(
          true,
          Icons.outbox_outlined,
          '${_s.t('Доставки Outbox', 'Outbox')} (${_controller.deliveries.length})',
        ),
      ],
      selected: {_showDeliveries},
      onSelectionChanged: (v) => setState(() => _showDeliveries = v.first),
    );
  }

  Widget _statusFilter() => SizedBox(
    height: 42,
    child: ListView(
      scrollDirection: Axis.horizontal,
      children: [
        for (final (status, label) in [
          (null, _s.t('Все', 'All')),
          ('running', _s.t('Активные', 'Running')),
          ('pending', _s.t('Ожидают', 'Pending')),
          ('retrying', _s.t('Повторы', 'Retrying')),
          ('completed', _s.t('Завершены', 'Completed')),
          ('failed', _s.t('Ошибки', 'Failed')),
          ('dead', 'DLQ'),
        ]) ...[
          ChoiceChip(
            label: Text(label),
            selected: _controller.statusFilter == status,
            onSelected: (_) => _controller.selectStatus(status),
          ),
          const SizedBox(width: 6),
        ],
      ],
    ),
  );

  List<Widget> _jobs(JobsSnapshot snapshot) => [
    if (snapshot.jobs.isEmpty)
      EmptyState(
        icon: Icons.check_circle_outline,
        title: _s.t('Задач в этой категории нет', 'No jobs in this filter'),
      ),
    for (final job in snapshot.jobs) ...[
      JobCard(
        s: _s,
        job: job,
        cancelling: _controller.isCancelling(job),
        onOpen: () => _open(job),
        onCancel: () => _controller.cancel(job),
      ),
      const SizedBox(height: 8),
    ],
  ];

  List<Widget> _deliveries() => [
    if (_controller.deliveries.isEmpty)
      EmptyState(
        icon: Icons.outbox_outlined,
        title: _s.t(
          'Нет записей доставки для текущей сессии',
          'No outbox deliveries for this session yet',
        ),
      ),
    for (final delivery in _controller.deliveries) ...[
      DeliveryCard(s: _s, delivery: delivery),
      const SizedBox(height: 6),
    ],
  ];
}
