import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config_io.dart';
import 'package:openmuse_mobile/host/system_proxy.dart';

void main() {
  test('OS route DTO supports explicit ordered HTTP/direct routes only', () {
    expect(
      ServiceProxyRoute.resolve(
        decodeSystemProxyRoutes([
          {'type': 'HTTP', 'host': '127.0.0.1', 'port': 8888},
          {'type': 'DIRECT'},
        ]),
      ),
      'PROXY 127.0.0.1:8888; DIRECT',
    );
    for (final value in [
      null,
      [],
      [
        {'type': 'SOCKS'},
      ],
      [
        {'type': 'HTTP', 'host': 'bad; DIRECT', 'port': 8888},
      ],
      [
        {'type': 'HTTP', 'host': 'localhost', 'port': '8888'},
      ],
    ]) {
      expect(() => decodeSystemProxyRoutes(value), throwsFormatException);
    }
  });
}
