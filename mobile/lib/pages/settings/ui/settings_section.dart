import 'package:material_ui/material_ui.dart';

import '../../../entities/user_settings/user_settings.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/settings_controller.dart';

/// Общее для разделов: язык, логика и текущие настройки.
abstract class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.s,
    required this.controller,
    required this.settings,
  });

  final S s;
  final SettingsController controller;
  final UserSettings settings;

  /// Пока сохраняется одна правка, остальные закрыты.
  ValueChanged<T>? savingValue<T>(
    SettingsPatch Function(T value) patch, {
    Phrase? Function(T value)? done,
  }) => controller.saving
      ? null
      : (value) => controller.save(patch(value), done: done?.call(value));

  Widget switchTile({
    required String title,
    String? subtitle,
    required bool value,
    required SettingsPatch Function(bool value) patch,
    bool enabled = true,
  }) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    value: value,
    onChanged: enabled ? savingValue(patch) : null,
  );

  /// Поле с кнопкой «Сохранить».
  Widget savedField({required Widget field, required VoidCallback onSave}) =>
      ResponsiveFieldAction(
        field: field,
        action: FilledButton(
          onPressed: controller.saving ? null : onSave,
          child: Text(s.save),
        ),
      );

  Widget hint(BuildContext context, String text) => Text(
    text,
    style: Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
  );
}
