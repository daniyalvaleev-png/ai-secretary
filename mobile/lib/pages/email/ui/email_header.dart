import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/pill.dart';

/// Тема, состояние и отправитель.
class EmailHeader extends StatelessWidget {
  const EmailHeader({
    super.key,
    required this.s,
    required this.email,
    required this.accountLabel,
  });

  final S s;
  final Email email;
  final String accountLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          email.subject.isEmpty
              ? s.t('(без темы)', '(no subject)')
              : email.subject,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            StatusPill(email.status, isEn: s.isEn),
            if (email.isUrgent) UrgentPill(isEn: s.isEn),
            if (accountLabel.isNotEmpty)
              Pill(
                label: '${s.t('Аккаунт', 'Account')}: $accountLabel',
                bg: colors.surfaceContainerHighest,
                fg: colors.onSurfaceVariant,
                leading: Icon(
                  Icons.alternate_email,
                  size: 11,
                  color: colors.onSurfaceVariant,
                ),
              ),
            Pill(
              label: 'v${email.revision}',
              bg: colors.surfaceContainerHigh,
              fg: colors.onSurfaceVariant,
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            SenderAvatar(
              from: email.from,
              suspicious: email.suspicious,
              size: 40,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    senderName(email.from),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    [
                      senderAddress(email.from),
                      if (email.receivedAt != null)
                        fullDate(email.receivedAt, isEn: s.isEn),
                    ].join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
