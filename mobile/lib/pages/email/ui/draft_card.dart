import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/pill.dart';
import '../model/email_controller.dart';

class DraftCard extends StatelessWidget {
  const DraftCard({
    super.key,
    required this.s,
    required this.controller,
    required this.email,
    required this.field,
  });

  final S s;
  final EmailController controller;
  final Email email;
  final TextEditingController field;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final editable = email.draftEditable;
    final colors = Theme.of(context).colorScheme;
    return SectionCard(
      icon: Icons.edit_note,
      title: s.t('Черновик ответа', 'Reply Draft'),
      trailing: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (c.draftEdited || c.restoredDraft)
            Pill(
              label: s.t('Не сохранено', 'Unsaved'),
              bg: statusColors(context, 'pending').$1,
              fg: statusColors(context, 'pending').$2,
            ),
          if (editable && c.draftEdited && c.draft.trim().isNotEmpty)
            TextButton(
              onPressed: c.working ? null : c.saveDraft,
              child: Text(s.save),
            ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: field,
            readOnly: !editable || c.working,
            minLines: 4,
            maxLines: 12,
            decoration: InputDecoration(
              hintText: s.t(
                'Введите или отредактируйте текст ответа…',
                'Write or edit your reply…',
              ),
            ),
          ),
          if (c.restoredDraft) ...[
            const SizedBox(height: 6),
            Text(
              s.t(
                'Восстановлена локальная правка. Нажмите «Сохранить» или «Отправить».',
                'Local unsaved edits restored. Click Save or Send.',
              ),
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}
