import 'package:material_ui/material_ui.dart';

import '../../../entities/calendar_event/calendar_event.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/pill.dart';

/// Событие в списке. Без номера его нельзя ни править, ни удалить.
class EventCard extends StatelessWidget {
  const EventCard({
    super.key,
    required this.s,
    required this.event,
    this.onEdit,
    this.onDelete,
  });

  final S s;
  final CalendarEvent event;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    clockOf(event.start),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    clockOf(event.end),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Container(
              width: 3,
              margin: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: colors.primary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      event.title.isEmpty
                          ? s.t('(без названия)', '(untitled)')
                          : event.title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (spansSeveralDays(event)) ...[
                      const SizedBox(height: 4),
                      Pill(
                        label: '${dayOf(event.start)} → ${dayOf(event.end)}',
                        bg: colors.secondaryContainer,
                        fg: colors.onSecondaryContainer,
                      ),
                    ],
                    if (event.description.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        event.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (onEdit != null)
              IconButton(
                tooltip: s.edit,
                constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
                padding: const EdgeInsets.all(6),
                icon: const Icon(Icons.edit_outlined, size: 18),
                onPressed: onEdit,
              ),
            if (onDelete != null)
              IconButton(
                tooltip: s.delete,
                constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
                padding: const EdgeInsets.all(6),
                icon: const Icon(Icons.delete_outline, size: 18),
                onPressed: onDelete,
              ),
          ],
        ),
      ),
    );
  }
}
