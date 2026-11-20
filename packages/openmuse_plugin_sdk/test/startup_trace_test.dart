import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

void main() {
  test('timings are bounded, immutable, and reject content as stage names', () {
    final trace = StartupTrace();
    expect(() => trace.mark('https://secret/token'), throwsArgumentError);
    for (var i = 0; i < 270; i++) {
      trace.mark('fixture.ready');
    }
    expect(StartupTrace.recent.length, 256);
    expect(
      StartupTrace.recent.last.keys,
      unorderedEquals(['flow', 'stage', 'elapsedMs', 'processElapsedMs', 'ok']),
    );
    expect(
      () => StartupTrace.recent.last['secret'] = 'value',
      throwsUnsupportedError,
    );
  });
  test('failure emits a terminal span without exception contents', () async {
    final trace = StartupTrace();
    await expectLater(
      trace.measure('fixture.read', () async => throw StateError('secret')),
      throwsStateError,
    );
    expect(StartupTrace.recent.last['ok'], false);
    expect(StartupTrace.recent.last.toString(), isNot(contains('secret')));
  });
}
