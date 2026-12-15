import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_dsh_plugin/src/managed_model.dart';

void main() {
  for (final stop in [false, true]) {
    test(
      stop
          ? 'shutdown during reservation cancels with the original account'
          : 'failed inference retries cancellation without replaying inference',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final origin = Uri.parse('http://127.0.0.1:${server.port}');
        var subject = 'alice';
        final account = ManagedModelAccount(
          origin: origin,
          accessToken: () async => subject,
          subject: () => subject,
          allowInsecureLoopback: true,
        );
        final reserved = Completer<void>();
        final resume = Completer<void>();
        final settled = Completer<void>();
        final cancellations = <String>[];
        var inferences = 0, reservations = 0;
        final broker = ManagedModelBroker(
          account,
          ManagedQuote(
            id: 'fixture',
            title: 'Test',
            priceVersion: 1,
            policyVersion: 'test',
            budget: '5000000',
            notice: origin,
            contextWindow: 2048,
            outputLimit: 512,
          ),
          subject,
          onSettled: settled.complete,
        );
        addTearDown(broker.close);
        server.listen((request) async {
          final path = request.uri.path;
          final auth = request.headers.value('authorization');
          final response = request.response;
          await request.drain<void>();
          response.headers.contentType = ContentType.json;
          if (path.endsWith('/desktop/runs')) {
            reservations++;
            expect(auth, 'Bearer alice');
            reserved.complete();
            if (stop) await resume.future;
            response.write('{"run":{"id":"run-1"},"grant":{"token":"grant"}}');
          } else if (path.endsWith('/inference/v1/chat/completions')) {
            expect(auth, 'Bearer grant');
            inferences++;
            response.statusCode = 502;
            response.write('{}');
          } else {
            expect(path, endsWith('/runs/run-1/cancel'));
            expect(auth, 'Bearer alice');
            cancellations.add(request.headers.value('idempotency-key')!);
            if (cancellations.length == 1) response.statusCode = 503;
            response.write('{}');
          }
          await response.close();
        });
        final base = await broker.start();
        final client = account.openClient();
        addTearDown(() => client.close(force: true));
        final request = await client.postUrl(
          base.resolve('/v1/chat/completions'),
        );
        request.headers.set('authorization', 'Bearer ${broker.capability}');
        request.write(jsonEncode({'model': 'fixture', 'stream': true}));
        final result = request
            .close()
            .then((r) async {
              await r.drain<void>();
              return r.statusCode;
            })
            .onError<IOException>((e, stack) => -1);
        await reserved.future.timeout(const Duration(seconds: 3));
        if (stop) {
          subject = 'bob';
          final close = broker.close();
          resume.complete();
          await close;
          await result;
        } else {
          expect(await result, 502);
          await settled.future.timeout(const Duration(seconds: 3));
        }
        expect(reservations, 1);
        expect(inferences, stop ? 0 : 1);
        expect(cancellations, hasLength(2));
        expect(cancellations.last, cancellations.first);
      },
    );
  }
}
