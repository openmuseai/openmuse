import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_smart_document_plugins/src/cloud_document_read_projection.dart';

void main() {
  test(
    'a prior read in another owner cannot revive an observed shared-storage revocation',
    () async {
      final key = CloudDocumentProjectionKey(
        account: 'alice',
        origin: Uri.parse('http://localhost:18001'),
        workspace: '10000000-0000-0000-0000-000000000001',
        document: '20000000-0000-0000-0000-000000000001',
      );
      final memory = <String, Map<String, dynamic>>{};
      CloudDocumentReadProjectionCache cache() =>
          CloudDocumentReadProjectionCache(
            read: (id) async => memory[id],
            write: (id, value) async {
              memory[id] = value;
            },
            remove: (id) async {
              memory.remove(id);
            },
          );
      final reader = cache(), revoked = cache();
      final readStartedBeforeDenial = await reader.beginRead(key);
      await revoked.invalidate(key);
      await reader.remember(
        key,
        CloudDocumentReadProjection(
          name: 'Earlier successful original read',
          ancestors: [],
          seed: [1, 2, 3],
        ),
        readEpoch: readStartedBeforeDenial,
        isCurrent: () => true,
      );
      expect(await cache().load(key, isCurrent: () => true), isNull);
    },
  );
  test(
    'an in-flight old seed write cannot cross retirement and a newer recovery generation',
    () async {
      final key = CloudDocumentProjectionKey(
        account: 'alice',
        origin: Uri.parse('http://localhost:18001'),
        workspace: '10000000-0000-0000-0000-000000000001',
        document: '20000000-0000-0000-0000-000000000001',
      );
      final memory = <String, Map<String, dynamic>>{};
      final started = Completer<void>(), release = Completer<void>();
      CloudDocumentReadProjectionCache cache({bool hold = false}) =>
          CloudDocumentReadProjectionCache(
            read: (id) async => memory[id],
            write: (id, value) async {
              if (hold && value.containsKey('seed')) {
                started.complete();
                await release.future;
              }
              memory[id] = value;
            },
            remove: (id) async {
              memory.remove(id);
            },
          );
      final reader = cache(hold: true), revoked = cache();
      final projection = CloudDocumentReadProjection(
        name: 'Earlier original read',
        ancestors: [],
        seed: [1, 2, 3],
      );
      final ticket = await reader.beginRead(key);
      final writing = reader.remember(
        key,
        projection,
        readEpoch: ticket,
        isCurrent: () => true,
      );
      await started.future;
      await revoked.invalidate(key);
      final freshTicket = await revoked.beginRead(key);
      expect(
        await revoked.remember(
          key,
          projection,
          readEpoch: freshTicket,
          isCurrent: () => true,
        ),
        isTrue,
      );
      release.complete();
      expect(await writing, isFalse);
      expect(await cache().load(key, isCurrent: () => true), isNotNull);
      expect(
        await revoked.remember(
          key,
          projection,
          readEpoch: freshTicket,
          isCurrent: () => true,
        ),
        isTrue,
      );
      expect(await cache().load(key, isCurrent: () => true), isNotNull);
    },
  );
  test(
    'retired generation blocks retained seed even if seed cleanup fails',
    () async {
      final key = CloudDocumentProjectionKey(
        account: 'alice',
        origin: Uri.parse('http://localhost:18001'),
        workspace: '10000000-0000-0000-0000-000000000001',
        document: '20000000-0000-0000-0000-000000000001',
      );
      final memory = <String, Map<String, dynamic>>{};
      CloudDocumentReadProjectionCache cache() =>
          CloudDocumentReadProjectionCache(
            read: (id) async => memory[id],
            write: (id, value) async {
              memory[id] = value;
            },
            remove: (id) async {
              if (!id.endsWith('-generation'))
                throw StateError('injected seed cleanup failure');
              memory.remove(id);
            },
          );
      final c = cache();
      expect(
        await c.remember(
          key,
          CloudDocumentReadProjection(
            name: 'Original',
            ancestors: [],
            seed: [1, 2, 3],
          ),
          readEpoch: await c.beginRead(key),
          isCurrent: () => true,
        ),
        isTrue,
      );
      await c.invalidate(key);
      expect(memory.values.any((value) => value.containsKey('seed')), isTrue);
      expect(await cache().load(key, isCurrent: () => true), isNull);
    },
  );
  test(
    'generation retirement falls back to a durable invalid marker if removal fails',
    () async {
      final key = CloudDocumentProjectionKey(
        account: 'alice',
        origin: Uri.parse('http://localhost:18001'),
        workspace: '10000000-0000-0000-0000-000000000001',
        document: '20000000-0000-0000-0000-000000000001',
      );
      final memory = <String, Map<String, dynamic>>{};
      CloudDocumentReadProjectionCache cache() =>
          CloudDocumentReadProjectionCache(
            read: (id) async => memory[id],
            write: (id, value) async {
              memory[id] = value;
            },
            remove: (id) async => throw StateError('injected removal failure'),
          );
      final c = cache();
      expect(
        await c.remember(
          key,
          CloudDocumentReadProjection(
            name: 'Original',
            ancestors: [],
            seed: [1, 2, 3],
          ),
          readEpoch: await c.beginRead(key),
          isCurrent: () => true,
        ),
        isTrue,
      );
      await c.invalidate(key);
      expect(await cache().load(key, isCurrent: () => true), isNull);
    },
  );
}
