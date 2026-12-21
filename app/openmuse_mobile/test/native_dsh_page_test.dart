import 'package:flutter/widgets.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_mobile/native_dsh_page.dart';
import 'package:openmuse_mobile_core/openmuse_mobile_core.dart';

void main() {
  testWidgets('captured delivery route propagates failure and supports retry', (
    tester,
  ) async {
    ResourceLinkRouting? captured;
    var connected = false;
    final attempts = <ResourceLocator>[];
    await tester.pumpWidget(
      ResourceLinkRouting(
        open: (_) async {},
        tryLocate: (locator) async {
          attempts.add(locator);
          return connected;
        },
        child: Builder(
          builder: (outer) => ResourceLinkRouting.capture(
            outer,
            Builder(
              builder: (inner) {
                captured = ResourceLinkRouting.maybeOf(inner);
                return const SizedBox();
              },
            ),
          ),
        ),
      ),
    );
    expect(captured?.locate, isNotNull);
    await expectLater(
      openPresentedResource(captured, 'session', 17, 2),
      throwsA(isA<ResourceFailure>()),
    );
    connected = true;
    await openPresentedResource(captured, 'session', 17, 2);
    expect(attempts, hasLength(2));
    for (final locator in attempts) {
      expect(locator.owner, 'dsh');
      expect(locator.kind, 'presented');
      expect(locator.context, {'sessionId': 'session', 'seq': 17, 'index': 2});
    }
  });

  test(
    'legacy delivery route remains supported and missing route fails',
    () async {
      var opened = false;
      final route = ResourceLinkRouting(
        open: (_) async {},
        locate: (_) async {
          opened = true;
        },
        child: const SizedBox(),
      );
      await openPresentedResource(route, 'session', 1, 0);
      expect(opened, isTrue);
      await expectLater(
        openPresentedResource(null, 'session', 1, 0),
        throwsA(isA<ResourceFailure>()),
      );
    },
  );

  test('running Desktop session wins native selection', () {
    const descriptor = DshSessionDescriptor(
      sessionRef: 'paired:1',
      origin: 'http://127.0.0.1:1234',
      path: '/u/grant',
      generation: 1,
      allowInsecureLoopback: true,
    );
    final selected = chooseNativeDshSession(descriptor, const [
      DshNativeSessionSummary(
        sessionId: 'older',
        updatedAt: 1,
        running: false,
        blank: false,
      ),
      DshNativeSessionSummary(
        sessionId: 'desktop-live',
        updatedAt: 2,
        running: true,
        blank: false,
      ),
    ]);
    expect(selected?.sessionId, 'desktop-live');
  });
}
