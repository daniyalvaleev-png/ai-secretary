import '../../../shared/api/api_client.dart';
import '../model/settings_patch.dart';
import '../model/settings_repository.dart';
import '../model/user_settings.dart';
import 'settings_patch_dto.dart';
import 'user_settings_dto.dart';

class HttpSettingsRepository implements SettingsRepository {
  HttpSettingsRepository(this._api);

  final ApiClient _api;

  @override
  Future<UserSettings> load() async =>
      userSettingsFromJson(await _api.sendForMap('GET', '/api/settings'));

  @override
  Future<UserSettings> save(
    SettingsPatch patch, {
    required int expectedVersion,
  }) async => userSettingsFromJson(
    await _api.sendForMap(
      'PATCH',
      '/api/settings',
      body: {
        ...settingsPatchToJson(patch),
        'expected_version': expectedVersion,
      },
    ),
  );
}
