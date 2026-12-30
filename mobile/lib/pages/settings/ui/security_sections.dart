import 'package:material_ui/material_ui.dart';

import '../../../entities/session/session.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/pill.dart';
import 'settings_fields.dart';
import 'settings_section.dart';

class PasswordSection extends SettingsSection {
  const PasswordSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
    required this.fields,
  });

  final SettingsFields fields;

  Future<void> _change() async {
    final changed = await controller.changePassword(
      fields.currentPassword.text,
      fields.newPassword.text,
    );
    if (changed && !controller.isDisposed) fields.clearPasswords();
  }

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.shield_outlined,
    title: s.t('Безопасность', 'Security'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        hint(
          context,
          s.t(
            'Смена пароля немедленно отзывает все остальные сессии через auth_version.',
            'Changing your password immediately revokes all other sessions via auth_version.',
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: fields.currentPassword,
          obscureText: true,
          decoration: InputDecoration(
            labelText: s.t('Текущий пароль', 'Current password'),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: fields.newPassword,
          obscureText: true,
          decoration: InputDecoration(
            labelText: s.t(
              'Новый пароль (мин. 10 символов)',
              'New password (min 10 chars)',
            ),
          ),
        ),
        const SizedBox(height: 10),
        FilledButton.tonal(
          onPressed: controller.saving ? null : _change,
          child: Text(s.t('Обновить пароль', 'Update password')),
        ),
      ],
    ),
  );
}

class SessionsSection extends SettingsSection {
  const SessionsSection({
    super.key,
    required super.s,
    required super.controller,
    required super.settings,
    required this.onSignOut,
    required this.onSignOutEverywhere,
  });

  final VoidCallback onSignOut;
  final VoidCallback onSignOutEverywhere;

  @override
  Widget build(BuildContext context) => SectionCard(
    icon: Icons.devices_outlined,
    title: s.t('Сессии и устройства', 'Sessions & Devices'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (controller.sessions.isEmpty)
          Text(
            s.t('Текущая сессия активна', 'Current session active'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        for (final session in controller.sessions) _session(context, session),
        const Divider(),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: onSignOut,
              icon: const Icon(Icons.logout, size: 16),
              label: Text(s.t('Выйти на этом устройстве', 'Sign out here')),
            ),
            OutlinedButton.icon(
              onPressed: onSignOutEverywhere,
              icon: const Icon(Icons.phonelink_erase, size: 16),
              label: Text(
                s.t('Выйти на всех устройствах', 'Sign out everywhere'),
              ),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _session(BuildContext context, SessionInfo session) {
    final (bg, fg) = statusColors(context, 'ok');
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(
        session.current ? Icons.verified : Icons.laptop_mac,
        size: 20,
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(session.deviceLabel, overflow: TextOverflow.ellipsis),
          ),
          if (session.current) ...[
            const SizedBox(width: 8),
            Pill(label: s.t('Текущая', 'Current'), bg: bg, fg: fg),
          ],
        ],
      ),
      subtitle: Text(
        '${s.t('Создана', 'Created')}: ${fullDate(session.createdAt, isEn: s.isEn)}\n'
        '${s.t('Истекает', 'Expires')}: ${fullDate(session.expiresAt, isEn: s.isEn)}',
      ),
      // Отозвать текущую сессию — то же, что выйти.
      trailing: TextButton(
        onPressed: controller.isRevoking(session)
            ? null
            : session.current
            ? onSignOut
            : () => controller.revoke(session),
        child: Text(s.t('Отозвать', 'Revoke')),
      ),
    );
  }
}
