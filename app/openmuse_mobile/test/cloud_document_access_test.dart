import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile/host/cloud_document_access.dart';
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'package:openmuse_mobile_core/openmuse_mobile_core.dart';

void main() {
  const workspace = '10000000-0000-0000-0000-000000000001';
  const file = '20000000-0000-0000-0000-000000000001';
  const tick = Duration(milliseconds: 15);
  late HttpServer server;
  late AppFlowyCloudWorkspaceService service;
  late CloudDocumentAccess access;
  late String role;
  late bool shared, offline;
  late int reads;
  late int starts;
  late Completer<void> pollStarted;
  late Completer<void> received;

  setUp(() async {
    role = 'Guest';
    shared = true;
    offline = false;
    reads = 0;
    starts = 0;
    pollStarted = Completer<void>();
    received = Completer<void>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    service = AppFlowyCloudWorkspaceService(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      accessToken: () async {
        starts++;
        if (starts == 2) pollStarted.complete();
        return 'fixture';
      },
      deviceId: 'mobile-access-test',
      allowHttpForTesting: true,
    );
    access = CloudDocumentAccess(service, workspace, file);
    unawaited(
      server.forEach((request) async {
        expect(request.method, 'GET');
        reads++;
        if (reads == 2) received.complete();
        if (offline) {
          request.response.statusCode = 503;
        } else {
          final Object data;
          if (request.uri.path == '/api/workspace') {
            data = [
              if (role.isNotEmpty) {'workspace_id': workspace, 'role': role},
            ];
          } else {
            expect(
              request.uri.path,
              '/api/sharing/workspace/$workspace/view/$workspace',
            );
            data = {
              'view_id': workspace,
              'children': [
                if (shared) {'view_id': file, 'layout': 0, 'children': []},
              ],
            };
          }
          request.response.write(jsonEncode({'code': 0, 'data': data}));
        }
        await request.response.close();
      }),
    );
  });
  tearDown(() async {
    service.closeClient();
    await server.close(force: true);
  });

  test(
    'guest only sees the explicitly shared document and loses it on revoke',
    () async {
      final first = await access.read();
      expect(first, DocumentPermission.readOnly);
      shared = false;
      await access
          .revoked(first, interval: tick)
          .first
          .timeout(const Duration(seconds: 3));
      expect(await access.read(), DocumentPermission.denied);
    },
  );

  test(
    'role downgrade ends the editable presentation, membership removal denies reopen',
    () async {
      role = 'Member';
      final first = await access.read();
      expect(first, DocumentPermission.edit);
      role = 'Guest';
      await access
          .revoked(first, interval: tick)
          .first
          .timeout(const Duration(seconds: 3));
      role = '';
      expect(await access.read(), DocumentPermission.denied);
    },
  );

  test(
    'an outage does not grant access or drop existing work and closing stops checks',
    () async {
      offline = true;
      await expectLater(access.read(), throwsA(isA<CloudServiceException>()));
      final watch = access
          .revoked(DocumentPermission.edit, interval: tick)
          .listen((_) => fail('not a revocation'));
      // A poll already started before cancellation may reach the server later.
      await pollStarted.future.timeout(const Duration(seconds: 3));
      await watch.cancel();
      final atCancel = starts;
      await received.future.timeout(const Duration(seconds: 3));
      expect(reads, greaterThan(1));
      await Future<void>.delayed(tick * 4);
      expect(starts, atCancel);
      expect(reads, atCancel);
    },
  );
}
