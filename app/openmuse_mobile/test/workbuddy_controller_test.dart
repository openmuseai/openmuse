import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_controller.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_models.dart';

void main() {
  test(
    'account change clears remote projections while preserving local workspaces',
    () {
      const local = WbWorkspace(
        id: 'local.work',
        name: 'Local',
        deviceId: 'local.device',
      );
      final c = WorkBuddyController(extraWorkspaces: [local]);
      addTearDown(c.dispose);
      c.upsertDevice(
        const WbDevice(
          id: 'paired.private',
          name: 'Private',
          kind: WbDeviceKind.local,
        ),
      );
      c.replacePairedCatalog(
        deviceId: 'paired.private',
        workspaces: [
          const WbWorkspace(
            id: 'private.work',
            name: 'Private workspace',
            deviceId: 'paired.private',
          ),
        ],
        sessions: [],
      );
      c.selectWorkspace('private.work');
      c.resetAccountWorkspaceProjection();
      expect(c.selectedDeviceId, kPendingDeviceId);
      expect(c.workspaces.any((w) => w.id == 'private.work'), isFalse);
      expect(c.devices.any((d) => d.id == 'paired.private'), isFalse);
      expect(c.workspaces.any((w) => w.id == local.id), isTrue);
    },
  );

  test(
    'switching devices remembers workspace and identical choices do not reset a task',
    () {
      final c = WorkBuddyController();
      addTearDown(c.dispose);
      for (final id in ['paired.a', 'paired.b']) {
        c.upsertDevice(WbDevice(id: id, name: id, kind: WbDeviceKind.local));
        c.replacePairedCatalog(
          deviceId: id,
          workspaces: [
            WbWorkspace(id: '$id.first', name: 'First', deviceId: id),
            WbWorkspace(id: '$id.second', name: 'Second', deviceId: id),
          ],
          sessions: [
            WbTask(
              id: '$id.task',
              title: 'Existing task',
              workspaceId: '$id.second',
              deviceId: id,
              status: WbTaskStatus.completed,
              messages: [],
            ),
          ],
        );
      }
      c.selectWorkspace('paired.a.second');
      c.openTaskById('paired.a.task');
      var changes = 0;
      c.addListener(() => changes++);
      c.selectWorkspace('paired.a.second');
      c.selectDevice('paired.a');
      expect(c.openTaskId, 'paired.a.task');
      expect(changes, 0);
      c.selectDevice('paired.b');
      c.selectWorkspace('paired.b.second');
      c.selectDevice('paired.a');
      expect(c.selectedWorkspaceId, 'paired.a.second');
      expect(
        c.tasks.firstWhere((t) => t.id == 'paired.a.task').workspaceId,
        'paired.a.second',
      );
      c.startNewTask();
      expect(c.selectedWorkspaceId, 'paired.a.second');
    },
  );

  test('workspace selection keeps the catalog and restores its last task', () {
    final controller = WorkBuddyController();
    addTearDown(controller.dispose);
    const deviceId = 'paired.desktop-1';
    const first = WbWorkspace(
      id: 'dsh.workspace.first',
      name: 'First',
      deviceId: deviceId,
    );
    const second = WbWorkspace(
      id: 'dsh.workspace.second',
      name: 'Second',
      deviceId: deviceId,
    );
    final firstTask = WbTask(
      id: 'dsh.session.first-task',
      title: 'First task',
      workspaceId: first.id,
      deviceId: deviceId,
      status: WbTaskStatus.completed,
      messages: [],
    );
    final secondTask = WbTask(
      id: 'dsh.session.second-task',
      title: 'Second task',
      workspaceId: second.id,
      deviceId: deviceId,
      status: WbTaskStatus.completed,
      messages: [],
    );
    controller.upsertDevice(
      const WbDevice(id: deviceId, name: 'Desktop', kind: WbDeviceKind.local),
    );
    controller.selectDevice(deviceId);
    controller.replacePairedCatalog(
      deviceId: deviceId,
      workspaces: [first, second],
      sessions: [firstTask, secondTask],
    );

    controller.openTaskById(firstTask.id);
    controller.selectTab(WbTab.home);
    expect(controller.openTask?.id, firstTask.id);
    expect(controller.selectedDeviceId, deviceId);
    controller.selectTab(WbTab.tasks);
    expect(controller.openTask?.id, firstTask.id);
    controller.selectWorkspace(second.id);
    expect(controller.selectedWorkspaceId, second.id);
    expect(controller.openTask, isNull);
    controller.openTaskById(secondTask.id);
    controller.selectWorkspace(first.id);
    expect(controller.openTask?.id, firstTask.id);
    controller.selectWorkspace(second.id);
    expect(controller.openTask?.id, secondTask.id);
    expect(controller.workspacesFor(deviceId), hasLength(2));
    expect(controller.expandedWorkspaces, isEmpty);
  });

  test(
    'recent tasks filter unsent and hidden tasks before limiting by device',
    () {
      final controller = WorkBuddyController();
      addTearDown(controller.dispose);
      const firstDevice = 'paired.one';
      const secondDevice = 'paired.two';
      controller.upsertDevice(
        const WbDevice(id: firstDevice, name: 'One', kind: WbDeviceKind.local),
      );
      controller.upsertDevice(
        const WbDevice(id: secondDevice, name: 'Two', kind: WbDeviceKind.local),
      );
      WbTask task({
        required String id,
        required String deviceId,
        required String workspaceId,
        required int updatedAt,
      }) => WbTask(
        id: id,
        title: id,
        workspaceId: workspaceId,
        deviceId: deviceId,
        status: WbTaskStatus.completed,
        showInTaskList: true,
        updatedAt: updatedAt,
        hasSentMessage: !id.endsWith('.empty'),
        messages: const [],
      );
      controller.replacePairedCatalog(
        deviceId: firstDevice,
        workspaces: const [
          WbWorkspace(id: 'dsh.workspace.a', name: 'A', deviceId: firstDevice),
        ],
        sessions: [
          task(
            id: 'dsh.session.empty',
            deviceId: firstDevice,
            workspaceId: 'dsh.workspace.a',
            updatedAt: 100,
          ),
          task(
            id: 'dsh.session.denied',
            deviceId: firstDevice,
            workspaceId: 'dsh.workspace.hidden',
            updatedAt: 99,
          ),
          task(
            id: 'dsh.session.a4',
            deviceId: firstDevice,
            workspaceId: 'dsh.workspace.a',
            updatedAt: 1,
          ),
          task(
            id: 'dsh.session.a1',
            deviceId: firstDevice,
            workspaceId: 'dsh.workspace.a',
            updatedAt: 10,
          ),
          task(
            id: 'dsh.session.a2',
            deviceId: firstDevice,
            workspaceId: 'dsh.workspace.a',
            updatedAt: 50,
          ),
          task(
            id: 'dsh.session.a3',
            deviceId: firstDevice,
            workspaceId: 'dsh.workspace.a',
            updatedAt: 30,
          ),
        ],
      );
      controller.replacePairedCatalog(
        deviceId: secondDevice,
        workspaces: const [
          WbWorkspace(id: 'dsh.workspace.b', name: 'B', deviceId: secondDevice),
        ],
        sessions: [
          task(
            id: 'dsh.session.b1',
            deviceId: secondDevice,
            workspaceId: 'dsh.workspace.b',
            updatedAt: 40,
          ),
          task(
            id: 'dsh.session.b2',
            deviceId: secondDevice,
            workspaceId: 'dsh.workspace.b',
            updatedAt: 20,
          ),
          task(
            id: 'dsh.session.b3',
            deviceId: secondDevice,
            workspaceId: 'dsh.workspace.b',
            updatedAt: 5,
          ),
        ],
      );

      controller.selectDevice(firstDevice);
      expect(controller.recentTasks.map((task) => task.id), [
        'dsh.session.a2',
        'dsh.session.a3',
        'dsh.session.a1',
      ]);
      controller.selectDevice(secondDevice);
      expect(controller.recentTasks.map((task) => task.id), [
        'dsh.session.b1',
        'dsh.session.b2',
        'dsh.session.b3',
      ]);
      expect(
        controller.recentTasks.first.copyWith(title: '新任务').hasUserTurn,
        isTrue,
      );
    },
  );
}
