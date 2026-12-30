import 'package:material_ui/material_ui.dart';

import '../../../entities/user_settings/user_settings.dart';

/// Поля ввода экрана настроек.
class SettingsFields {
  SettingsFields(UserSettings s)
    : displayName = TextEditingController(text: s.displayName),
      timezone = TextEditingController(text: s.timezone),
      syncInterval = TextEditingController(
        text: '${s.defaultSyncIntervalSeconds}',
      ),
      signature = TextEditingController(text: s.signature),
      quietStart = TextEditingController(text: s.quietHoursStart),
      quietEnd = TextEditingController(text: s.quietHoursEnd);

  final TextEditingController displayName;
  final TextEditingController timezone;
  final TextEditingController syncInterval;
  final TextEditingController signature;
  final TextEditingController quietStart;
  final TextEditingController quietEnd;
  final currentPassword = TextEditingController();
  final newPassword = TextEditingController();

  /// Подставляет свежие значения, не трогая поля, которые пользователь правит.
  void follow(UserSettings before, UserSettings after) {
    void sync(TextEditingController field, Object old, Object fresh) {
      if (field.text == '$old') field.text = '$fresh';
    }

    sync(displayName, before.displayName, after.displayName);
    sync(timezone, before.timezone, after.timezone);
    sync(
      syncInterval,
      before.defaultSyncIntervalSeconds,
      after.defaultSyncIntervalSeconds,
    );
    sync(signature, before.signature, after.signature);
    sync(quietStart, before.quietHoursStart, after.quietHoursStart);
    sync(quietEnd, before.quietHoursEnd, after.quietHoursEnd);
  }

  void clearPasswords() {
    currentPassword.clear();
    newPassword.clear();
  }

  void dispose() {
    for (final field in [
      displayName,
      timezone,
      syncInterval,
      signature,
      quietStart,
      quietEnd,
      currentPassword,
      newPassword,
    ]) {
      field.dispose();
    }
  }
}
