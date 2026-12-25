import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile/workbuddy/cloud_desktop.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_controller.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_models.dart';
import 'package:openmuse_workspace_paired/openmuse_workspace_paired.dart';

void main() {
  final region = Uri.https('cn.example.test');
  AccountDevice device(
    String ref, {
    bool cloud = false,
    bool online = true,
    String platform = 'linux',
    Uri? origin,
    int seen = 0,
    bool transport = true,
    AccountDeviceKind kind = AccountDeviceKind.desktop,
  }) => AccountDevice(
    deviceRef: ref,
    displayName: ref,
    kind: kind,
    platform: platform,
    capabilities: {
      if (cloud) 'desktop.cloud',
      if (transport) 'paired-desktop.transport',
    },
    online: online,
    transportOrigin: origin ?? region,
    lastSeenAt: DateTime.fromMillisecondsSinceEpoch(seen),
  );
  List<String> order(List<AccountDevice> devices, {String? connected}) =>
      automaticDesktops(
        devices,
        relay: region,
        connectedRef: connected,
      ).map((d) => d.deviceRef).toList();

  test('connected desktop, other desktops, then managed Linux', () {
    expect(
      order([
        device('cloud', cloud: true, seen: 5),
        device('new', platform: 'macos', seen: 4),
        device('active', platform: 'windows'),
      ], connected: 'active'),
      ['active', 'new', 'cloud'],
    );
    expect(
      order([
        device('cloud', cloud: true),
        device('local'),
      ], connected: 'cloud'),
      ['local', 'cloud'],
    );
  });
  test('offline Desktop falls through to Linux, then cloud chat', () {
    expect(order([device('local', online: false), device('vm', cloud: true)]), [
      'vm',
    ]);
    expect(order([device('vm', cloud: true, online: false)]), isEmpty);
    expect(order([]), isEmpty);
  });
  test(
    'ignore wrong region, unsafe origin, unsupported and non-desktop devices',
    () {
      expect(
        order([
          device('overseas', origin: Uri.https('us.example.test')),
          device('http', origin: Uri.http('cn.example.test')),
          device('path', origin: region.resolve('/redirect')),
          device('phone', kind: AccountDeviceKind.mobile),
          device('no relay', transport: false),
          device('wrong OS', platform: 'macos', cloud: true),
        ]),
        isEmpty,
      );
    },
  );
  test('choosing the default explicitly pins it until account reset', () {
    final controller = WorkBuddyController();
    addTearDown(controller.dispose);
    const desktop = WbDevice(
      id: 'paired.local',
      name: 'Office',
      kind: WbDeviceKind.local,
    );
    controller.upsertDevice(desktop);
    controller.selectDevice(kCloudDeviceId, automatic: true);
    expect(controller.hasDeviceChoice, isFalse);
    controller.selectDevice(desktop.id, automatic: true);
    expect(controller.selectedDeviceId, desktop.id);
    controller.selectDevice(kCloudDeviceId, automatic: true);
    controller.selectDevice(kCloudDeviceId);
    controller.selectDevice(desktop.id, automatic: true);
    expect(controller.selectedDeviceId, kCloudDeviceId);
    expect(controller.hasDeviceChoice, isTrue);
    controller.resetAccountWorkspaceProjection();
    expect(controller.hasDeviceChoice, isFalse);
  });
}
