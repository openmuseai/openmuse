import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';

void main() {
  const caps = {
    'version': 1,
    'extensions': ['txt'],
    'chunk': 2,
    'maxFile': 4,
    'maxTotal': 6,
  };
  late List<String> calls;
  late bool valid, opened;
  late TurnBatch batch;
  setUp(() {
    calls = [];
    valid = true;
    opened = false;
    batch = TurnBatch([
      TurnSource('txt', 4, () async* {
        opened = true;
        yield [1, 2, 3, 4];
      }),
    ], () => valid);
  });
  Future<Map<String, dynamic>> send(
    String method,
    String path,
    Object? body,
  ) async {
    calls.add('$method $path');
    if (path == '/capabilities') return caps;
    if (method == 'PUT') {
      return {
        'offset': int.parse(path.split('/').last) + (body as List).length,
      };
    }
    if (path.endsWith('/seal')) return {'state': 'ready'};
    if (method == 'GET') return {'state': 'accepted'};
    return {};
  }

  test('no consent means no transport or content read', () async {
    await expectLater(
      batch.deliver(send, () => false, (_) async => fail('commit')),
      throwsA(isA<InputFailure>()),
    );
    expect(calls, isEmpty);
    expect(opened, isFalse);
  });
  test('legacy target cannot read the source', () async {
    await expectLater(
      batch.deliver(
        (m, p, b) async => {},
        () => true,
        (_) async => fail('commit'),
      ),
      throwsA(isA<InputFailure>()),
    );
    expect(opened, isFalse);
  });
  test('revocation between chunks aborts and releases', () async {
    await expectLater(
      batch.deliver(
        (m, p, b) async {
          if (m == 'PUT') valid = false;
          return send(m, p, b);
        },
        () => true,
        (_) async => fail('commit'),
      ),
      throwsA(isA<InputFailure>()),
    );
    expect(calls.where((v) => v.startsWith('PUT')), hasLength(1));
    expect(calls.last, 'DELETE /${batch.id}');
  });
  test('late acknowledgement does not replay prompt', () async {
    int posts = 0;
    await batch.deliver(send, () => true, (id) async {
      posts++;
      throw TimeoutException('late');
    });
    expect(posts, 1);
    expect(batch.unknown, isFalse);
    expect(calls.where((v) => v.startsWith('PUT')), hasLength(2));
    expect(calls.last, 'GET /${batch.id}');
    await expectLater(
      batch.deliver(send, () => true, (_) async => fail('duplicate')),
      throwsA(isA<InputFailure>()),
    );
  });
  test('unconfirmed delivery keeps a status-only handle', () async {
    String state = 'unknown';
    await expectLater(
      batch.deliver(
        (m, p, b) async => m == 'GET' && p != '/capabilities'
            ? {'state': state}
            : send(m, p, b),
        () => true,
        (_) async => throw TimeoutException('lost'),
      ),
      throwsA(isA<InputFailure>()),
    );
    expect(batch.unknown, isTrue);
    expect(calls.last, endsWith('/seal'));
    state = 'accepted';
    expect(await batch.reconcile(), isTrue);
  });
  test('one changing file prevents the whole batch', () async {
    final changed = TurnBatch([
      batch.items.first,
      TurnSource('txt', 2, () => Stream.value([1])),
    ], () => true);
    await expectLater(
      changed.deliver(send, () => true, (_) async => fail('commit')),
      throwsA(isA<InputFailure>().having((e) => e.slot, 'slot', 1)),
    );
    expect(calls.last, 'DELETE /${changed.id}');
  });
}
