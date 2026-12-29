import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile_plugin_runtime/openmuse_mobile_plugin_runtime.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('guest preview validates without reaching the network', () async {
    var attempts = 0;
    await HttpOverrides.runZoned(
      () async {
        final surface = MobileWidgetCatalog.surface();
        addTearDown(surface.dispose);
        MobileWidgetCatalog.apply(surface, [
          {
            'version': 'v0.9',
            'createSurface': {
              'surfaceId': 'main',
              'catalogId': MobileWidgetCatalog.catalogId,
            },
          },
          {
            'version': 'v0.9',
            'updateComponents': {
              'surfaceId': 'main',
              'components': [
                {'id': 'root', 'component': 'Text', 'text': 'Preview'},
              ],
            },
          },
        ]);
        await Future<void>.delayed(Duration.zero);
        expect(attempts, 0);
        // The scoped policy must not change unrelated HTTP clients.
        expect(() => HttpClient(), throwsA(isA<SocketException>()));
        expect(attempts, 1);
      },
      createHttpClient: (_) {
        attempts++;
        throw const SocketException('unexpected external HTTP client');
      },
    );
  });
}
