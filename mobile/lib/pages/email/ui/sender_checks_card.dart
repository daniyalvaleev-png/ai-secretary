import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/layout_primitives.dart';

/// Результаты SPF, DKIM и DMARC из заголовков письма.
class SenderChecksCard extends StatelessWidget {
  const SenderChecksCard({super.key, required this.s, required this.auth});

  final S s;
  final MailAuthResults auth;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final parts = [
      if (auth.spf.isNotEmpty) 'SPF: ${auth.spf}',
      if (auth.dkim.isNotEmpty) 'DKIM: ${auth.dkim}',
      if (auth.dmarc.isNotEmpty) 'DMARC: ${auth.dmarc}',
    ];
    return SectionCard(
      icon: Icons.info_outline,
      title: s.t(
        'Проверка отправителя (заголовки)',
        'Sender authentication headers',
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t(
              'Заголовок ${auth.authServId} не подтверждён. Имя сервера можно подделать.',
              'Header ${auth.authServId} is unverified. The server name can be forged.',
            ),
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: colors.onSurfaceVariant),
          ),
          if (parts.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              parts.join(' · '),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
          if (auth.warning.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(auth.warning, style: TextStyle(color: colors.error)),
          ],
        ],
      ),
    );
  }
}
