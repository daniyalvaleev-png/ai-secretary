import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/pill.dart';
import '../model/email_controller.dart';

class AttachmentsCard extends StatelessWidget {
  const AttachmentsCard({
    super.key,
    required this.s,
    required this.controller,
    required this.items,
  });

  final S s;
  final EmailController controller;
  final List<EmailAttachment> items;

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final colors = Theme.of(context).colorScheme;
    return SectionCard(
      icon: Icons.attach_file,
      title: '${s.t("Вложения", "Attachments")} (${items.length})',
      child: Column(
        children: [
          for (final att in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Icon(
                    att.blockedReason.isNotEmpty
                        ? Icons.block
                        : Icons.insert_drive_file_outlined,
                    size: 18,
                    color: att.blockedReason.isNotEmpty
                        ? colors.error
                        : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          att.filename,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          '${att.contentType} · ${_formatBytes(att.sizeBytes)}',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  if (att.blockedReason.isNotEmpty)
                    Pill(
                      label: s.t('Заблокировано', 'Blocked'),
                      bg: statusColors(context, 'error').$1,
                      fg: statusColors(context, 'error').$2,
                    )
                  else if (att.downloadable)
                    IconButton(
                      tooltip: s.t('Скачать вложение', 'Download attachment'),
                      icon: const Icon(Icons.download_outlined),
                      onPressed: c.working ? null : () => c.download(att),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
