import 'package:flutter_test/flutter_test.dart';
import 'package:muse_resource_center/muse_resource_center.dart';
import 'trusted_reference_source_test.dart' as fixture;

void main() {
  test(
    'Hub observed content version does not pin a live caller intent',
    () async {
      final hub = ResourceCenterHub(scope: 'test');
      final provider = fixture.Cloud(hub);
      hub.register(provider);
      final opened = await hub.resolve(
        ResourceReference(identity: provider.source.identity('doc')),
        hub.access('ui'),
      );
      expect(opened.reference.version, opened.content.record.version);
      expect(opened.reference.pinned, isTrue);
      expect(opened.versionPinned, isFalse);
      // A direct versioned construction without caller-intent provenance stays conservative.
      expect(
        OpenedResource(
          reference: opened.reference,
          content: opened.content,
        ).versionPinned,
        isTrue,
      );
      expect(
        opened.content.record.toJson().containsKey('versionPinned'),
        isFalse,
      );
      await hub.dispose();
    },
  );
  test(
    'Hub exact-version callers stay pinned and version mismatch still rejects',
    () async {
      final hub = ResourceCenterHub(scope: 'test');
      final provider = fixture.Cloud(hub);
      hub.register(provider);
      final live = await hub.resolve(
        ResourceReference(identity: provider.source.identity('doc')),
        hub.access('ui'),
      );
      final pinned = await hub.resolve(
        live.content.record.reference(pin: true),
        hub.access('ui'),
      );
      expect(pinned.versionPinned, isTrue);
      expect(pinned.reference.version, live.content.record.version);
      await expectLater(
        hub.resolve(
          ResourceReference(
            identity: provider.source.identity('doc'),
            version: ResourceVersion(
              revision: 'different',
              digest: live.content.record.version.digest,
            ),
          ),
          hub.access('ui'),
        ),
        throwsA(
          isA<ResourceFailure>().having(
            (e) => e.code,
            'code',
            'VERSION_MISMATCH',
          ),
        ),
      );
      await hub.dispose();
    },
  );
}
