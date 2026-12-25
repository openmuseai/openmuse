import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile/workbuddy/attachments/attachments.dart';

void main() {
  testWidgets(
    'media cancellation preserves the draft and mixed selection is ordered and removable',
    (tester) async {
      const channel = MethodChannel('io.openmuse/turn_media');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final draft = AttachmentDraft();
      late Directory root;
      late File image, video;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('turn-media-test');
        final cache = await Directory('${root.path}/om-inputs').create();
        image = await File('${cache.path}/photo.jpg').writeAsBytes([1, 2, 3]);
        video = await File('${cache.path}/video.mp4').writeAsBytes([4, 5]);
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        draft.dispose();
        await root.delete(recursive: true);
      });
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'camera') return null;
        return [
          {'path': image.path, 'id': 'photo'},
          {'path': video.path, 'id': 'video', 'duration': '0:18'},
        ];
      });
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      Future<void> choose(int index, {bool allow = true}) async {
        final before = calls.length;
        bool done = false;
        final selected = selectInputs(
          context,
          draft,
          null,
          null,
        ).whenComplete(() => done = true);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('attachment-action-$index')));
        await tester.pumpAndSettle();
        expect(calls.length, before, reason: 'No native access before consent');
        await tester.tap(
          find.byKey(
            ValueKey(
              allow ? 'attachment-access-allow' : 'attachment-access-deny',
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (int i = 0; i < 60 && !done; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(done, isTrue);
        await selected;
      }

      for (final action in [0, 1, 2]) {
        await choose(action, allow: false);
      }
      expect(calls, isEmpty);
      expect(draft.items, isEmpty);
      await choose(1);
      expect(draft.items.map((x) => x.name), ['photo.jpg', 'video.mp4']);
      expect(draft.items.first.thumbnail, image.path);
      expect(draft.items.last.duration, '0:18');
      await choose(0);
      expect(calls, ['media', 'camera']);
      expect(draft.items, hasLength(2));
      await tester.runAsync(() async {
        draft.remove(draft.items.first.key);
        for (int i = 0; i < 20 && await image.exists(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(await image.exists(), isFalse);
        expect(await video.exists(), isTrue);
        draft.finish(sent: true);
        for (int i = 0; i < 20 && await video.exists(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(await video.exists(), isFalse);
      });
    },
  );
}
