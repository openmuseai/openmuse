import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile/src/speech_model_download.dart';

void main() {
  const block = 512 * 1024;
  const length = block * 4 + 17;
  late HttpServer server;
  late HttpClient client;
  late Uri uri;
  late SpeechModelDownload download;
  var cancelled = false;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    client = HttpClient();
    uri = Uri.http('127.0.0.1:${server.port}', '/model');
    cancelled = false;
    download = SpeechModelDownload(client, () => cancelled);
  });
  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
  });

  test(
    'orders concurrent ranges and retries only incomplete or transient parts',
    () async {
      final requests = <int, int>{};
      var active = 0;
      var peak = 0;
      server.listen((request) async {
        final span = request.headers
            .value(HttpHeaders.rangeHeader)!
            .split('=')
            .last;
        final start = int.parse(span.split('-').first);
        final end = int.parse(span.split('-').last);
        final i = start ~/ block;
        final count = requests[i] = (requests[i] ?? 0) + 1;
        final response = request.response;
        active++;
        if (active > peak) peak = active;
        if (i == 1) {
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
        if (i == 2 && count == 1) {
          response.statusCode = HttpStatus.serviceUnavailable;
        } else {
          response.statusCode = HttpStatus.partialContent;
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $span/$length',
          );
          final n = i == 3 && count == 1 ? 1 : end - start + 1;
          response.add(Uint8List(n)..fillRange(0, n, i));
        }
        active--;
        await response.close();
      });
      final parts = await download.read(uri, length, ranges: true).toList();
      expect(parts.map((p) => p.first), [0, 1, 2, 3, 4]);
      expect(parts.map((p) => p.length), [block, block, block, block, 17]);
      expect(requests, {0: 1, 1: 1, 2: 2, 3: 2, 4: 1});
      expect(peak, inInclusiveRange(2, 3));
    },
  );
  for (final ranges in [false, true]) {
    test('accepts a single whole response when ranges=$ranges', () async {
      var calls = 0;
      server.listen((r) async {
        calls++;
        expect(r.headers.value(HttpHeaders.rangeHeader) != null, ranges);
        r.response.add(Uint8List(length));
        await r.response.close();
      });
      expect(
        await download
            .read(uri, length, ranges: ranges)
            .fold<int>(0, (n, v) => n + v.length),
        length,
      );
      expect(calls, 1);
    });
  }
  test('rejects a mismatched range without retrying', () async {
    var calls = 0;
    server.listen((r) async {
      calls++;
      r.response.statusCode = HttpStatus.partialContent;
      r.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes 1-$block/$length',
      );
      await r.response.close();
    });
    await expectLater(
      download.read(uri, length, ranges: true).drain<void>(),
      throwsFormatException,
    );
    expect(calls, 1);
  });
  test('does not append a whole response at a nonzero offset', () async {
    server.listen((r) async {
      if (r.headers.value(HttpHeaders.rangeHeader)!.startsWith('bytes=0-')) {
        r.response.statusCode = HttpStatus.partialContent;
        r.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 0-${block - 1}/${block + 1}',
        );
        r.response.add(Uint8List(block));
      }
      await r.response.close();
    });
    await expectLater(
      download.read(uri, block + 1, ranges: true).drain<void>(),
      throwsFormatException,
    );
  });
  for (final cancel in [true, false]) {
    test(
      'bounds retries on unavailable origin with cancellation=$cancel',
      () async {
        var calls = 0;
        server.listen((r) async {
          calls++;
          cancelled = cancel;
          r.response.statusCode = HttpStatus.serviceUnavailable;
          await r.response.close();
        });
        await expectLater(
          download.read(uri, length, ranges: true).drain<void>(),
          throwsA(isA<HttpException>()),
        );
        expect(calls, cancel ? 1 : 3);
      },
    );
  }
}
