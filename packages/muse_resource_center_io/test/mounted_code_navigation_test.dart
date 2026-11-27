import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse_resource_center/muse_resource_center.dart';
import 'package:muse_resource_center_io/muse_resource_center_io.dart';

void main() {
  test(
    'mounted navigation authorizes source, targets, versions and late grants',
    () async {
      final temp = await Directory.systemTemp.createTemp('mounted-navigation-');
      final hub = ResourceCenterHub(scope: 'account');
      addTearDown(() async {
        await hub.dispose();
        await temp.delete(recursive: true);
      });
      await File('${temp.path}/main.dart').writeAsString('target();');
      final target = File('${temp.path}/中文定义.dart');
      await target.writeAsString('void target() {}');
      var label = '中文定义.dart', calls = 0;
      void Function()? beforeReturn;
      final tree = await FileTreeResourceProvider.open(
        root: temp,
        index: MemoryResourceStateStore(),
        scope: hub.scope,
        workspace: 'work',
        deviceRef: 'desktop',
        deviceLabel: 'Desktop',
        workspaceLabel: 'Work',
        mountLabel: 'Repo',
        generation: () => hub.generation,
        navigateCode:
            ({
              required scope,
              required generation,
              required root,
              required path,
              required request,
            }) async {
              calls++;
              expect(scope, hub.scope);
              expect(root, await temp.resolveSymbolicLinks());
              expect(path, endsWith('/main.dart'));
              beforeReturn?.call();
              return {
                'enabled': true,
                'configured': true,
                'matches': [
                  {
                    'label': label,
                    'digest': resourceDigest(await target.readAsBytes()),
                    'selectionRange': {
                      'start': {'line': 0, 'character': 5},
                      'end': {'line': 0, 'character': 11},
                    },
                  },
                ],
              };
            },
      );
      hub.register(tree);
      final ref = (await tree.list(
        'root',
        hub.access('browse'),
      )).entries.firstWhere((e) => e.name == 'main.dart').nodeRef;
      final record = await tree.describe(ref, hub.access('read'));
      final query = ResourceCodeRequest(
        ResourceCodeOperation.definition,
        version: record.version,
        character: 2,
      );
      final result = await hub.codeNavigation(
        record.reference(pin: true),
        query,
        hub.access('query'),
      );
      expect(result.matches.single.label, label);
      expect(
        result.matches.single.reference.identity.sourceKey,
        tree.source.key,
      );
      expect(jsonEncode(result.toJson()), isNot(contains(temp.path)));
      expect(
        utf8.decode(
          (await tree.read(
            result.matches.single.reference.identity.resource,
            result.matches.single.reference.version,
            hub.access('target'),
          )).bytes,
        ),
        'void target() {}',
      );
      label = '../outside.dart';
      await expectLater(
        hub.codeNavigation(record.reference(), query, hub.access('query')),
        throwsA(isA<ResourceFailure>()),
      );
      label = 'escape.dart';
      await Link('${temp.path}/escape.dart').create(target.path);
      await expectLater(
        hub.codeNavigation(record.reference(), query, hub.access('query')),
        throwsA(
          isA<ResourceFailure>().having(
            (e) => e.code,
            'code',
            'UNSAFE_STORAGE',
          ),
        ),
      );
      label = '中文定义.dart';
      final beforeChange = calls;
      await File('${temp.path}/main.dart').writeAsString('changed();');
      await expectLater(
        hub.codeNavigation(record.reference(), query, hub.access('query')),
        throwsA(
          isA<ResourceFailure>().having(
            (e) => e.code,
            'code',
            'VERSION_UNAVAILABLE',
          ),
        ),
      );
      expect(calls, beforeChange);
      await File('${temp.path}/main.dart').writeAsString('target();');
      beforeReturn = () => tree.available = false;
      await expectLater(
        hub.codeNavigation(record.reference(), query, hub.access('query')),
        throwsA(
          isA<ResourceFailure>().having(
            (e) => e.code,
            'code',
            'SOURCE_UNAVAILABLE',
          ),
        ),
      );
    },
  );

  test(
    'mounted TypeScript text remains code; binary TS keeps video type',
    () async {
      final temp = await Directory.systemTemp.createTemp('mounted-ts-');
      addTearDown(() => temp.delete(recursive: true));
      final hub = ResourceCenterHub(scope: 'account');
      addTearDown(hub.dispose);
      await File(
        '${temp.path}/source.ts',
      ).writeAsString('export const greeting = "你好";');
      await File('${temp.path}/binary.ts').writeAsBytes([0x47, 0, 0xff, 0]);
      final tree = await FileTreeResourceProvider.open(
        root: temp,
        index: MemoryResourceStateStore(),
        scope: hub.scope,
        workspace: 'work',
        deviceRef: 'desktop',
        deviceLabel: 'Desktop',
        workspaceLabel: 'Work',
        mountLabel: 'Repo',
        generation: () => hub.generation,
      );
      hub.register(tree);
      final files = (await tree.list('root', hub.access('browse'))).entries;
      for (final entry in files) {
        final record = await tree.describe(entry.nodeRef, hub.access('read'));
        expect(
          record.mediaType,
          entry.name == 'source.ts' ? 'text/typescript' : 'video/mp2t',
        );
      }
    },
  );
  test(
    'code preview release survives a deleted source; failed late open is rolled back',
    () async {
      final temp = await Directory.systemTemp.createTemp('code-presentation-');
      final file = File('${temp.path}/main.dart');
      await file.writeAsString('void main() {}');
      final hub = ResourceCenterHub(scope: 'account');
      addTearDown(() async {
        await hub.dispose();
        await temp.delete(recursive: true);
      });
      final calls = <ResourceCodeOperation>[];
      var changeAfterOpen = false;
      final tree = await FileTreeResourceProvider.open(
        root: temp,
        index: MemoryResourceStateStore(),
        scope: hub.scope,
        workspace: 'work',
        deviceRef: 'desktop',
        deviceLabel: 'Desktop',
        workspaceLabel: 'Work',
        mountLabel: 'Repo',
        generation: () => hub.generation,
        navigateCode:
            ({
              required scope,
              required generation,
              required root,
              required path,
              required request,
            }) async {
              calls.add(request.operation);
              if (changeAfterOpen &&
                  request.operation == ResourceCodeOperation.openDocument) {
                await file.writeAsString('changed();');
              }
              return {'enabled': true, 'configured': true, 'instances': 0};
            },
      );
      hub.register(tree);
      final entry = (await tree.list(
        'root',
        hub.access('browse'),
      )).entries.single;
      final record = await tree.describe(entry.nodeRef, hub.access('read'));
      final open = ResourceCodeRequest(
        ResourceCodeOperation.openDocument,
        version: record.version,
        documentSession: 'presentation-123456',
      );
      final close = ResourceCodeRequest(
        ResourceCodeOperation.closeDocument,
        documentSession: 'presentation-123456',
      );
      await hub.codeNavigation(record.reference(), open, hub.access('preview'));
      await file.delete();
      await hub.codeNavigation(
        record.reference(),
        close,
        hub.access('preview'),
      );
      expect(calls, [
        ResourceCodeOperation.openDocument,
        ResourceCodeOperation.closeDocument,
      ]);
      await file.writeAsString('void main() {}');
      changeAfterOpen = true;
      await expectLater(
        hub.codeNavigation(record.reference(), open, hub.access('preview')),
        throwsA(isA<ResourceFailure>()),
      );
      expect(calls.last, ResourceCodeOperation.closeDocument);
    },
  );
}
