import '../mobile_build_locale.dart';

import 'package:flutter/foundation.dart';

import 'workbuddy_models.dart';

final class WorkBuddyController extends ChangeNotifier {
  WorkBuddyController({
    List<WbWorkspace>? extraWorkspaces,
    OpenMuseStrings? strings,
  }) : _strings = strings ?? OpenMuseStrings.fallback {
    _devices = [
      WbDevice(
        id: kPendingDeviceId,
        name: (_strings.mobileChooseDesktop5600a658()),
        kind: WbDeviceKind.local,
        online: false,
      ),
      WbDevice(
        id: kCloudDeviceId,
        name: (_strings.mobileCloud118c7f15()),
        kind: WbDeviceKind.cloud,
      ),
    ];
    _workspaces = [
      WbWorkspace(
        id: 'paired.pending.workspace',
        name: (_strings.mobileConnectDesktopToChooseAWorkspaceA66b600f()),
        deviceId: kPendingDeviceId,
      ),
      WbWorkspace(
        id: 'cloud.pending',
        name: (_strings.mobileSignInToLoadWorkspaces7d3d9897()),
        deviceId: kCloudDeviceId,
      ),
      ...?extraWorkspaces,
    ];
    _tasks = [];
  }

  OpenMuseStrings _strings;
  OpenMuseStrings get strings => _strings;
  void attachStrings(OpenMuseStrings value) {
    _strings = value;
    _devices = [
      for (final d in _devices)
        WbDevice(
          id: d.id,
          kind: d.kind,
          online: d.online,
          name: d.id == kPendingDeviceId
              ? value.mobileChooseDesktop5600a658()
              : d.id == kCloudDeviceId
              ? value.mobileCloud118c7f15()
              : d.name,
        ),
    ];
    _workspaces = [
      for (final w in _workspaces)
        WbWorkspace(
          id: w.id,
          deviceId: w.deviceId,
          name: w.id == 'paired.pending.workspace'
              ? value.mobileConnectDesktopToChooseAWorkspaceA66b600f()
              : w.id == 'cloud.pending'
              ? value.mobileSignInToLoadWorkspaces7d3d9897()
              : w.name,
        ),
    ];
  }

  late List<WbDevice> _devices;
  late List<WbWorkspace> _workspaces;
  late List<WbTask> _tasks;

