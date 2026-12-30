import 'package:material_ui/material_ui.dart';

import '../../../shared/i18n/l10n.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/theme/app_tokens.dart';
import '../../../shared/ui/pill.dart';

/// Compact "Сегодня / Today" daily digest card surfacing today's meetings
/// alongside pending/urgent/draft email counts with 1-tap navigation.
class TodaySummaryCard extends StatelessWidget {
  const TodaySummaryCard({
    super.key,
    required this.s,
    required this.todayEventsCount,
    required this.waitingCount,
    required this.urgentCount,
    required this.draftsCount,
    this.onOpenInbox,
    this.onOpenUrgent,
    this.onOpenDrafts,
  });

  final S s;
  final int todayEventsCount;
  final int waitingCount;
  final int urgentCount;
  final int draftsCount;
  final VoidCallback? onOpenInbox;
  final VoidCallback? onOpenUrgent;
  final VoidCallback? onOpenDrafts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (errBg, errFg) = statusColors(context, 'error');
    final (okBg, okFg) = statusColors(context, 'ok');
    final (pendBg, pendFg) = statusColors(context, 'pending');

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.today_outlined, size: 18, color: scheme.primary),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    dayTitle(DateTime.now(), isEn: s.isEn),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Pill(
                  label:
                      '${s.t("Встреч сегодня", "Meetings today")}: $todayEventsCount',
                  bg: todayEventsCount > 0 ? scheme.primaryContainer : okBg,
                  fg: todayEventsCount > 0 ? scheme.onPrimaryContainer : okFg,
                  leading: Icon(
                    Icons.event_note,
                    size: 12,
                    color: todayEventsCount > 0
                        ? scheme.onPrimaryContainer
                        : okFg,
                  ),
                ),
                InkWell(
                  onTap: onOpenInbox,
                  borderRadius: AppRadii.pill,
                  child: Pill(
                    label: '${s.t("Ждут решения", "Waiting")}: $waitingCount',
                    bg: waitingCount > 0
                        ? pendBg
                        : scheme.surfaceContainerHighest,
                    fg: waitingCount > 0 ? pendFg : scheme.onSurfaceVariant,
                  ),
                ),
                if (urgentCount > 0)
                  InkWell(
                    onTap: onOpenUrgent,
                    borderRadius: AppRadii.pill,
                    child: Pill(
                      label: '${s.t("Срочных", "Urgent")}: $urgentCount',
                      bg: errBg,
                      fg: errFg,
                      leading: Icon(Icons.bolt, size: 12, color: errFg),
                    ),
                  ),
                if (draftsCount > 0)
                  InkWell(
                    onTap: onOpenDrafts,
                    borderRadius: AppRadii.pill,
                    child: Pill(
                      label: '${s.t("Черновиков", "Drafts")}: $draftsCount',
                      bg: statusColors(context, 'draft_ready').$1,
                      fg: statusColors(context, 'draft_ready').$2,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
