import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage_windows/flutter_secure_storage_windows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:secretary_app/shared/storage/client_storage.dart';

class _TemporaryPathProvider extends PathProviderPlatform {
  _TemporaryPathProvider(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Windows DPAPI vault encrypts and restores test values', () async {
    final directory = await Directory.systemTemp.createTemp(
      'aisec-dpapi-test-',
    );
    final previous = PathProviderPlatform.instance;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    PathProviderPlatform.instance = _TemporaryPathProvider(directory.path);
    FlutterSecureStorageWindows.registerWith();
    try {
      const marker = 'synthetic-session-and-draft';
      await ClientStorage.vault.write(key: 'fixture', value: marker);
      final file = File('${directory.path}/flutter_secure_storage.dat');
      expect(await file.exists(), isTrue);
      expect(
        utf8.decode(await file.readAsBytes(), allowMalformed: true),
        isNot(contains(marker)),
      );
      FlutterSecureStorageWindows.registerWith();
      expect(await ClientStorage.vault.read(key: 'fixture'), marker);
      await ClientStorage.vault.delete(key: 'fixture');
      expect(await ClientStorage.vault.read(key: 'fixture'), isNull);
    } finally {
      PathProviderPlatform.instance = previous;
      debugDefaultTargetPlatformOverride = null;
      await directory.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);
}
