import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';

void main() {
  test('workspace messages are exported in the same namespaces as their packs', () {
    final catalog = OpenMuseCatalog.builtIn;
    for (final pair in {
      'dsh': 'dsh.confirm.ai.data.sharing.in.the.agent.pane',
      'shell': 'shell.local.workspace',
      'files': 'files.smartdocument.read.only',
    }.entries) {
      for (final locale in ['en', 'zh-Hans']) {
        final data = catalog.namespaceData(locale, pair.key);
        expect((data['messages'] as Map).containsKey(pair.value), isTrue);
        expect(catalog.format(locale, pair.value), isNot(pair.value));
      }
      expect(
        catalog.format('en', pair.value),
        isNot(catalog.format('zh-Hans', pair.value)),
      );
    }
  });
}
