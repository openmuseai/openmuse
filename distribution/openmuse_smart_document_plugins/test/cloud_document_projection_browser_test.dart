@TestOn('browser')
library;

import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_smart_document/browser.dart';
import 'package:openmuse_smart_document_plugins/src/cloud_document_read_projection.dart';

void main() {
  test(
    'browser revocation needs no new record allocation and survives cache restart',
    () async {
      final namespace =
          'projection-retirement23-${DateTime.now().microsecondsSinceEpoch}';
      final key = CloudDocumentProjectionKey(
        account: 'alice',
        origin: Uri.parse('http://localhost:18001'),
        workspace: '10000000-0000-0000-0000-000000000001',
        document: '20000000-0000-0000-0000-000000000001',
      );
      IndexedDbDocumentStore store(String id) =>
          IndexedDbDocumentStore(namespace: namespace, objectId: id);
      final peer = store('peer');
      addTearDown(() async {
        await store(key.storageKey).remove();
        await peer.remove();
      });
      var failTombstone = false;
      CloudDocumentReadProjectionCache cache() =>
          CloudDocumentReadProjectionCache(
            read: (id) => store(id).read(),
            write: (id, value) {
              if (failTombstone)
                throw StateError('injected browser allocation failure');
              return store(id).write(value);
            },
            remove: (id) => store(id).remove(),
          );
      final c = cache();
      await peer.write({'peer': 'retained'});
      expect(
        await c.remember(
          key,
          CloudDocumentReadProjection(
            name: 'Original read',
            ancestors: [],
            seed: [1, 2, 3],
          ),
          readEpoch: await c.beginRead(key),
          isCurrent: () => true,
        ),
        isTrue,
      );
      expect(await cache().load(key, isCurrent: () => true), isNotNull);
      failTombstone = true;
      await c.invalidate(key);
      expect(await cache().load(key, isCurrent: () => true), isNull);
      expect(await peer.read(), {'peer': 'retained'});
    },
  );
  test(
    'independent browser cache owner cannot revive retired generation with an in-flight seed write',
    () async {
      final namespace =
          'projection-cross-owner23-${DateTime.now().microsecondsSinceEpoch}';
      final key = CloudDocumentProjectionKey(
        account: 'alice',
        origin: Uri.parse('http://localhost:18001'),
        workspace: '10000000-0000-0000-0000-000000000001',
        document: '20000000-0000-0000-0000-000000000001',
      );
      IndexedDbDocumentStore store(String id) =>
          IndexedDbDocumentStore(namespace: namespace, objectId: id);
      addTearDown(() async {
        await store(key.storageKey).remove();
        await store('${key.storageKey}-generation').remove();
      });
      final started = Completer<void>(), release = Completer<void>();
      CloudDocumentReadProjectionCache cache({bool hold = false}) =>
          CloudDocumentReadProjectionCache(
            read: (id) => store(id).read(),
            write: (id, value) async {
              if (hold && value.containsKey('seed')) {
                started.complete();
                await release.future;
              }
              await store(id).write(value);
            },
            remove: (id) => store(id).remove(),
          );
      final oldReader = cache(hold: true), revoked = cache();
      final ticket = await oldReader.beginRead(key);
      final pending = oldReader.remember(
        key,
        CloudDocumentReadProjection(
          name: 'Earlier read',
          ancestors: [],
          seed: [1, 2, 3],
        ),
        readEpoch: ticket,
        isCurrent: () => true,
      );
      await started.future;
      await revoked.invalidate(key);
      release.complete();
      expect(await pending, isFalse);
      expect(await cache().load(key, isCurrent: () => true), isNull);
    },
  );
}