  String selectedDeviceId = kPendingDeviceId;
  bool _deviceChosen = false;
  bool get hasDeviceChoice => _deviceChosen;
  String selectedWorkspaceId = 'paired.pending.workspace';
  // 1.0.4 temporarily uses three destinations on both mobile platforms.
  final bool appsTabEnabled =
      kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.iOS &&
          defaultTargetPlatform != TargetPlatform.android);
  bool _tasksEnabled = true;
  bool get tasksEnabled => _tasksEnabled;
  void setTasksEnabled(bool enabled) {
    if (enabled == _tasksEnabled) return;
    _tasksEnabled = enabled;
    if (!enabled) {
      drawerOpen = false;
      if (tab == WbTab.tasks) tab = WbTab.home;
      openTaskId = null;
    }
    notifyListeners();
  }

  WbTab tab = WbTab.tasks;
  AppsSection appsSection = AppsSection.overview;
  int appsReselection = 0;
  Future<bool> Function()? beforeLeavingApps;
  bool drawerOpen = false;
  String? openTaskId;
  bool tasksExpanded = true;
  bool spacesExpanded = true;
  final Set<String> expandedWorkspaces = {};
  String? accountName;
  bool signedIn = false;
  int _serial = 0;
  final Map<String, String> _lastTaskByWorkspace = {};
  final Map<String, String> _lastWorkspaceByDevice = {};

  List<WbDevice> get devices => List.unmodifiable(_devices);
  List<WbWorkspace> get workspaces => List.unmodifiable(_workspaces);
  List<WbTask> get tasks => List.unmodifiable(_tasks);

  WbDevice get selectedDevice =>
      _devices.firstWhere((device) => device.id == selectedDeviceId);

  WbWorkspace get selectedWorkspace => _workspaces.firstWhere(
    (workspace) => workspace.id == selectedWorkspaceId,
    orElse: () => _workspaces.first,
  );

  List<WbWorkspace> workspacesFor(String deviceId) =>
      _workspaces.where((workspace) => workspace.deviceId == deviceId).toList();

  List<WbTask> get taskList => _tasks
      .where((task) => task.showInTaskList && task.deviceId == selectedDeviceId)
      .toList();

  /// Only tasks with a sent user turn in a currently visible workspace.
  List<WbTask> get recentTasks {
    final visible = workspacesFor(selectedDeviceId).map((w) => w.id).toSet();
    final items =
        [
          for (final task in taskList)
            if (task.hasUserTurn && visible.contains(task.workspaceId)) task,
        ]..sort((left, right) {
          final byTime = right.updatedAt.compareTo(left.updatedAt);
          if (byTime != 0) return byTime;
          return right.id.compareTo(left.id);
        });
    return items.take(3).toList(growable: false);
  }

  List<WbTask> tasksIn(String workspaceId) => _tasks
      .where(
        (task) =>
            task.workspaceId == workspaceId &&
            task.deviceId == selectedDeviceId,
      )
      .toList();

  WbTask? get openTask {
    final id = openTaskId;
    if (id == null) return null;
    for (final task in _tasks) {
      if (task.id == id) return task;
    }
    return null;
  }

  void toggleDrawer() {
    drawerOpen = !drawerOpen;
    notifyListeners();
  }

  void closeDrawer() {
    if (!drawerOpen) return;
    drawerOpen = false;
    notifyListeners();
  }

  Future<void> selectTab(WbTab value) async {
    if (!appsTabEnabled && value == WbTab.apps) value = WbTab.tasks;
    if (tab == WbTab.apps &&
        (value != WbTab.apps || appsSection != AppsSection.overview)) {
      final guard = beforeLeavingApps;
      if (guard != null && !await guard()) return;
    }
    if (tab == WbTab.apps && value == WbTab.apps) {
      appsSection = AppsSection.overview;
      appsReselection++;
    }
    tab = value == WbTab.tasks && !tasksEnabled ? WbTab.home : value;
    drawerOpen = false;
    // Switching destinations must not discard an existing Tasks conversation.
    notifyListeners();
  }

  Future<void> selectAppsSection(AppsSection value) async {
    if (!appsTabEnabled) return selectTab(WbTab.tasks);
    if (appsSection != value) {
      final guard = beforeLeavingApps;
      if (guard != null && !await guard()) return;
    }
    appsSection = value;
    tab = WbTab.apps;
    drawerOpen = false;
    notifyListeners();
  }

  /// Named legacy routes are migrated without relying on enum indices.
  Future<void> restoreTabName(String value) => switch (value) {
    'workbench' => selectAppsSection(AppsSection.overview),
    'discover' => selectAppsSection(AppsSection.discover),
    'apps' => selectAppsSection(AppsSection.overview),
    'home' => selectTab(WbTab.home),
    'mine' || 'account' => selectTab(WbTab.mine),
    _ => selectTab(WbTab.tasks),
  };

  void selectDevice(String id, {bool automatic = false}) {
    if (automatic && _deviceChosen) return;
    if (!_devices.any((device) => device.id == id)) return;
    final newlyChosen = !automatic && !_deviceChosen;
    if (newlyChosen) _deviceChosen = true;
    if (id == selectedDeviceId) {
      if (newlyChosen) notifyListeners();
      return;
    }
    _lastWorkspaceByDevice[selectedDeviceId] = selectedWorkspaceId;
    selectedDeviceId = id;
    selectedWorkspaceId = _lastWorkspaceByDevice[id] ?? selectedWorkspaceId;
    final spaces = workspacesFor(id);
    if (spaces.isEmpty) {
      final created = WbWorkspace(
        id: 'ws.$id.default',
        name: id == kCloudDeviceId
            ? 'Cloud Workspace'
            : id.startsWith('paired.')
            ? (_strings.mobileConnectToLoadWorkspaces732b4807())
            : (_strings.mobileTasks49bc7474()),
        deviceId: id,
      );
      _workspaces = [..._workspaces, created];
      selectedWorkspaceId = created.id;
    } else if (!spaces.any(
      (workspace) => workspace.id == selectedWorkspaceId,
    )) {
      final remembered = _lastWorkspaceByDevice[id];
      selectedWorkspaceId = spaces.any((space) => space.id == remembered)
          ? remembered!
          : spaces.first.id;
    }
    openTaskId = _lastTaskByWorkspace[selectedWorkspaceId];
    notifyListeners();
  }

  void selectWorkspace(String id) {
    if (id == selectedWorkspaceId) return;
    final match = _workspaces.where((workspace) => workspace.id == id);
    if (match.isEmpty) return;
    final workspace = match.first;
    if (selectedDeviceId != workspace.deviceId) _deviceChosen = true;
    selectedDeviceId = workspace.deviceId;
    selectedWorkspaceId = workspace.id;
    final remembered = _lastTaskByWorkspace[id];
    openTaskId =
        remembered != null &&
            _tasks.any(
              (task) => task.id == remembered && task.workspaceId == id,
            )
        ? remembered
        : null;
    notifyListeners();
  }

  void toggleTasks() {
    tasksExpanded = !tasksExpanded;
    notifyListeners();
  }

  void toggleSpaces() {
    spacesExpanded = !spacesExpanded;
    notifyListeners();
  }

  void toggleWorkspace(String id) {
    if (!expandedWorkspaces.add(id)) expandedWorkspaces.remove(id);
    notifyListeners();
  }

  void startNewTask() {
    if (!tasksEnabled) return;
    _lastTaskByWorkspace.remove(selectedWorkspaceId);
    openTaskId = null;
    tab = WbTab.tasks;
    drawerOpen = false;
    notifyListeners();
  }

  void openTaskById(String id) {
    if (!tasksEnabled) return;
    openTaskId = id;
    tab = WbTab.tasks;
    drawerOpen = false;
    final task = openTask;
    if (task != null) {
      if (selectedDeviceId != task.deviceId) _deviceChosen = true;
      selectedDeviceId = task.deviceId;
      selectedWorkspaceId = task.workspaceId;
      _lastTaskByWorkspace[task.workspaceId] = task.id;
    }
    notifyListeners();
  }

  WbTask send(String raw) {
    if (!tasksEnabled) throw StateError('Task conversation disabled');
    final text = raw.trim();
    final id = 'task.local.${++_serial}';
    final title = text.length > 18 ? '${text.substring(0, 18)}…' : text;
    final reply = _replyFor(text);
    final task = WbTask(
      id: id,
      title: title,
      workspaceId: selectedWorkspaceId,
      deviceId: selectedDeviceId,
      status: WbTaskStatus.completed,
      showInTaskList: true,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      messages: [
        WbMessage(fromUser: true, text: text),
        reply,
      ],
    );
    _tasks = [task, ..._tasks];
    openTaskId = id;
    tab = WbTab.tasks;
    notifyListeners();
    return task;
  }

  void continueTask(String raw) {
    if (!tasksEnabled) return;
    final text = raw.trim();
    final current = openTask;
    if (current == null) {
      send(text);
      return;
    }
    final updated = current.copyWith(
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      messages: [
        ...current.messages,
        WbMessage(fromUser: true, text: text),
        _replyFor(text),
      ],
    );
    _tasks = [
      for (final task in _tasks)
        if (task.id == current.id) updated else task,
    ];
    notifyListeners();
  }

  WbMessage _replyFor(String text) {
    if (text.toUpperCase().contains('README')) {
      return const WbMessage(fromUser: false, blocks: readmeReply);
    }
    final where = '${selectedDevice.name} / ${selectedWorkspace.name}';
    return WbMessage(
      fromUser: false,
      text: (_strings.mobileTheTaskWasReceivedOnFilesModelsAndA82dcdb7(
        value1: where,
      )),
    );
  }

  /// Upsert only a session ID already acknowledged by Desktop session.create.
  void acceptCreatedPairedSession(WbTask session) {
    if (!tasksEnabled) return;
    if (!session.id.startsWith('dsh.session.') ||
        !_workspaces.any(
          (workspace) =>
              workspace.id == session.workspaceId &&
              workspace.deviceId == session.deviceId,
        )) {
      throw StateError('Created session is outside the Desktop catalog');
    }
    _tasks = [session, ..._tasks.where((task) => task.id != session.id)];
    notifyListeners();
  }

  void replacePairedCatalog({
    required String deviceId,
    required List<WbWorkspace> workspaces,
    required List<WbTask> sessions,
  }) {
    final previousWorkspaceId = selectedWorkspaceId;
    final wasSelected = selectedDeviceId == deviceId;
    _workspaces = [
      ..._workspaces.where((workspace) => workspace.deviceId != deviceId),
      ...workspaces,
    ];
    _tasks = [
      ..._tasks.where(
        (task) =>
            task.deviceId != deviceId || !task.id.startsWith('dsh.session.'),
      ),
      ...sessions,
    ];
    _lastTaskByWorkspace.removeWhere(
      (workspaceId, taskId) => !_tasks.any(
        (task) => task.id == taskId && task.workspaceId == workspaceId,
      ),
    );
    if (openTaskId != null && !_tasks.any((task) => task.id == openTaskId)) {
      openTaskId = null;
    }
    if (wasSelected && workspaces.isEmpty) {
      if (selectedDeviceId == deviceId) {
        selectedWorkspaceId = _workspaces.isEmpty
            ? previousWorkspaceId
            : _workspaces.first.id;
      }
    } else if (wasSelected) {
      selectedWorkspaceId =
          workspaces.any((workspace) => workspace.id == previousWorkspaceId)
          ? previousWorkspaceId
          : workspaces.first.id;
    }
    notifyListeners();
  }

  void replaceCloudWorkspaces(List<WbWorkspace> values) {
    final cloudValues = values.isEmpty
        ? [
            WbWorkspace(
              id: 'cloud.pending',
              name: (_strings.mobileNoCloudWorkspaces0eaeeb2f()),
              deviceId: kCloudDeviceId,
            ),
          ]
        : values;
    _workspaces = [
      ..._workspaces.where((workspace) => workspace.deviceId != kCloudDeviceId),
      ...cloudValues,
    ];
    if (selectedDeviceId == kCloudDeviceId &&
        !workspacesFor(
          kCloudDeviceId,
        ).any((workspace) => workspace.id == selectedWorkspaceId)) {
      final spaces = workspacesFor(kCloudDeviceId);
      if (spaces.isNotEmpty) selectedWorkspaceId = spaces.first.id;
    }
    notifyListeners();
  }

  void replaceCloudCatalog({
    required List<WbWorkspace> workspaces,
    required List<WbTask> tasks,
    String? selectedWorkspace,
    String? selectedTask,
  }) {
    _workspaces = [
      ..._workspaces.where((w) => w.deviceId != kCloudDeviceId),
      ...workspaces,
    ];
    if (workspaces.isEmpty) {
      _workspaces.add(
        WbWorkspace(
          id: 'cloud.pending',
          name: _strings.mobileNoCloudWorkspaces0eaeeb2f(),
          deviceId: kCloudDeviceId,
        ),
      );
    }
    _tasks = [..._tasks.where((t) => t.deviceId != kCloudDeviceId), ...tasks];
    if (selectedWorkspace != null) {
      _lastWorkspaceByDevice[kCloudDeviceId] = selectedWorkspace;
      if (selectedTask != null) {
        _lastTaskByWorkspace[selectedWorkspace] = selectedTask;
      } else {
        _lastTaskByWorkspace.remove(selectedWorkspace);
      }
    }
    if (selectedDeviceId == kCloudDeviceId) {
      if (selectedWorkspace != null) selectedWorkspaceId = selectedWorkspace;
      openTaskId = selectedTask;
      if (selectedTask != null) {
        _lastTaskByWorkspace[selectedWorkspaceId] = selectedTask;
      }
    }
    notifyListeners();
  }

  void upsertDevice(WbDevice device) {
    final index = _devices.indexWhere((item) => item.id == device.id);
    if (index < 0) {
      _devices = [..._devices, device];
    } else {
      _devices = [
        for (final item in _devices)
          if (item.id == device.id) device else item,
      ];
    }
    notifyListeners();
  }

  /// Drop account-owned projections, retaining installation-local workspaces.
  /// No remote data is deleted and existing task resource identities never move.
  void resetAccountWorkspaceProjection() {
    bool accountDevice(String id) =>
        id == kCloudDeviceId ||
        id.startsWith('paired.') && id != kPendingDeviceId;
    _lastWorkspaceByDevice.clear();
    _lastTaskByWorkspace.clear();
    _devices = _devices
        .where((d) => !d.id.startsWith('paired.') || d.id == kPendingDeviceId)
        .toList();
    _workspaces = _workspaces.where((w) => !accountDevice(w.deviceId)).toList();
    _tasks = _tasks.where((t) => !accountDevice(t.deviceId)).toList();
    _workspaces.add(
      WbWorkspace(
        id: 'cloud.pending',
        name: _strings.mobileSignInToLoadWorkspaces7d3d9897(),
        deviceId: kCloudDeviceId,
      ),
    );
    _deviceChosen = false;
    selectedDeviceId = kPendingDeviceId;
    selectedWorkspaceId = 'paired.pending.workspace';
    openTaskId = null;
    expandedWorkspaces.removeWhere((id) => !_workspaces.any((w) => w.id == id));
    notifyListeners();
  }

  void setAccount({required bool signedIn, String? name}) {
    this.signedIn = signedIn;
    accountName = name;
    notifyListeners();
  }
}
