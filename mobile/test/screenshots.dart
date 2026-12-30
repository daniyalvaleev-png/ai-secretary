import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:secretary_app/app/app.dart';
import 'package:secretary_app/app/demo/demo_server.dart';
import 'package:secretary_app/shared/api/api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Снимает экраны показа для README:
///
///     flutter test --update-goldens test/screenshots.dart
void main() {
  testWidgets('экраны телефона', (tester) async {
    await tester.runAsync(_loadFonts);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    tester.view
      ..physicalSize = const Size(780, 1688)
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    debugDisableShadows = false;

    Future<void> shoot(String name) => expectLater(
      find.byType(SecretaryApp),
      matchesGoldenFile('../docs/screenshots/app-$name.png'),
    );
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(SecretaryApp(api: ApiClient()));
    await tester.pumpAndSettle();
    await shoot('login');
    await tap(find.text('Посмотреть без сервера'));
    await shoot('inbox');
    await tap(find.text('Созвон по проекту'));
    await tester.tap(find.text('Подтвердить'));
    await tester.pump(DemoServer.workTime);
    await tester.pumpAndSettle();
    await shoot('email');
    await tap(find.byType(BackButton));
    for (final (tab, name) in [
      ('Календарь', 'calendar'),
      ('Аккаунты', 'accounts'),
      ('Задачи', 'jobs'),
      ('Настройки', 'settings'),
    ]) {
      await tap(find.text(tab).last);
      await shoot(name);
    }

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
    debugDisableShadows = true;
  });
}

/// Тесты рисуют текст квадратами, пока им не дать настоящие шрифты.
Future<void> _loadFonts() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final family in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(family['family'] as String);
    for (final font in (family['fonts'] as List).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
  final fonts = Directory(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts',
  );
  final roboto = FontLoader('Roboto');
  for (final file in fonts.listSync().whereType<File>()) {
    if (RegExp(r'Roboto-(Regular|Medium|Bold)\.ttf$').hasMatch(file.path)) {
      roboto.addFont(
        file.readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
      );
    }
  }
  await roboto.load();
}
