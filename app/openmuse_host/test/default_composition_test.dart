import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'the resolved default Host has no optional native Office source graph',
    () {
      final config =
          jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())
              as Map;
      final packages = config['packages'] as List;
      final names = packages.map((value) => (value as Map)['name']).toSet();
      expect(names, isNot(contains('openmuse_native_office')));
      for (final name in [
        'word_editor',
        'word_render',
        'spreadsheet_editor',
        'pdfium_flutter',
        'openmuse_word_product',
        'openmuse_spreadsheet_product',
      ]) {
        expect(
          names,
          isNot(contains(name)),
          reason: '$name is explicitly optional',
        );
      }
      final adapter = packages.singleWhere(
        (p) => p['name'] == 'pdf_rebuild_flutter',
      );
      expect(
        Uri.parse(adapter['rootUri'] as String).path,
        matches(r'/pdf-product/sdk/?$'),
      );
      for (final value in packages) {
        final source = (value as Map)['rootUri'] as String;
        expect(Uri.parse(source).pathSegments, isNot(contains('ioffice')));
      }
    },
  );
}
