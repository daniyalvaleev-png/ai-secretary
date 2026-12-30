import 'package:material_ui/material_ui.dart';

import '../../../entities/user_settings/user_settings.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/layout_primitives.dart';
import 'settings_section.dart';

class SyncSection extends SettingsSection {
  const SyncSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
    required this.field,
  });

  final TextEditingController field;

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.sync,
    title: s.t('Синхронизация', 'Synchronization'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ChipChoice<int>(
          options: syncIntervalOptions(s, const [60, 120, 300, 900, 3600]),
          selected: settings.defaultSyncIntervalSeconds,
          onChanged: controller.saving
              ? null
              : (seconds) {
                  field.text = '$seconds';
                  controller.save(
                    SettingsPatch(defaultSyncIntervalSeconds: seconds),
                  );
                },
        ),
        const SizedBox(height: 10),
        savedField(
          field: TextField(
            controller: field,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: s.t(
                'Интервал по умолчанию (30–86400 сек)',
                'Default interval (30–86400 sec)',
              ),
            ),
          ),
          onSave: () => controller.saveSyncInterval(field.text),
        ),
      ],
    ),
  );
}

class AiSection extends SettingsSection {
  const AiSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
    required this.field,
  });

  final TextEditingController field;

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.auto_awesome,
    title: s.t('AI-параметры', 'AI Preferences'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        switchTile(
          title: s.t(
            'Автоматический ИИ-анализ новых писем',
            'Auto-analyze incoming mail',
          ),
          value: settings.autoAnalyze,
          patch: (v) => SettingsPatch(autoAnalyze: v),
        ),
        const SizedBox(height: 6),
        Text(
          s.t('Тон черновиков ответов', 'Reply draft tone'),
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        ChipChoice(
          options: replyToneOptions(s),
          selected: settings.replyTone,
          onChanged: savingValue<String>(
            (tone) => SettingsPatch(replyTone: tone),
          ),
        ),
        const SizedBox(height: 12),
        savedField(
          field: TextField(
            controller: field,
            minLines: 1,
            maxLines: 3,
            decoration: InputDecoration(
              labelText: s.t('Подпись к черновикам', 'Reply signature'),
              hintText: s.t('С уважением, …', 'Best regards, …'),
            ),
          ),
          onSave: () => controller.save(
            SettingsPatch(signature: field.text.trim()),
            done: const Phrase('Подпись сохранена', 'Signature saved'),
          ),
        ),
      ],
    ),
  );
}

class AutomationSection extends SettingsSection {
  const AutomationSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
  });

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.bolt_outlined,
    title: s.t('Автоматизация', 'Automation'),
    child: Column(
      children: [
        switchTile(
          title: s.t('Фоновая автосинхронизация почты', 'Background auto-sync'),
          subtitle: s.t(
            'Управляет постановкой задач sync планировщиком Core',
            'Controls whether Core scheduler enqueues periodic mail sync jobs',
          ),
          value: settings.autoSyncEnabled,
          patch: (v) => SettingsPatch(autoSyncEnabled: v),
        ),
        switchTile(
          title: s.t(
            'Извлечение встреч при генерации черновика',
            'Extract meetings during drafting',
          ),
          value: settings.extractMeetings,
          patch: (v) => SettingsPatch(extractMeetings: v),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(
            Icons.verified_user_outlined,
            color: statusColors(context, 'ok').$2,
          ),
          title: Text(
            s.t(
              'Подтверждение перед отправкой: всегда включено',
              'Send confirmation: always enforced',
            ),
          ),
          subtitle: Text(
            s.t(
              'ИИ никогда не отправляет письма без вашего подтверждения signed preview_token.',
              'AI never sends mail without your explicit signed preview_token confirmation.',
            ),
          ),
        ),
      ],
    ),
  );
}

class NotificationsSection extends SettingsSection {
  const NotificationsSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
  });

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.notifications_outlined,
    title: s.t('Уведомления', 'Notifications'),
    child: Column(
      children: [
        switchTile(
          title: s.t('Уведомления включены', 'Notifications enabled'),
          value: settings.notificationsEnabled,
          patch: (v) => SettingsPatch(notificationsEnabled: v),
        ),
        switchTile(
          title: s.t('Только срочные письма', 'Urgent emails only'),
          subtitle: s.t(
            'Применяется сервером при формировании Outbox-уведомлений',
            'Enforced server-side on Outbox event importance',
          ),
          value: settings.urgentOnly,
          enabled: settings.notificationsEnabled,
          patch: (v) => SettingsPatch(urgentOnly: v),
        ),
      ],
    ),
  );
}

class QuietHoursSection extends SettingsSection {
  const QuietHoursSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
    required this.start,
    required this.end,
  });

  final TextEditingController start;
  final TextEditingController end;

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.bedtime_outlined,
    title: s.t('Тихие часы', 'Quiet Hours'),
    child: Column(
      children: [
        switchTile(
          title: s.t('Включить тихие часы', 'Enable quiet hours'),
          subtitle: s.t(
            'По часовому поясу ${settings.timezone} (поддерживается переход через полночь)',
            'Evaluated in ${settings.timezone} (supports overnight ranges)',
          ),
          value: settings.quietHoursEnabled,
          patch: (v) => SettingsPatch(quietHoursEnabled: v),
        ),
        const SizedBox(height: 8),
        savedField(
          field: ResponsiveFieldPair(
            first: TextField(
              controller: start,
              decoration: InputDecoration(
                labelText: s.t('Начало (ЧЧ:ММ)', 'Start (HH:MM)'),
              ),
            ),
            second: TextField(
              controller: end,
              decoration: InputDecoration(
                labelText: s.t('Конец (ЧЧ:ММ)', 'End (HH:MM)'),
              ),
            ),
          ),
          onSave: () => controller.saveQuietHours(start.text, end.text),
        ),
      ],
    ),
  );
}
