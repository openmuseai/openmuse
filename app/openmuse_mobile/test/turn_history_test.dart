import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_mobile/workbuddy/attachments/attachments.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('history-test-');
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  AttachmentHistory archive([String env = 'cn', String account = 'alice']) =>
      AttachmentHistory(() async => root, env, account);
  DraftInput file(String ext, List<int> bytes, {String? thumb}) => DraftInput(
    ext,
    '../untrusted.$ext',
    TurnSource(ext, bytes.length, () => Stream.value(bytes)),
    thumbnail: thumb,
  );
  test(
    'reopen after original files are removed retains media, cover and document bytes',
    () async {
      final media = await Directory('${root.path}/om-inputs').create();
      final thumb = await File('${media.path}/cover.jpg').writeAsBytes([1, 5]);
      final photo = await File('${media.path}/photo.jpg').writeAsBytes([6, 7]);
      final history = SentInputs()..history = archive();
      await history.keep('s', 'm', [
        DraftInput(
          'photo',
          'photo.jpg',
          TurnSource('jpg', 2, () => photo.openRead()),
          cached: photo,
          thumbnail: photo.path,
        ),
        file('pdf', [2]),
        file('docx', [3]),
        file('mp4', [4], thumb: thumb.path),
      ], device: 'paired.test');
      history.clear();
      await media.delete(recursive: true);
      final restored = await archive().load('paired.test', 's', 'm', null);
      expect(restored.map((e) => e.source.extension), [
        'jpg',
        'pdf',
        'docx',
        'mp4',
      ]);
      expect(await File(restored.first.thumbnail!).readAsBytes(), [6, 7]);
      expect(await File(restored.last.thumbnail!).readAsBytes(), [1, 5]);
      for (final (index, item) in restored.indexed) {
        expect(
          await item.source.open().expand((v) => v).toList(),
          index == 0 ? [6, 7] : [index + 1],
        );
        expect(item.cached!.path, startsWith('${root.path}/'));
        expect(item.cached!.path, isNot(contains('untrusted')));
      }
    },
  );
  test(
    'account, region, device, task and message are separate, including repeated prompts',
    () async {
      await archive().save('d', 'a', 'm', [
        file('pdf', [1]),
      ]);
      for (final h in [archive('cn', 'bob'), archive('us')]) {
        expect(await h.load('d', 'a', 'm', null), isEmpty);
      }
      for (final (d, s, id) in [
        ('x', 'a', 'm'),
        ('d', 'b', 'm'),
        ('d', 'a', 'n'),
      ]) {
        expect(await archive().load(d, s, id, null), isEmpty);
      }
      expect(await archive().load('d', 'a', 'm', null), hasLength(1));
    },
  );
  test(
    'oldest message survives memory eviction, missing or truncated files are not opened',
    () async {
      final store = SentInputs()..history = archive();
      for (var i = 0; i < 26; i++) {
        await store.keep('s', 'm$i', [
          file('docx', [1]),
          file('pdf', [2]),
        ]);
      }
      final files = await archive().load('', 's', 'm0', null);
      expect(files, hasLength(2));
      await files.first.cached!.writeAsBytes([]);
      expect(
        (await archive().load('', 's', 'm0', null)).single.source.extension,
        'pdf',
      );
      await files.last.cached!.delete();
      expect(await archive().load('', 's', 'm0', null), isEmpty);
    },
  );
  test('failed copy is never published or retried as a send', () async {
    final broken = DraftInput(
      'gone',
      'gone.docx',
      TurnSource('docx', 2, () => Stream.value([0])),
    );
    await expectLater(
      archive().save('d', 's', 'id', [
        file('pdf', [1]),
        broken,
      ]),
      throwsA(isA<InputFailure>()),
    );
    expect(await archive().load('d', 's', 'id', null), isEmpty);
    expect(
      await root.list(recursive: true).where((x) => x is File).toList(),
      isEmpty,
    );
    final draft = AttachmentDraft()
      ..add([
        file('pdf', [1]),
      ]);
    final turn = draft.freeze(() => true, sessionId: 's');
    draft.finish(
      sent: false,
      failure: const InputFailure('denied'),
      history: SentInputs()..history = archive(),
    );
    expect(await archive().load('', 's', turn.id, null), isEmpty);
    draft.dispose();
  });
}
