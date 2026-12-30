import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/pill.dart';

/// Письмо в списке.
class EmailCard extends StatelessWidget {
  const EmailCard({
    super.key,
    required this.s,
    required this.email,
    required this.accountLabel,
    required this.onTap,
  });

  final S s;
  final Email email;
  final String accountLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final unread = email.needsDecision;
    final preview = email.body.replaceAll(RegExp(r'\s+'), ' ').trim();

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SenderAvatar(from: email.from, suspicious: email.suspicious),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            senderName(email.from),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: unread
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          shortDate(email.receivedAt, isEn: s.isEn),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      email.subject.isEmpty
                          ? s.t('(без темы)', '(no subject)')
                          : email.subject,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: unread
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                    if (preview.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        preview,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        StatusPill(email.status, isEn: s.isEn),
                        if (email.isUrgent) UrgentPill(isEn: s.isEn),
                        if (email.analysisStatus == 'pending')
                          Pill(
                            label: s.t('Анализ ИИ…', 'AI analyzing…'),
                            bg: colors.secondaryContainer,
                            fg: colors.onSecondaryContainer,
                          ),
                        if (email.meetingStart.isNotEmpty)
                          Pill(
                            label: s.t('Встреча', 'Meeting'),
                            bg: colors.primaryContainer.withValues(alpha: 0.7),
                            fg: colors.onPrimaryContainer,
                            leading: Icon(
                              Icons.event,
                              size: 11,
                              color: colors.onPrimaryContainer,
                            ),
                          ),
                        if (email.attachmentCount > 0)
                          Pill(
                            label: '${email.attachmentCount}',
                            bg: colors.surfaceContainerHighest,
                            fg: colors.onSurfaceVariant,
                            leading: Icon(
                              Icons.attach_file,
                              size: 11,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        if (email.calendarStatus == 'unknown')
                          Pill(
                            label: s.t('Календарь?', 'Calendar?'),
                            bg: statusColors(context, 'error').$1,
                            fg: statusColors(context, 'error').$2,
                          ),
                        if (accountLabel.isNotEmpty)
                          Pill(
                            label: accountLabel,
                            bg: colors.surfaceContainerHighest,
                            fg: colors.onSurfaceVariant,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
