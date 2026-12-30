import 'settings_patch.dart';
import 'user_settings.dart';

abstract interface class SettingsRepository {
  Future<UserSettings> load();

  /// [expectedVersion] — версия, которую видел пользователь. Если настройки с тех
  /// пор изменили на другом устройстве, сервер откажет, а не затрёт чужую правку.
  Future<UserSettings> save(
    SettingsPatch patch, {
    required int expectedVersion,
  });
}
