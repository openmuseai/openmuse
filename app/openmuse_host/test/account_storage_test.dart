import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_host/src/host/account_storage.dart';
import 'package:openmuse_host/src/host/workspace_controller.dart';

void main() {
  test(
    'an unreadable primary workspace must still fail initialization',
    () async {
      final root = await Directory.systemTemp.createTemp('missing-root-');
      await root.delete();
      final controller = LocalWorkspaceController(
        rootPath: root.path,
        initialResources: const [],
      );
      addTearDown(controller.dispose);
      await expectLater(
        controller.initialize(),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test(
    'login tolerates a disappeared saved mount and loads healthy mounts',
    () async {
      final support = await Directory.systemTemp.createTemp('login-mount-');
      addTearDown(() => support.delete(recursive: true));
      final first = HostAccountStorage(
        supportPath: support.path,
        subject: 'first',
      );
      final next = HostAccountStorage(
        supportPath: support.path,
        subject: 'next',
      );
      final healthy = await Directory('${support.path}/healthy').create();
      await File('${healthy.path}/visible.md').writeAsString('visible');
      final mounts = WorkspaceMountStore(File(next.mountsPath));
      await mounts.save(['${support.path}/disappeared', healthy.path]);
      final controller = LocalWorkspaceController(
        rootPath: first.workspacePath,
        initialResources: const [],
      );
      addTearDown(controller.dispose);
      await controller.switchStorage(
        rootPath: next.workspacePath,
        mountStore: mounts,
        versionStore: LocalVersionStore(Directory(next.versionsPath)),
      );
      expect(controller.search('visible.md'), hasLength(1));
      expect(controller.rootPath, next.workspacePath);
      expect(await mounts.load(), contains('${support.path}/disappeared'));
    },
  );

  test('switching subjects clears Project and DSH workspace state', () async {
    final support = await Directory.systemTemp.createTemp('openmuse-account-');
    addTearDown(() => support.delete(recursive: true));
    final first = HostAccountStorage(
      supportPath: support.path,
      subject: 'user-one',
    );
    final second = HostAccountStorage(
      supportPath: support.path,
      subject: 'user-two',
    );
    expect(first.root, isNot(second.root));
    expect(first.dshHome, isNot(second.dshHome));

    await Directory(first.workspacePath).create(recursive: true);
    await File('${first.workspacePath}/private.md').writeAsString('private');
    final controller = LocalWorkspaceController(
      rootPath: first.workspacePath,
      initialResources: const [],
      mountStore: WorkspaceMountStore(File(first.mountsPath)),
      versionStore: LocalVersionStore(Directory(first.versionsPath)),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(controller.search('private.md'), hasLength(1));

    await controller.switchStorage(
      rootPath: second.workspacePath,
      mountStore: WorkspaceMountStore(File(second.mountsPath)),
      versionStore: LocalVersionStore(Directory(second.versionsPath)),
    );
    expect(controller.rootPath, second.workspacePath);
    expect(controller.search('private.md'), isEmpty);
    expect(controller.tabs, isEmpty);
  });
}
