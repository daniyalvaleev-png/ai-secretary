import 'package:material_ui/material_ui.dart';

import '../../../entities/job/job.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/pill.dart';

/// Кто сейчас выполняет задачи.
class WorkersCard extends StatelessWidget {
  const WorkersCard({super.key, required this.s, required this.workers});

  final S s;
  final List<WorkerInfo> workers;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SectionCard(
      icon: Icons.memory,
      title: s.t('Активные воркеры', 'Active Workers'),
      child: Column(
        children: [
          for (final w in workers)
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
                      'heartbeat ${formatEpochMs(w.heartbeatAtMs, isEn: s.isEn)}',
                      style: theme.textTheme.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
