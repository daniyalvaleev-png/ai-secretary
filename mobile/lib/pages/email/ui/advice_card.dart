import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/pill.dart';

/// Что советует ИИ и на какой стадии анализ.
class AdviceCard extends StatelessWidget {
  const AdviceCard({super.key, required this.s, required this.email});

  final S s;
  final Email email;

  static bool isUseful(Email email) =>
      email.suggestedAction.isNotEmpty ||
      email.analysisStatus == 'pending' ||
      email.analysisStatus == 'failed';

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = statusColors(context, switch (email.analysisStatus) {
      'done' => 'ok',
      'failed' => 'error',
      _ => 'pending',
    });
    return SectionCard(
      icon: Icons.auto_awesome,
      title: s.t('Секретарь советует', 'AI Recommendation'),
      trailing: Pill(
        label: switch (email.analysisStatus) {
          'pending' => s.t('Анализ…', 'Analyzing…'),
          'failed' => s.t('Ошибка ИИ', 'AI error'),
          _ => s.t('Готово', 'Analyzed'),
        },
        bg: bg,
        fg: fg,
      ),
      child: Text(
        email.suggestedAction.isNotEmpty
            ? email.suggestedAction
            : s.t(
                'Письмо в очереди на локальный ИИ-анализ.',
                'Message is queued for local AI analysis.',
              ),
      ),
    );
  }
}
