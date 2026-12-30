import 'package:material_ui/material_ui.dart';

import '../../../entities/job/job.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/pill.dart';

/// Задача в списке.
class JobCard extends StatelessWidget {
  const JobCard({
    super.key,
    required this.s,
    required this.job,
    required this.cancelling,
    required this.onOpen,
    required this.onCancel,
  });

  final S s;
  final DurableJob job;
  final bool cancelling;
  final VoidCallback onOpen;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '#${job.id} · ${humanJobKind(job.kind, isEn: s.isEn)}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Pill(
                          label: humanJobStatus(job.status, isEn: s.isEn),
                          bg: statusColors(context, job.status).$1,
                          fg: statusColors(context, job.status).$2,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${s.t("Попытки", "Attempts")}: ${job.attempts}/${job.maxAttempts} · ${formatEpochMs(job.updatedAtMs, isEn: s.isEn)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    if (job.errorCode.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        humanErrorCode(job.errorCode, isEn: s.isEn),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: statusColors(context, 'error').$2,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (job.canCancel)
                IconButton(
                  tooltip: s.t('Отменить задачу', 'Cancel'),
                  icon: cancelling
                      ? const ButtonSpinner()
                      : const Icon(Icons.cancel_outlined, size: 20),
                  onPressed: cancelling ? null : onCancel,
                ),
              const Icon(Icons.chevron_right, size: 18),
            ],
          ),
        ),
      ),
    );
  }
}
