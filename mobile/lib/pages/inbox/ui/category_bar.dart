import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/l10n.dart';
import '../model/inbox_controller.dart';

/// Разделы входящих со счётчиками.
class CategoryBar extends StatelessWidget {
  const CategoryBar({super.key, required this.s, required this.controller});

  final S s;
  final InboxController controller;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 44,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      itemCount: MailCategory.values.length,
      separatorBuilder: (_, _) => const SizedBox(width: 8),
      itemBuilder: (_, i) {
        final category = MailCategory.values[i];
        return ChoiceChip(
          label: Text(_label(category)),
          selected: controller.category == category,
          onSelected: (_) => controller.selectCategory(category),
        );
      },
    ),
  );

  String _label(MailCategory category) {
    final c = controller;
    String nonZero(String name, int count) =>
        count > 0 ? '$name ($count)' : name;
    return switch (category) {
      MailCategory.waiting =>
        '${s.t('Ждут решения', 'Waiting')} (${c.waitingCount})',
      MailCategory.all => switch (c.counts) {
        null => s.t('Все', 'All'),
        final counts => '${s.t('Все', 'All')} (${counts.all})',
      },
      MailCategory.drafts => nonZero(s.t('Черновики', 'Drafts'), c.draftsCount),
      MailCategory.urgent => nonZero(s.t('Срочные', 'Urgent'), c.urgentCount),
      MailCategory.sent => s.t('Отправленные', 'Sent'),
      MailCategory.spam => s.t('Спам', 'Spam'),
    };
  }
}
