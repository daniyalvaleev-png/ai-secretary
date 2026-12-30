import 'package:material_ui/material_ui.dart';

import '../../../entities/job/job.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';

/// Сколько задач в каждом состоянии.
class JobStats extends StatelessWidget {
  const JobStats({super.key, required this.s, required this.snapshot});

  final S s;
  final JobsSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = constraints.maxWidth >= 720
            ? 6
            : (constraints.maxWidth >= 340 ? 3 : 2);
        const gap = 8.0;
        final tileWidth = (constraints.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            _StatTile(
              label: s.t('Активные', 'Running'),
              value: snapshot.count('running'),
              status: 'running',
              width: tileWidth,
            ),
            _StatTile(
              label: s.t('Ожидают', 'Pending'),
              value: snapshot.count('pending'),
              status: 'pending',
              width: tileWidth,
            ),
            _StatTile(
              label: s.t('Повторы', 'Retrying'),
              value: snapshot.count('retrying'),
              status: 'retrying',
              width: tileWidth,
            ),
            _StatTile(
              label: s.t('Завершены', 'Done'),
              value: snapshot.count('completed'),
              status: 'completed',
              width: tileWidth,
            ),
            _StatTile(
              label: s.t('Ошибки', 'Failed'),
              value: snapshot.count('failed'),
              status: 'failed',
              width: tileWidth,
            ),
            _StatTile(
              label: 'DLQ',
              value: snapshot.count('dead'),
              status: 'dead',
              width: tileWidth,
            ),
          ],
        );
      },
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.status,
    required this.width,
  });

  final String label;
  final int value;
  final String status;
  final double width;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = statusColors(context, status);
    return Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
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
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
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
