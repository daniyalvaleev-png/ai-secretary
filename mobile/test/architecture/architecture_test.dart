import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/architecture.dart';

void main() {
  test('код в lib следует FSD и чистой архитектуре', () {
    final root = Directory('lib');
    final files = {
      for (final file in root.listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart'))
          file.path.replaceAll(r'\', '/').substring('lib/'.length): file
              .readAsStringSync(),
    };
    expect(files.length, greaterThan(100));
    expect(findViolations(files).join('\n'), isEmpty);
  });

  group('проверка замечает', () {
    void forbids(String name, String from, String to, String reason) =>
        test(name, () {
          final found = findViolations({from: "import '$to';"});
          expect(found.single, endsWith(reason));
        });

    forbids(
      'импорт из слоя выше',
      'entities/email/ui/pill.dart',
      '../../../pages/inbox/inbox.dart',
      'импорт из слоя выше',
    );
    forbids(
      'страницу, которая знает о соседней',
      'pages/inbox/ui/inbox_page.dart',
      '../../email/email.dart',
      'импорт соседа по слою',
    );
    forbids(
      'обход публичного файла',
      'pages/inbox/ui/inbox_page.dart',
      '../../../entities/email/model/email.dart',
      'импорт в обход публичного файла',
    );
    forbids(
      'запрос к серверу из экрана',
      'pages/inbox/ui/inbox_page.dart',
      '../../../shared/api/api_client.dart',
      'логика и экраны не знают, откуда данные',
    );
    forbids(
      'реализацию хранилища в экране',
      'entities/email/ui/pill.dart',
      '../api/draft_store.dart',
      'экран обращается к данным напрямую',
    );
    forbids(
      'логику, которая зависит от экрана',
      'pages/inbox/model/inbox_controller.dart',
      '../ui/inbox_page.dart',
      'логика зависит от ui',
    );
    forbids(
      'Flutter в сущности',
      'entities/email/model/email.dart',
      'package:flutter/widgets.dart',
      'сущность зависит от внешней библиотеки',
    );
    forbids(
      'перевод интерфейса в сущности',
      'entities/email/model/email.dart',
      '../../../shared/i18n/l10n.dart',
      'сущность зависит от внешнего слоя',
    );
    forbids(
      'виджеты в логике экрана',
      'pages/inbox/model/inbox_controller.dart',
      'package:material_ui/material_ui.dart',
      'логика зависит от внешней библиотеки',
    );
    forbids(
      'файл вне слоёв',
      'utils/helpers.dart',
      'dart:async',
      'файл лежит вне слоёв',
    );
  });

  test('приложению можно выбирать реализации', () {
    expect(
      findViolations({
        'app/di/app_dependencies.dart':
            "import '../../entities/email/api/http_email_repository.dart';\n"
            "import '../../shared/api/api_client.dart';",
      }),
      isEmpty,
    );
  });
}
