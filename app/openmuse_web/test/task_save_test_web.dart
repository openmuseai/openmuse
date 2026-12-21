import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_web/workbench/task_save_web.dart';
import 'package:web/web.dart' as web;

@JS('Promise.reject')
external JSPromise<JSObject> reject(JSAny error);

void main() {
  group('Save cloud file', () {
    final key = 'showSaveFilePicker'.toJS;
    final original = web.window.getProperty<JSAny?>(key);
    final file = TaskArtifact.parse('a' * 64, 'workspace', {
      'name': '演示.pptx',
      'resourceRef': 'b' * 64,
      'mediaType':
          'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    })!;
    final data = (
      artifact: file,
      bytes: Uint8List.fromList([1, 2, 3]),
      digest: '',
    );
    tearDown(() => web.window.setProperty(key, original));

    test('picker starts synchronously, cancel never requests bytes', () async {
      var invoked = false;
      web.window.setProperty(
        key,
        ((JSObject options) {
          invoked = true;
          expect(
            options.getProperty<JSString>('suggestedName'.toJS).toDart,
            file.name,
          );
          return reject(web.DOMException('cancel', 'AbortError'));
        }).toJS,
      );
      final result = pickAndSave(
        file,
        () => fail('unexpected read'),
        () => true,
      );
      expect(invoked, isTrue);
      expect(await result, isNull);
    });

    test(
      'write only to the user-selected file while the task is current',
      () async {
        final calls = <String>[];
        final stream = JSObject()
          ..setProperty(
            'write'.toJS,
            ((JSUint8Array bytes) {
              expect(bytes.toDart, orderedEquals(data.bytes));
              calls.add('write');
              return Future<JSAny?>.value().toJS;
            }).toJS,
          )
          ..setProperty(
            'close'.toJS,
            (() {
              calls.add('close');
              return Future<JSAny?>.value().toJS;
            }).toJS,
          );
        final handle = JSObject()
          ..setProperty(
            'createWritable'.toJS,
            (() {
              calls.add('create');
              return Future.value(stream).toJS;
            }).toJS,
          );
        web.window.setProperty(
          key,
          ((JSObject options) => Future.value(handle).toJS).toJS,
        );
        var current = true;
        expect(
          await pickAndSave(file, () async {
            current = false;
            return data;
          }, () => current),
          isNull,
        );
        expect(calls, isEmpty);
        expect(await pickAndSave(file, () async => data, () => true), isTrue);
        expect(calls, ['create', 'write', 'close']);
      },
    );
  });
}
