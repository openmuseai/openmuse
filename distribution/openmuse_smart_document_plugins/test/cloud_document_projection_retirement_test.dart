import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse_content_store/io.dart';
import 'package:openmuse_smart_document_plugins/src/cloud_document_read_projection.dart';

void main() {
  test(
    'revocation retires old projection without allocation across cache restart',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'projection-retire23-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final key = CloudDocumentProjectionKey(
        account: 'alice',
        origin: Uri.parse('http://localhost:18001'),
        workspace: '10000000-0000-0000-0000-000000000001',
        document: '20000000-0000-0000-0000-000000000001',
      );
      FileSnapshotStore store(String id) =>
          FileSnapshotStore(File('${directory.path}/$id.json'));
      var refuseTombstone = false;
      CloudDocumentReadProjectionCache cache() =>
          CloudDocumentReadProjectionCache(
            read: (id) => store(id).read(),
            write: (id, value) {
              if (refuseTombstone) {
                throw const FileSystemException(
                  'Injected ENOSPC while staging tombstone',
                );
              }
              return store(id).write(value);
            },
            remove: (id) => store(id).remove(),
          );
      final c = cache();
      expect(
        await c.remember(
          key,
          CloudDocumentReadProjection(
            name: 'Original document',
            ancestors: [],
            seed: [1, 2, 3],
          ),
          readEpoch: await c.beginRead(key),
          isCurrent: () => true,
        ),
        isTrue,
      );
      refuseTombstone = true;
      await c.invalidate(key);
      expect(await cache().load(key, isCurrent: () => true), isNull);
    },
  );
  test(
    'late successful projection write cannot overtake queued failed-tombstone removal',
    () async {
      final key = CloudDocumentProjectionKey(
        account: 'alice',
        origin: Uri.parse('http://localhost:18001'),
        workspace: '10000000-0000-0000-0000-000000000001',
        document: '20000000-0000-0000-0000-000000000001',
      );
      final started = Completer<void>(), release = Completer<void>();
      final memory = <String, Map<String, dynamic>>{};
      var delay = true;
      CloudDocumentReadProjectionCache cache() =>
          CloudDocumentReadProjectionCache(
            read: (id) async => memory[id],
            write: (id, value) async {
              if (value['revoked'] == true)
                throw StateError('injected allocation failure');
              if (delay && value.containsKey('seed')) {
                started.complete();
                await release.future;
              }
              memory[id] = value;
            },
            remove: (id) async {
              memory.remove(id);
            },
          );
      final c = cache();
      final projection = CloudDocumentReadProjection(
        name: 'Original',
        ancestors: [],
        seed: [1, 2, 3],
      );
      final pending = c.remember(
        key,
        projection,
        readEpoch: await c.beginRead(key),
        isCurrent: () => true,
      );
      await started.future;
      final retirement = c.invalidate(key);
      release.complete();
      expect(await pending, isFalse);
      await retirement;
      expect(await cache().load(key, isCurrent: () => true), isNull);
      delay = false;
      expect(
        await c.remember(
          key,
          projection,
          readEpoch: await c.beginRead(key),
          isCurrent: () => true,
        ),
        isTrue,
      );
      expect(
        (await cache().load(key, isCurrent: () => true))?.name,
        'Original',
      );
    },
  );

  test(
    'if both storage operations fail the error surfaces and this owner stays blocked',
    () async {
      final key = CloudDocumentProjectionKey(
        account: 'alice',
        origin: Uri.parse('http://localhost:18001'),
        workspace: '10000000-0000-0000-0000-000000000001',
        document: '20000000-0000-0000-0000-000000000001',
      );
      var reads = 0;
      final failure = StateError('injected retirement failure');
      final c = CloudDocumentReadProjectionCache(
        read: (_) async {
          reads++;
          return null;
        },
        write: (_, __) async => throw StateError('injected allocation failure'),
        remove: (_) async => throw failure,
      );
      await expectLater(c.invalidate(key), throwsA(same(failure)));
      final readsAfterRetirement = reads;
      expect(await c.load(key, isCurrent: () => true), isNull);
      expect(reads, readsAfterRetirement);
    },
  );
}
