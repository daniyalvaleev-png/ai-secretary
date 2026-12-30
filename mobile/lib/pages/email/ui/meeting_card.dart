import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/pill.dart';
import '../model/email_controller.dart';

/// Встреча, найденная в письме.
class MeetingCard extends StatelessWidget {
  const MeetingCard({
    super.key,
    required this.s,
    required this.controller,
    required this.email,
  });

  final S s;
  final EmailController controller;
  final Email email;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final start = parseLocal(email.meetingStart);
    final end = parseLocal(email.meetingEnd);
    final inCalendar = email.calendarEventId.isNotEmpty;

    return SectionCard(
      icon: Icons.event_outlined,
      title: s.t('Календарь и встреча', 'Calendar & Meeting'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (start != null)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.primaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(Icons.schedule, color: colors.primary, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          email.meetingTitle.isEmpty
                              ? s.t('Встреча', 'Meeting')
                              : email.meetingTitle,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          '${dayTitle(start, isEn: s.isEn)}, ${hhmm(start)}'
                          '${end != null ? '–${hhmm(end)}' : ''}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (inCalendar)
                    Pill(
                      label: s.t('В календаре', 'In calendar'),
                      bg: statusColors(context, 'ok').$1,
                      fg: statusColors(context, 'ok').$2,
                    ),
                ],
              ),
            ),
          if (email.calendarNote.isNotEmpty) ...[
            if (start != null) const SizedBox(height: 8),
            Text(
              email.calendarNote,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          if (email.canAddToCalendar) ...[
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: c.working ? null : c.addToCalendar,
              icon: const Icon(Icons.event_available, size: 18),
              label: Text(s.t('В календарь', 'Add to calendar')),
            ),
          ],
        ],
      ),
    );
  }
}
