import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile/account_deletion.dart';

void main() {
  test('deletes the current user with its bearer token', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final handled = server.first.then((request) async {
      expect(request.method, 'DELETE');
      expect(request.uri.path, '/api/user');
      expect(
        request.headers.value(HttpHeaders.authorizationHeader),
        'Bearer release-test-token',
      );
      request.response.headers.contentType = ContentType.json;
      request.response.write('{"code":0,"message":""}');
      await request.response.close();
    });
    try {
      await deleteOpenMuseAccount(
        cloudOrigin: Uri.parse('http://127.0.0.1:${server.port}'),
        isCurrentAccount: () => true,
        accessToken: () async => 'release-test-token',
      );
      await handled;
    } finally {
      await server.close(force: true);
    }
  });

  test('does not treat a server error as completed deletion', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final handled = server.first.then((request) async {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
    });
    try {
      await expectLater(
        deleteOpenMuseAccount(
          cloudOrigin: Uri.parse('http://127.0.0.1:${server.port}'),
          isCurrentAccount: () => true,
          accessToken: () async => 'release-test-token',
        ),
        throwsA(isA<AccountDeletionException>()),
      );
      await handled;
    } finally {
      await server.close(force: true);
    }
  });

  test('rejects an insecure origin before requesting credentials', () async {
    await expectLater(
      deleteOpenMuseAccount(
        cloudOrigin: Uri.parse('http://example.invalid'),
        accessToken: () async => fail('must not request a token'),
        isCurrentAccount: () => true,
      ),
      throwsA(isA<AccountDeletionException>()),
    );
  });

  for (final stage in [1, 2, 3]) {
    test('account change at check $stage prevents DELETE', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var checks = 0, requests = 0;
      server.listen((request) {
        requests++;
        request.response.close();
      });
      try {
        await expectLater(
          deleteOpenMuseAccount(
            cloudOrigin: Uri.parse('http://127.0.0.1:${server.port}'),
            accessToken: () async => 'test-token',
            isCurrentAccount: () => ++checks < stage,
          ),
          throwsA(isA<AccountDeletionException>()),
        );
        expect(checks, stage);
      } finally {
        await server.close(force: true);
      }
      expect(requests, 0);
    });
  }
  for (final (name, body) in [
    ('malformed', '{'),
    ('missing code', '{}'),
    ('denied', '{"code":1}'),
    ('oversized', '{"code":0}'.padRight(16390)),
  ]) {
    test('does not accept a $name success response', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final handled = server.first.then((request) async {
        request.response.write(body);
        await request.response.close();
      });
      try {
        await expectLater(
          deleteOpenMuseAccount(
            cloudOrigin: Uri.parse('http://127.0.0.1:${server.port}'),
            accessToken: () async => 'test-token',
            isCurrentAccount: () => true,
          ),
          throwsA(isA<AccountDeletionException>()),
        );
        await handled;
      } finally {
        await server.close(force: true);
      }
    });
  }
}
