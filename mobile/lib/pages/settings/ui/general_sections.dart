import 'package:material_ui/material_ui.dart';

import '../../../entities/mail_account/mail_account.dart';
import '../../../entities/user_settings/user_settings.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/layout_primitives.dart';
import 'settings_section.dart';

class ProfileSection extends SettingsSection {
  const ProfileSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
    required this.login,
    required this.field,
    required this.onOpenOnboarding,
  });

  final String login;
  final TextEditingController field;
  final VoidCallback onOpenOnboarding;

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.person_outline,
    title: s.t('Профиль пользователя', 'User Profile'),
    trailing: TextButton.icon(
      onPressed: onOpenOnboarding,
      icon: const Icon(Icons.auto_fix_high, size: 16),
      label: Text(s.t('Мастер настройки', 'Setup Wizard')),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        hint(context, '${s.t('Логин', 'Login')}: $login'),
        const SizedBox(height: 10),
        savedField(
          field: TextField(
            controller: field,
            decoration: InputDecoration(
              labelText: s.t('Отображаемое имя', 'Display name'),
            ),
          ),
          onSave: () => controller.save(
            SettingsPatch(displayName: field.text.trim()),
            done: const Phrase('Профиль обновлён', 'Profile updated'),
          ),
        ),
      ],
    ),
  );
}

class AppearanceSection extends SettingsSection {
  const AppearanceSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
  });

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.palette_outlined,
    title: s.t('Внешний вид', 'Appearance'),
    child: ThemeModeChoice(
      s: s,
      showIcons: MediaQuery.sizeOf(context).width >= 430,
      selected: settings.themeMode,
      onChanged: savingValue((mode) => SettingsPatch(themeMode: mode)),
    ),
  );
}

class LanguageSection extends SettingsSection {
  const LanguageSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
  });

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.translate,
    title: s.t('Язык и регион', 'Language & Region'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SegmentedChoice(
          options: const [
            (value: 'ru', label: 'Русский (ru)', icon: null),
            (value: 'en', label: 'English (en)', icon: null),
          ],
          selected: s.isEn ? 'en' : 'ru',
          onChanged: savingValue<String>(
            (language) => SettingsPatch(language: language),
            // Сообщение — на том языке, который только что выбрали.
            done: (language) => Phrase.plain(
              language == 'en'
                  ? 'Language switched to English'
                  : 'Язык переключён на русский',
            ),
          ),
        ),
        const SizedBox(height: 8),
        hint(
          context,
          s.t(
            'Применяется в интерфейсе, ответах ИИ-агента, событиях Outbox и ошибках календаря.',
            'Applied across UI, AI Agent drafts, Outbox events, and Calendar MCP responses.',
          ),
        ),
      ],
    ),
  );
}

class TimezoneSection extends SettingsSection {
  const TimezoneSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
    required this.field,
  });

  final TextEditingController field;

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.public,
    title: s.t('Часовой пояс', 'Timezone'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ChipChoice<String>(
          options: timezoneOptions(),
          selected: settings.timezone,
          onChanged: controller.saving
              ? null
              : (zone) {
                  field.text = zone;
                  controller.save(
                    SettingsPatch(timezone: zone),
                    done: Phrase(
                      'Часовой пояс: $zone',
                      'Timezone updated: $zone',
                    ),
                  );
                },
        ),
        const SizedBox(height: 10),
        savedField(
          field: TextField(
            controller: field,
            decoration: InputDecoration(
              labelText: s.t('IANA-пояс', 'IANA timezone'),
            ),
          ),
          onSave: () => controller.save(
            SettingsPatch(timezone: field.text.trim()),
            done: const Phrase('Часовой пояс сохранён', 'Timezone saved'),
          ),
        ),
      ],
    ),
  );
}

class AccountsSection extends SettingsSection {
  const AccountsSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
    required this.accounts,
    required this.onOpenAccounts,
  });

  final List<MailAccount> accounts;
  final VoidCallback onOpenAccounts;

  @override
  Widget build(BuildContext context) {
    // Пока список ящиков не загружен, показываем числа из настроек.
    final total = accounts.isEmpty ? settings.accountsTotal : accounts.length;
    final enabled = accounts.isEmpty
        ? settings.accountsEnabled
        : accounts.where((a) => a.enabled).length;
    return SectionCard(
      icon: Icons.alternate_email,
      title: s.t('Почтовые аккаунты', 'Mail Accounts'),
      trailing: FilledButton.tonal(
        onPressed: onOpenAccounts,
        child: Text(s.t('Управлять', 'Manage')),
      ),
      child: Text(
        s.t(
          'Подключено: $total · Активных: $enabled',
          'Connected: $total · Enabled: $enabled',
        ),
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
  }
}
