import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/pill.dart';
import 'settings_section.dart';

class BackupSection extends SettingsSection {
  const BackupSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
  });

  Future<void> _export(BuildContext context) async {
    final data = await controller.exportMetadata();
    if (data == null || !context.mounted) return;
    final json = const JsonEncoder.withIndent('  ').convert(data);
    final copied = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          s.t(
            'Экспорт конфигурации (без секретов)',
            'Configuration Export (No Secrets)',
          ),
        ),
        content: ResponsiveDialogContent(
          maxWidth: 500,
          child: SelectableText(
            json,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: json));
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            icon: const Icon(Icons.copy, size: 16),
            label: Text(s.t('Копировать JSON', 'Copy JSON')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.close),
          ),
        ],
      ),
    );
    if (copied == true && context.mounted) {
      showToast(
        context,
        s.t('JSON скопирован в буфер обмена', 'JSON copied to clipboard'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final backup = controller.backup;
    return SectionCard(
      icon: Icons.backup_outlined,
      title: s.t('Резервное копирование', 'Backup & Restore'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (backup != null) ...[
            hint(
              context,
              [
                '${s.t('Схема SQLite Core', 'Core SQLite schema')}: v${backup.schemaVersion}',
                '${s.t('Писем', 'Emails')}: ${backup.messagesCount}',
                '${s.t('Событий Outbox', 'Outbox events')}: ${backup.outboxEvents}',
                'DLQ: ${backup.deadJobs}',
              ].join(' · '),
            ),
            const SizedBox(height: 8),
            SelectableText(
              'CLI: ${backup.backupCommand}  |  ${backup.restoreCommand}',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
            const SizedBox(height: 10),
          ],
          OutlinedButton.icon(
            onPressed: () => _export(context),
            icon: const Icon(Icons.download_outlined, size: 16),
            label: Text(
              s.t(
                'Экспорт настроек и метаданных (без секретов)',
                'Export settings & metadata (no secrets)',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class AboutSection extends SettingsSection {
  const AboutSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
    required this.serverAddress,
  });

  final String serverAddress;

  static String _tone(String status) => switch (status) {
    'ok' || 'durable' || 'enabled' => 'ok',
    'unavailable' => 'error',
    _ => 'neutral',
  };

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.info_outline,
    title: s.t('Информация о приложении', 'About & System Health'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'AI Secretary v0.6.1 · ${s.t('Сервер', 'Server')}: $serverAddress',
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        hint(
          context,
          s.t(
            'Состояние бота и привязка аккаунта доступны в разделе Telegram.',
            'Check the Telegram section for bot status and account linking.',
          ),
        ),
        if (controller.systemStatus.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final MapEntry(key: name, value: status)
                  in controller.systemStatus.entries)
                _status(context, name, status),
            ],
          ),
        ],
      ],
    ),
  );

  Widget _status(BuildContext context, String name, String status) {
    final (bg, fg) = statusColors(context, _tone(status));
    return Pill(label: '$name: $status', bg: bg, fg: fg);
  }
}
