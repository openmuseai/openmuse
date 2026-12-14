import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_dsh_plugin/openmuse_dsh_plugin.dart';

void main() {
  test('deferred startup does not spawn or cache a completed start', () async {
    var ready = false;
    final supervisor = DshSidecarSupervisor(
      environment: {},
      canStart: () => ready,
    );
    addTearDown(supervisor.dispose);
    await Future.wait([supervisor.ensureStarted(), supervisor.ensureStarted()]);
    expect(supervisor.launchCount, 0);
    expect(supervisor.state, DshSidecarState.stopped);
    ready = true;
    await supervisor.ensureStarted();
    expect(supervisor.state, DshSidecarState.configurationRequired);
  });
}
