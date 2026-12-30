import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/inbox_controller.dart';

/// Пустой список: объясняет, почему писем нет, и предлагает следующий шаг.
class InboxEmpty extends StatelessWidget {
  const InboxEmpty({
    super.key,
    required this.s,
    required this.controller,
    required this.hasAccounts,
    required this.onClearSearch,
    required this.onOpenAccounts,
    required this.onOpenSettings,
  });

  final S s;
  final InboxController controller;
  final bool hasAccounts;
  final VoidCallback onClearSearch;
  final VoidCallback onOpenAccounts;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    if (controller.searching) {
      return EmptyState(
        icon: Icons.search_off,
        title: s.t('Ничего не нашлось', 'No matching emails'),
        subtitle: s.t('Попробуйте другой запрос', 'Try a different query'),
        action: TextButton(
          onPressed: onClearSearch,
          child: Text(s.t('Сбросить поиск', 'Clear search')),
        ),
      );
    }
    if (controller.category == MailCategory.waiting) return _allDone();
    return EmptyState(
      icon: Icons.inbox_outlined,
      title: s.t('Писем пока нет', 'No emails yet'),
      subtitle: s.t(
        'Как только секретарь прочитает почту, они будут здесь',
        'Synced emails from your connected accounts will appear here',
      ),
    );
  }

  Widget _allDone() => EmptyState(
    icon: Icons.task_alt,
    title: s.t('Ничего не висит, всё разобрано', 'All caught up'),
    subtitle: s.t(
      'Новые письма появятся здесь сами',
      'Incoming emails will appear here automatically',
    ),
    action: Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: [
        if (!hasAccounts)
          FilledButton.tonalIcon(
            onPressed: onOpenAccounts,
            icon: const Icon(Icons.add, size: 18),
            label: Text(
              s.t('Подключить почтовый аккаунт', 'Connect mail account'),
            ),
          ),
        if (controller.hasAnyEmails)
          TextButton(
            onPressed: () => controller.selectCategory(MailCategory.all),
            child: Text(s.t('Показать все письма', 'Show all emails')),
          ),
        if (!hasAccounts)
          OutlinedButton.icon(
            onPressed: onOpenSettings,
            icon: const Icon(Icons.settings_outlined, size: 18),
            label: Text(s.navSettings),
          ),
      ],
    ),
  );
}
