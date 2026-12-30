import 'package:material_ui/material_ui.dart';

import '../../../entities/job/job.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/pill.dart';

Future<void> showJobDetail(
  BuildContext context, {
  required S s,
  required DurableJob job,
  required List<JobAttempt> attempts,
  required VoidCallback onCancel,
}) => showDialog<void>(
  context: context,
  builder: (_) =>
      _JobDetailDialog(s: s, job: job, attempts: attempts, onCancel: onCancel),
);

class _JobDetailDialog extends StatelessWidget {
  const _JobDetailDialog({
    required this.s,
    required this.job,
    required this.attempts,
    required this.onCancel,
  });

  final S s;
  final DurableJob job;
  final List<JobAttempt> attempts;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('#${job.id} · ${humanJobKind(job.kind, isEn: s.isEn)}'),
      content: ResponsiveDialogContent(
        maxWidth: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Pill(
                  label: humanJobStatus(job.status, isEn: s.isEn),
                  bg: statusColors(context, job.status).$1,
                  fg: statusColors(context, job.status).$2,
                ),
                Pill(
                  label:
                      '${s.t("Попытки", "Attempts")}: ${job.attempts}/${job.maxAttempts}',
                  bg: Theme.of(context).colorScheme.surfaceContainerHighest,
                  fg: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '${s.t("Создана", "Created")}: ${formatEpochMs(job.createdAtMs, isEn: s.isEn)}\n'
              '${s.t("Обновлена", "Updated")}: ${formatEpochMs(job.updatedAtMs, isEn: s.isEn)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (job.errorCode.isNotEmpty) ...[
              const SizedBox(height: 12),
              InlineAlert(
                title: '${s.t("Код", "Code")}: ${job.errorCode}',
                message: humanErrorCode(job.errorCode, isEn: s.isEn),
              ),
            ],
            const SizedBox(height: 14),
            Text(
              s.t('История выполнения', 'Attempt history'),
              style: Theme.of(context).textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            if (attempts.isEmpty)
              Text(
                s.t('Попыток ещё не было', 'No attempts recorded yet'),
                style: Theme.of(context).textTheme.bodySmall,
              )
            else
              for (final a in attempts) _AttemptCard(s: s, attempt: a),
          ],
        ),
      ),
      actions: [
        if (job.canCancel)
          OutlinedButton(
            onPressed: () {
              Navigator.pop(context);
              onCancel();
            },
            child: Text(s.t('Отменить задачу', 'Cancel job')),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.close),
        ),
      ],
    );
  }
}

class _AttemptCard extends StatelessWidget {
  const _AttemptCard({required this.s, required this.attempt});

  final S s;
  final JobAttempt attempt;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${s.t("Попытка", "Attempt")} #${attempt.attempt}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                Pill(
                  label: humanDeliveryStatus(attempt.outcome, isEn: s.isEn),
                  bg: statusColors(context, attempt.outcome).$1,
                  fg: statusColors(context, attempt.outcome).$2,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${s.t("Старт", "Started")}: ${formatEpochMs(attempt.startedAtMs, isEn: s.isEn)}'
              '${attempt.finishedAtMs > 0 ? ' · ${s.t("Финиш", "Finished")}: ${formatEpochMs(attempt.finishedAtMs, isEn: s.isEn)}' : ''}',
              style: const TextStyle(fontSize: 11.5),
            ),
            if (attempt.errorCode.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${attempt.errorCode}: ${humanErrorCode(attempt.errorCode, isEn: s.isEn)}',
                  style: TextStyle(
                    fontSize: 12,
                    color: statusColors(context, 'error').$2,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
