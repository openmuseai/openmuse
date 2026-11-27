import 'dart:async';
import 'dart:convert';
import 'package:openmuse_smart_document_plugins/src/cloud_document_read_projection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'recovery projections enforce account origin identity version and owner lifetime boundaries',
    () async {
      final memory = <String, Map<String, dynamic>>{};
      var checks = 0;
      void check(bool value, String name) {
        if (!value) throw StateError(name);
        checks++;
      }

      Map<String, dynamic> clone(Map<String, dynamic> value) =>
          (jsonDecode(jsonEncode(value)) as Map).cast<String, dynamic>();
      CloudDocumentReadProjectionCache cache() =>
          CloudDocumentReadProjectionCache(
            read: (key) async =>
                memory[key] == null ? null : clone(memory[key]!),
            write: (key, value) async {
              memory[key] = clone(value);
            },
            remove: (key) async {
              memory.remove(key);
            },
          );
      final a = CloudDocumentProjectionKey(
        account: 'alice',
        origin: Uri.parse('http://127.0.0.1:18001'),
        workspace: '5e554bd2-4b6b-4f55-a4cf-8a9cb47c1cbb',
        document: 'a5f6987b-11ba-4596-90fd-9a0c885a4022',
      );
      final b = CloudDocumentProjectionKey(
        account: 'bob',
        origin: Uri.parse(a.origin),
        workspace: a.workspace,
        document: a.document,
      );
      final otherOrigin = CloudDocumentProjectionKey(
        account: a.account,
        origin: Uri.parse('http://127.0.0.1:18002'),
        workspace: a.workspace,
        document: a.document,
      );
      final otherDocument = CloudDocumentProjectionKey(
        account: a.account,
        origin: Uri.parse(a.origin),
        workspace: a.workspace,
        document: 'a5f6987b-11ba-4596-90fd-9a0c885a4023',
      );
      final otherWorkspace = CloudDocumentProjectionKey(
        account: a.account,
        origin: Uri.parse(a.origin),
        workspace: '5e554bd2-4b6b-4f55-a4cf-8a9cb47c1cbc',
        document: a.document,
      );
      String seedKey(CloudDocumentProjectionKey key) => memory.keys.singleWhere(
        (id) =>
            id.startsWith(key.storageKey) && memory[id]!.containsKey('seed'),
      );
      final projection = CloudDocumentReadProjection(
        name: '离线文档🙂',
        ancestors: [],
        seed: utf8.encode('original opaque document snapshot'),
      );
      var c = cache();
      check(
        await c.load(a, isCurrent: () => true) == null,
        'unknown projection absent',
      );
      final ticket = await c.beginRead(a);
      check(
        await c.remember(
          a,
          projection,
          readEpoch: ticket,
          isCurrent: () => true,
        ),
        'authorized observed read cached',
      );
      final loaded = await c.load(a, isCurrent: () => true);
      check(
        loaded?.name == projection.name &&
            utf8.decode(loaded!.seed) == 'original opaque document snapshot' &&
            loaded.readOnly,
        'same boundary keeps original bytes and readonly policy',
      );
      check(
        await c.load(b, isCurrent: () => true) == null,
        'other account absent',
      );
      check(
        await c.load(otherOrigin, isCurrent: () => true) == null,
        'other origin absent',
      );
      check(
        await c.load(otherWorkspace, isCurrent: () => true) == null,
        'other workspace absent',
      );
      check(
        await c.load(otherDocument, isCurrent: () => true) == null,
        'other document absent',
      );
      memory['${b.storageKey}-generation'] = clone(
        memory['${a.storageKey}-generation']!,
      );
      memory['${b.storageKey}-${memory[seedKey(a)]!['generation']}'] = clone(
        memory[seedKey(a)]!,
      );
      check(
        await c.load(b, isCurrent: () => true) == null,
        'forged storage slot cannot change embedded account boundary',
      );
      final size = memory.length;
      check(
        !await c.remember(
              a,
              projection,
              readEpoch: ticket,
              isCurrent: () => false,
            ) &&
            memory.length == size,
        'expired owner cannot cache',
      );
      check(
        await c.load(a, isCurrent: () => false) == null,
        'expired owner cannot load',
      );
      await c.invalidate(a);
      check(
        await c.load(a, isCurrent: () => true) == null,
        'known denial closes cached read',
      );
      check(
        !await c.remember(
          a,
          projection,
          readEpoch: ticket,
          isCurrent: () => true,
        ),
        'late prior read cannot revive denial',
      );
      c = cache();
      check(
        await c.load(a, isCurrent: () => true) == null,
        'denial survives cache object restart',
      );
      check(
        await c.remember(
          a,
          projection,
          readEpoch: await c.beginRead(a),
          isCurrent: () => true,
        ),
        'fresh later authorized read can replace tombstone',
      );
      memory[seedKey(a)]!['digest'] = 'corrupt';
      check(
        await c.load(a, isCurrent: () => true) == null,
        'corrupt bytes rejected',
      );
      await c.remember(
        a,
        projection,
        readEpoch: await c.beginRead(a),
        isCurrent: () => true,
      );
      memory[seedKey(a)]!['readOnly'] = false;
      check(
        await c.load(a, isCurrent: () => true) == null,
        'cache cannot grant edit policy',
      );
      await c.remember(
        a,
        projection,
        readEpoch: await c.beginRead(a),
        isCurrent: () => true,
      );
      memory[seedKey(a)]!['profile'] = 'unknown';
      check(
        await c.load(a, isCurrent: () => true) == null,
        'unknown profile rejected',
      );
      final readStarted = Completer<void>(),
          finishRead = Completer<Map<String, dynamic>?>();
      var current = true;
      final delayed = CloudDocumentReadProjectionCache(
        read: (key) {
          readStarted.complete();
          return finishRead.future;
        },
        write: (key, value) async {},
        remove: (key) async {},
      );
      final pending = delayed.load(a, isCurrent: () => current);
      await readStarted.future;
      current = false;
      finishRead.complete(memory[seedKey(a)]);
      check(
        await pending == null,
        'in-flight cache read cannot escape expired owner',
      );
      var anonymousRejected = false;
      try {
        CloudDocumentProjectionKey(
          account: 'signed-out-local',
          origin: Uri.parse(a.origin),
          workspace: a.workspace,
          document: a.document,
        );
      } on ArgumentError {
        anonymousRejected = true;
      }
      check(anonymousRejected, 'anonymous account rejected');
      var credentialOriginRejected = false;
      try {
        CloudDocumentProjectionKey(
          account: a.account,
          origin: Uri.parse('http://user:secret@localhost'),
          workspace: a.workspace,
          document: a.document,
        );
      } on ArgumentError {
        credentialOriginRejected = true;
      }
      check(credentialOriginRejected, 'credential-bearing origin rejected');
      print(
        'Projection cache contract: ' +
            checks.toString() +
            ' checks passed; provider/UI integration not yet qualified',
      );
    },
  );
}
