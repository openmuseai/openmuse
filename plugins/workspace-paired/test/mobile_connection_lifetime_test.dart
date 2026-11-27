import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_workspace_paired/openmuse_workspace_paired.dart';

void main() {
  test(
    'disconnect permits a new discovery connection without an old result overwriting it',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final arrived = Completer<void>(), release = Completer<void>();
      var requests = 0;
      server.listen((request) async {
        await request.drain<void>();
        final number = ++requests;
        if (number == 1) {
          arrived.complete();
          await release.future;
        }
        try {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'accountRef': 'account-1',
              'deviceRef': 'desktop-1',
              'workspaceRef': 'workspace-1',
              'workspaceTitle': 'Workspace',
              'grantRef': 'grant-$number',
              'expiresAtMs': DateTime.now()
                  .add(const Duration(minutes: 10))
                  .millisecondsSinceEpoch,
              'session': {
                'sessionRef': 'session-$number',
                'origin': origin.toString(),
                'path': '/u/fixture',
                'generation': number,
                'allowInsecureLoopback': true,
              },
            }),
          );
          await request.response.close();
        } on Object {
          /* The disconnected consumer is expected to close. */
        }
      });
      final auth = _Authentication();
      final directoryClient = AccountDeviceDirectoryClient(
        cloudOrigin: origin,
        accessToken: () async => 'fixture-token',
        allowInsecureLoopback: true,
      );
      final directory = AccountDeviceDirectoryController(
        authentication: auth,
        client: directoryClient,
        registration: () => const AccountDeviceRegistration(
          deviceRef: 'mobile-1',
          displayName: 'Phone',
          platform: 'android',
          kind: AccountDeviceKind.mobile,
          capabilities: {},
        ),
      );
      final controller = PairedDesktopMobileController.discovered(
        directory: directory,
        accessToken: () async => 'fixture-token',
        requesterDeviceRef: 'mobile-1',
        allowInsecureLoopback: true,
        allowInsecurePrivateNetworkForTesting: false,
      );
      final device = AccountDevice(
        deviceRef: 'desktop-1',
        displayName: 'Desktop',
        platform: 'macos',
        kind: AccountDeviceKind.desktop,
        capabilities: {'paired-desktop.transport'},
        lastSeenAt: DateTime.now(),
        online: true,
        transportOrigin: origin,
      );
      try {
        final old = controller.connectDevice(device);
        await arrived.future.timeout(const Duration(seconds: 3));
        controller.disconnect();
        expect(
          await controller
              .connectDevice(device)
              .timeout(const Duration(seconds: 3)),
          true,
        );
        expect(controller.snapshot.connection!.grantRef, 'grant-2');
        release.complete();
        expect(await old.timeout(const Duration(seconds: 3)), false);
        expect(controller.snapshot.connection!.grantRef, 'grant-2');
      } finally {
        if (!release.isCompleted) release.complete();
        controller.dispose();
        directory.dispose();
        directoryClient.close();
        auth.dispose();
        await server.close(force: true);
      }
    },
  );
  for (final dispose in [false, true]) {
    test(
      '${dispose ? 'dispose' : 'disconnect'} rejects an in-flight pairing result',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final origin = 'http://127.0.0.1:${server.port}';
        final arrived = Completer<void>(), release = Completer<void>();
        server.listen((request) async {
          await request.drain<void>();
          arrived.complete();
          await release.future;
          try {
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'accountRef': 'account-1',
                'deviceRef': 'desktop-1',
                'workspaceRef': 'workspace-1',
                'workspaceTitle': 'Workspace',
                'grantRef': 'fixture-grant',
                'expiresAtMs': DateTime.now()
                    .add(const Duration(minutes: 10))
                    .millisecondsSinceEpoch,
                'session': {
                  'sessionRef': 'session-1',
                  'origin': origin,
                  'path': '/u/fixture',
                  'generation': 1,
                  'allowInsecureLoopback': true,
                },
              }),
            );
            await request.response.close();
          } on Object {
            /* The canceled HTTP consumer may already be gone. */
          }
        });
        final client = PairedDesktopClient(
          origin: Uri.parse(origin),
          accessToken: () async => 'fixture-token',
          deviceRef: 'mobile-1',
          allowInsecureLoopback: true,
        );
        final controller = PairedDesktopMobileController.direct(client);
        var disposed = false;
        try {
          final pending = controller.pair('fixture-code');
          await arrived.future.timeout(const Duration(seconds: 3));
          if (dispose) {
            controller.dispose();
            disposed = true;
          } else {
            controller.disconnect();
          }
          release.complete();
          expect(await pending.timeout(const Duration(seconds: 3)), false);
          if (!dispose) {
            expect(controller.snapshot.connection, isNull);
            expect(controller.snapshot.connecting, false);
            expect(controller.snapshot.failureMessage, isNull);
          }
        } finally {
          if (!release.isCompleted) release.complete();
          if (!disposed) controller.dispose();
          await server.close(force: true);
        }
      },
    );
  }
}

final class _Authentication extends ChangeNotifier
    implements OpenMuseAuthenticationController {
  @override
  OpenMuseAuthenticationSnapshot get snapshot =>
      const OpenMuseAuthenticationSnapshot.signedOut();
  @override
  Future<String?> accessToken({bool forceRefresh = false}) async =>
      'fixture-token';
  @override
  Future<void> restore() async {}
  @override
  Future<void> signInWithPassword(String email, String password) async {}
  @override
  Future<void> signOut() async {}
}
