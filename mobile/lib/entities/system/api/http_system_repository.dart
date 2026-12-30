import '../../../shared/api/api_client.dart';
import '../model/system.dart';
import '../model/system_repository.dart';
import 'system_dto.dart';

class HttpSystemRepository implements SystemRepository {
  HttpSystemRepository(this._api);

  final ApiClient _api;

  @override
  Future<Map<String, String>> status() async {
    final data = await _api.sendForMap('GET', '/api/status');
    return data.map((name, value) => MapEntry(name, value.toString()));
  }

  @override
  Future<BackupStatus> backup() async =>
      backupStatusFromJson(await _api.sendForMap('GET', '/api/backup/status'));

  @override
  Future<Map<String, dynamic>> exportMetadata() =>
      _api.sendForMap('GET', '/api/backup/export');
}
