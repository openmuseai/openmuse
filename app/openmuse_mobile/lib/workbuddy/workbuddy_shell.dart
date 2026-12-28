import 'attachments/attachments.dart';
import 'rejected_prompt_store.dart';
import '../mobile_ai_sharing.dart';
import 'desktop_discovery_sheet.dart';
import 'task_file_preview.dart';
import 'workbuddy_workspace_picker.dart';
import 'workbuddy_composer.dart';
import 'workbuddy_model_picker.dart';
import '../mobile_plugins/mobile_apps_page.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_cloud_workspace_plugin/openmuse_cloud_workspace_plugin.dart'
    show CloudTaskRouting, OpenMuseCloudWorkspacePlugin;
import 'package:muse_dsh_conversation_core/muse_dsh_conversation_core.dart';
import 'package:openmuse_task_notifications/openmuse_task_notifications.dart';
import 'package:openmuse_resource_center_host/openmuse_resource_center_host.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'dart:async';
import '../task_conversation_gate.dart';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:muse_speech_contract/muse_speech_contract.dart';
import 'package:muse_speech_core/muse_speech_core.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_host_shell/openmuse_host_shell.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_mobile_plugin_market/openmuse_mobile_plugin_market.dart';
import 'package:openmuse_remote_workbench/openmuse_remote_workbench.dart';
import 'package:openmuse_workspace_paired/openmuse_workspace_paired.dart';

import 'package:openmuse_speech_input/openmuse_speech_input.dart';
import '../speech_model_manager.dart';
import '../native_dsh_page.dart';
import '../mobile_dsh_connection.dart';
import '../mobile_plugin_detail_page.dart';
import '../plugin_interaction_remote.dart';
import '../mobile_plugins/mobile_workbench_page.dart';
import '../mobile_plugins/mobile_my_page.dart';
import '../mobile_plugins/paired_mobile_context.dart';
import 'cloud_desktop.dart';
import 'workbuddy_controller.dart';
import 'workbuddy_icons.dart';
import 'workbuddy_task_sheets.dart';
import 'workbuddy_models.dart';
import 'workbuddy_theme.dart';

final class _SavedDesktop {
  const _SavedDesktop({required this.kind, this.deviceRef, this.workspaceId});

  final String kind;
  final String? deviceRef;
  final String? workspaceId;

  Map<String, Object?> toJson() => {
    'kind': kind,
    if (deviceRef != null) 'deviceRef': deviceRef,
    if (workspaceId != null) 'workspaceId': workspaceId,
  };

  factory _SavedDesktop.fromJson(Map<String, Object?> json) {
    final deviceRef = json['deviceRef'];
    final workspaceId = json['workspaceId'];
    final workspace = workspaceId is String && workspaceId.isNotEmpty
        ? workspaceId
        : null;
    if (json['kind'] == 'cloud') {
      return _SavedDesktop(kind: 'cloud', workspaceId: workspace);
    }
    if (deviceRef is! String || deviceRef.isEmpty) {
      throw const FormatException('saved desktop is missing deviceRef');
    }
    return _SavedDesktop(
      kind: 'desktop',
      deviceRef: deviceRef,
      workspaceId: workspace,
    );
  }
}

final class WorkBuddyShell extends StatefulWidget {
  const WorkBuddyShell({
    super.key,
    required this.controller,
    this.authentication,
    this.configGate,
    this.pairedDesktop,
    this.catalog,
    this.remoteAgentEndpoint,
    this.cloudLabel,
    this.onSignOut,
    this.onDeleteAccount,
    this.speechRecognition,
    this.debugSpeechSource,
    this.remoteWorkbench,
    this.mobileMarketPlugin,
    this.deviceSelectionStore,
    this.pluginRegistry,
    this.resources,
    this.resourceFailure,
    this.onRetryResources,
    this.themeMode = ThemeMode.system,
    this.onThemeMode,
    this.onOpenWord,
    this.onOpenPdf,
    this.onOpenSpreadsheet,
  });

  final TaskConversationGate? configGate;
  final WorkBuddyController controller;
  final OpenMuseAuthenticationController? authentication;
  final PairedDesktopMobileController? pairedDesktop;
  final WorkspaceCatalogPort? catalog;
  final RemoteAgentEndpoint? remoteAgentEndpoint;
  final String? cloudLabel;
  final Future<void> Function()? onSignOut;
  final Future<void> Function()? onDeleteAccount;
  final SpeechRecognitionPort? speechRecognition;

  /// Debug-only E2E seam supplied by the Mobile Host. It is never populated
  /// from a plugin wire request or other untrusted input.
  final SpeechAudioSource? debugSpeechSource;
  final RemoteWorkbenchController? remoteWorkbench;
  final OpenMuseMobilePluginMarket? mobileMarketPlugin;
  final SecureValueStore? deviceSelectionStore;
  final OpenMusePluginRegistry? pluginRegistry;
  final NativeResourceCenter? resources;
  final Object? resourceFailure;
  final VoidCallback? onRetryResources;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeMode;
  final VoidCallback? onOpenWord;
  final VoidCallback? onOpenPdf;
  final VoidCallback? onOpenSpreadsheet;

  @override
  State<WorkBuddyShell> createState() => _WorkBuddyShellState();
}

final class _WorkBuddyShellState extends State<WorkBuddyShell>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _drawer;
  final _composer = TextEditingController();
  final _focus = FocusNode();
  final _workbenchKey = GlobalKey<MobileWorkbenchPageState>();
  final _appsEditing = ValueNotifier<bool>(false);
  final _managementReturn = AppsReturnController();
  bool _voiceMode = false;
  bool _holdingVoice = false;
  bool _voiceReleased = false;
  bool _cancelVoiceOnRelease = false;
  bool _speechOpening = false;
  int _voiceAttempt = 0;
  bool _checkingMicrophone = false;
  bool _stopSpeechWhenOpened = false;
  bool _cancelSpeechWhenOpened = false;
  SpeechSession? _speechSession;
  StreamSubscription<SpeechEvent>? _speechEvents;
  SpeechDraftBuffer? _speechDraft;
  final NativeDshSessionHandle _sessionHandle = NativeDshSessionHandle();
  OpenMuseTaskNotifications? get _notifications {
    final plugin = widget.pluginRegistry?.plugin(
      'com.openmuse.task-notifications',
    );
    return plugin is OpenMuseTaskNotifications ? plugin : null;
  }

  String? _notificationScope;
  String? _notificationRegion;
  void _notificationActivation() {
    if (mounted && widget.authentication?.snapshot.identity != null) {
      unawaited(controller.selectTab(WbTab.tasks));
    }
  }

  void _syncNotificationScope() {
    final subject = widget.authentication?.snapshot.identity?.subject;
    final connection = widget.pairedDesktop?.snapshot.connection;
    final grant = connection?.accountRef == subject
        ? connection?.grantRef
        : null;
    final scope =
        subject == null || grant == null || _notificationRegion == null
        ? null
        : jsonEncode([_notificationRegion, subject, grant]);
    _notificationScope = scope;
    _notifications?.setScope(scope);
  }

  final List<String> _recentNativeSessionIds = [];
  String? _nativeConnectionKey;
  MobileDshConnection? _dshConnection;
  MobileDshRecentMessages? _recentMessages;
  String? _pendingSessionId;
  String? _pendingPrompt;
  String? _pendingOriginalText;
  final _sent = SentInputs();
  String? _historyEnvironment;
  void _bindHistory() {
    final subject = _appsAccountSubject;
    final env = _historyEnvironment;
    _sent.history = subject == null || env == null
        ? null
        : AttachmentHistory(AttachmentHistory.privateRoot, env, subject);
  }

  final _inputDrafts = <String, AttachmentDraft>{};
  AttachmentDraft get _inputs =>
      _inputDrafts.putIfAbsent(_currentDraftScope, AttachmentDraft.new);
  AttachmentDraft? _pendingInputs;
  void _cancelPendingPrompt() {
    _pendingInputs?.finish(sent: false, failure: const InputFailure('revoked'));
    _pendingInputs = null;
    _pendingPrompt = null;
    _pendingOriginalText = null;
    _pendingSessionId = null;
  }

  void _clearInputs() {
    for (final draft in _inputDrafts.values.toSet()) {
      draft.dispose();
    }
    _inputDrafts.clear();
    _sent.clear();
    _cancelPendingPrompt();
  }

  void _moveInputs(String oldScope) {
    if (oldScope == _currentDraftScope) return;
    final original = _inputDrafts.remove(oldScope);
    if (original == null) return;
    _inputDrafts[_currentDraftScope]?.dispose();
    _inputDrafts[_currentDraftScope] = original;
  }

  bool _desktopBindOffered = false;
  bool _initialAuthResolved = false;
  int _desktopBindAttempts = 0;
  Timer? _desktopRenewalTimer;
  Future<void>? _desktopRestoreTask;
  String? _desktopRestoreDeviceRef;
  bool _submitting = false;
  String? _creatingPrompt;
  bool _appForeground = true;

  RemoteAgentController? _cloudAgent;
  bool _updatingCloud = false;
  String? _lastCloudPublishedScope;
  String? _draftScope;
  String? _draftDevice;
  final Map<String, String> _locationDrafts = {};
  String get _currentDraftScope =>
      '${controller.selectedDeviceId}/${controller.selectedWorkspaceId}/${controller.openTaskId ?? 'new'}';
  void _locationChanged() {
    if (_updatingCloud || !mounted) return;
    final scope = _currentDraftScope;
    if (_draftScope == scope) return;
    if (_pendingInputs != null &&
        controller.openTaskId != 'dsh.session.$_pendingSessionId') {
      _cancelPendingPrompt();
    }
    if (_draftScope != null) _locationDrafts[_draftScope!] = _composer.text;
    if (_draftDevice == kCloudDeviceId) {
      _cloudAgent?.draft.text = _composer.text;
      if (controller.selectedDeviceId != kCloudDeviceId) {
        _cloudAgent?.revokePendingSend();
      }
    }
    _draftScope = scope;
    setState(() {});
    _draftDevice = controller.selectedDeviceId;
    _composer.text = _locationDrafts[scope] ?? '';
    final cloud = _cloudAgent;
    if (cloud == null || controller.selectedDeviceId != kCloudDeviceId) return;
    final workspace = controller.selectedWorkspaceId.replaceFirst(
      RegExp(r'^cloud\.'),
      '',
    );
    if (workspace == 'pending') return;
    final id = controller.openTaskId?.replaceFirst('cloud.task.', '');
    if (cloud.selectedTask == id && cloud.selectedWorkspace == workspace) {
      return;
    }
    final task = id == null
        ? null
        : cloud.tasks.where((t) => t['id'] == id).firstOrNull;
    unawaited(cloud.selectTask(task, workspace: workspace));
  }

  void _syncCloudAgent() {
    final cloud = _cloudAgent;
    if (cloud == null || !mounted) return;
    final cloudScope =
        '${cloud.selectedWorkspace}/${cloud.selectedTask ?? 'new'}';
    final changedCloudScope = cloudScope != _lastCloudPublishedScope;
    _lastCloudPublishedScope = cloudScope;
    _updatingCloud = true;
    controller.replaceCloudCatalog(
      workspaces: [
        for (final w in cloud.workspaces)
          WbWorkspace(
            id: 'cloud.${w.id}',
            name: w.title,
            deviceId: kCloudDeviceId,
          ),
      ],
      tasks: [
        for (final task in cloud.tasks)
          WbTask(
            id: 'cloud.task.${task['id']}',
            // TaskStore.append assigns the raw title only on user.text.
            // A localized fallback is presentation, never proof of a send.
            hasSentMessage: (task['title'] as String).trim().isNotEmpty,
            title: (task['title'] as String).isEmpty
                ? stringsOf(context).commonCloudNewTask()
                : task['title'] as String,
            workspaceId: 'cloud.${task['workspaceId']}',
            deviceId: kCloudDeviceId,
            status: task['active'] == true
                ? WbTaskStatus.running
                : WbTaskStatus.completed,
            messages: const [],
            showInTaskList: true,
            updatedAt: task['updated'] as int? ?? 0,
          ),
      ],
      selectedWorkspace: cloud.selectedWorkspace == null
          ? null
          : 'cloud.${cloud.selectedWorkspace}',
      selectedTask: cloud.selectedTask == null
          ? null
          : 'cloud.task.${cloud.selectedTask}',
    );
    _updatingCloud = false;
    // Allocation promotes the current draft to a task without navigating.
    // Keep anything typed while the request was in flight in the same editor.
    if (controller.selectedDeviceId == kCloudDeviceId &&
        cloud.sending &&
        changedCloudScope &&
        _draftScope?.endsWith('/new') == true) {
      _moveInputs(_draftScope!);
      _draftScope = _currentDraftScope;
      return;
    }
    if (!changedCloudScope && _draftScope == _currentDraftScope) return;
    _locationChanged();
    if (controller.selectedDeviceId == kCloudDeviceId && changedCloudScope) {
      _composer.text = _locationDrafts[_currentDraftScope] ?? cloud.draft.text;
    }
  }

  SpeechModelManager? _speechModels;
  WorkBuddyController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _draftScope = _currentDraftScope;
    _draftDevice = controller.selectedDeviceId;
    controller.beforeLeavingApps = () async =>
        await _workbenchKey.currentState?.requestLeave() ?? true;
    WidgetsBinding.instance.addObserver(this);
    _drawer = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      value: controller.drawerOpen ? 1 : 0,
    );
    _cloudAgent = widget.remoteAgentEndpoint == null
        ? null
        : RemoteAgentController(
            endpoint: widget.remoteAgentEndpoint!,
            inlineReplies: true,
            checkSharingOnEverySend: true,
          );
    _cloudAgent?.addListener(_syncCloudAgent);
    controller.addListener(_locationChanged);
    controller.addListener(_syncDrawer);
    controller.addListener(_syncPluginContexts);
    widget.authentication?.addListener(_syncAccount);
    // Let _syncAccount consume the first resolved snapshot. A shell rebuilt
    // by a task-policy change is restoring a session, even if already signed in.
    widget.pairedDesktop?.addListener(_syncDevices);
    widget.pairedDesktop?.addListener(_syncPluginContexts);
    _syncAccount();
    _syncDevices();
    _syncPluginContexts();
    _sessionHandle.addListener(_syncSession);
    _sessionHandle.onTaskOutcome = (event) {
      if (!mounted) return;
      final transport = _dshConnection;
      if (transport == null ||
          !_sessionHandle.isBoundToClient(transport.client)) {
        return;
      }
      _syncNotificationScope();
      unawaited(
        _notifications?.observe(
          sessionId: event.sessionId,
          sequence: event.sequence,
          succeeded: event.result == DshTaskResult.completed,
          strings: stringsOf(context),
        ),
      );
    };
    unawaited(_loadCloud());
    if (widget.debugSpeechSource != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_startVoice(source: widget.debugSpeechSource));
      });
    }
  }

  bool _sessionUpdateScheduled = false;
  void _syncSession() {
    if (!mounted) return;
    // Attach/detach may run while a child is built or unmounted. Defer the
    // parent's repaint until Flutter has finished that frame.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_sessionUpdateScheduled) return;
      _sessionUpdateScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _sessionUpdateScheduled = false;
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _syncPluginContexts() {
    final registry = widget.pluginRegistry;
    if (registry == null) return;
    final paired = widget.pairedDesktop?.snapshot.connection;
    final connection =
        paired != null &&
            controller.selectedDeviceId == 'paired.${paired.deviceRef}'
        ? paired
        : null;
    for (final descriptor in registry.descriptors) {
      final plugin = registry.plugin(descriptor.id);
      if (plugin is PairedMobileContextContributor) {
        (plugin as PairedMobileContextContributor).updatePairedContext(
          connection: connection,
          workspaces: controller.workspaces,
          selectedWorkspaceId: controller.selectedWorkspace.id,
        );
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final environment =
        RuntimeConfigScope.maybeOf(context)?.storageIdentity ?? 'local';
    if (_historyEnvironment != environment) {
      _sent.clear();
      _historyEnvironment = environment;
      _bindHistory();
    }
    final notificationConfigScope = RuntimeConfigScope.maybeOf(
      context,
    )?.json['scope'];
    _notificationRegion = notificationConfigScope is Map
        ? notificationConfigScope['dataRegion'] as String?
        : null;
    _notifications?.onOpenTasks = _notificationActivation;
    _syncNotificationScope();
    unawaited(_notifications?.consumeActivation());
    final speech = widget.speechRecognition;
    if (_speechModels == null && speech is OpenMuseSpeechInputPlugin) {
      _speechModels = SpeechModelManager(
        speech.localModel,
        beforeRemove: speech.releaseLocalEngine,
        downloadOrigin: RuntimeConfigScope.maybeOf(
          context,
        )?.serviceUri(ServiceId.cloud),
      );
    }
  }

  @override
  void didUpdateWidget(covariant WorkBuddyShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.authentication != widget.authentication) {
      oldWidget.authentication?.removeListener(_syncAccount);
      widget.authentication?.addListener(_syncAccount);
      _syncAccount();
    }
    if (oldWidget.pairedDesktop != widget.pairedDesktop) {
      oldWidget.pairedDesktop?.removeListener(_syncDevices);
      oldWidget.pairedDesktop?.removeListener(_syncPluginContexts);
      _desktopRenewalTimer?.cancel();
      _nativeConnectionKey = null;
      widget.pairedDesktop?.addListener(_syncDevices);
      widget.pairedDesktop?.addListener(_syncPluginContexts);
      _syncDevices();
    }
    if (oldWidget.pluginRegistry != widget.pluginRegistry) {
      _syncPluginContexts();
    }
    if (oldWidget.catalog != widget.catalog && _cloudAgent == null) {
      unawaited(_loadCloud());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_notifications?.refreshAuthorization());
      _appForeground = true;
      _syncAutomaticDesktop();
      unawaited(_restoreDesktopConnection());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _appForeground = false;
      _voiceAttempt++;
      // A microphone hold never survives switching apps or revoking access.
      if (_speechOpening || _speechSession != null) {
        _cancelSpeechWhenOpened = true;
        final session = _speechSession;
        if (session != null) {
          _restoreSpeechDraft();
          unawaited(
            widget.speechRecognition
                ?.cancel(session.ref)
                .catchError((Object _) {}),
          );
        }
      }
    }
  }

  void _syncDrawer() {
    if (!mounted) return;
    _rememberNativeSession();
    _persistPairedSelection();
    if (controller.drawerOpen) {
      _focus.unfocus();
      _drawer.forward();
    } else {
      _drawer.reverse();
    }
  }

  MobileAiSharing? _sharing;
  MobileAiSharing get _aiSharing => _sharing ??= MobileAiSharing(
    _appsAccountSubject == null ? null : widget.deviceSelectionStore,
    RuntimeConfigScope.maybeOf(context)?.storageIdentity ?? 'local',
    _appsAccountSubject ?? '',
    openSettings: _openRunSettings,
    onRevoke: () {
      _cloudAgent?.revokePendingSend();
      _sessionHandle.revokeSendApproval();
    },
  );
  String? _appsAccountSubject;
  void _syncAccount() {
    final snapshot = widget.authentication?.snapshot;
    final identity = snapshot?.identity;
    final accountChanged = _appsAccountSubject != identity?.subject;
    if (accountChanged) {
      _clearInputs();
      _sharing?.invalidate();
      _sharing = null;
      _selectionAccountReady = null;
      _autoAttempt = null;
      _autoRetryAfter = null;
      // Draft and Cloud projections belong to an account, even when a later
      // account receives the same device/workspace/task identifiers.
      _cloudAgent?.removeListener(_syncCloudAgent);
      _cloudAgent?.dispose();
      _cloudAgent = identity == null || widget.remoteAgentEndpoint == null
          ? null
          : RemoteAgentController(
              endpoint: widget.remoteAgentEndpoint!,
              inlineReplies: true,
              checkSharingOnEverySend: true,
              rejectedPrompts: widget.deviceSelectionStore == null
                  ? null
                  : SecureRejectedPromptStore(
                      widget.deviceSelectionStore!,
                      widget.remoteAgentEndpoint!.origin,
                      identity.subject,
                    ),
            );
      _cloudAgent?.addListener(_syncCloudAgent);
      _lastCloudPublishedScope = null;
      if (_appsAccountSubject != null) {
        _locationDrafts.clear();
        _draftScope = null;
        _draftDevice = null;
        _composer.clear();
        controller.resetAccountWorkspaceProjection();
      }
      _savedWorkspaces.clear();
      _savedWorkspaceId = null;
      _persistedSelectionToken = null;
      _appsAccountSubject = identity?.subject;
      _bindHistory();
      controller.appsSection = AppsSection.overview;
      _appsEditing.value = false;
    }
    final firstResolvedState =
        !_initialAuthResolved &&
        (snapshot?.phase == OpenMuseAuthenticationPhase.signedOut ||
            snapshot?.isAuthenticated == true ||
            snapshot?.phase == OpenMuseAuthenticationPhase.failure);
    if (firstResolvedState) _initialAuthResolved = true;
    final becameSignedIn = identity != null && !controller.signedIn;
    controller.setAccount(
      signedIn: identity != null,
      name: identity?.displayLabel,
    );
    _syncNotificationScope();
    if (identity == null) {
      _desktopBindOffered = false;
      _desktopBindAttempts = 0;
      return;
    }
    // Token renewal is not navigation. Reloading the current task disables
    // its editor and discards the active IME composition and selection.
    if (becameSignedIn ||
        accountChanged ||
        firstResolvedState ||
        _cloudAgent == null ||
        _cloudAgent!.status == 401) {
      unawaited(_loadCloud());
    }
    if (becameSignedIn || accountChanged) {
      unawaited(_restoreSavedDesktop(identity.subject, !firstResolvedState));
    }
  }

  String? _savedWorkspaceId;
  String? _selectionAccountReady;
  String? _persistedSelectionToken;
  final _savedWorkspaces = <String, String>{};
  Future<void> _selectionWrites = Future.value();

  String _desktopSelectionKey(String subject) =>
      'openmuse.mobile.desktop.${RuntimeConfigScope.maybeOf(context)?.storageIdentity ?? 'local'}.${base64Url.encode(utf8.encode(subject))}';

  Future<void> _restoreSavedDesktop(String subject, bool interactive) async {
    final store = widget.deviceSelectionStore;
    String? raw;
    if (store != null) {
      try {
        raw = await store.read(_desktopSelectionKey(subject));
        if (raw == null) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          if (!mounted ||
              widget.authentication?.snapshot.identity?.subject != subject) {
            return;
          }
          raw = await store.read(_desktopSelectionKey(subject));
        }
      } on Object catch (error) {
        debugPrint('OpenMuse Desktop selection restore: $error');
      }
    }
    if (!mounted ||
        widget.authentication?.snapshot.identity?.subject != subject) {
      return;
    }
    _selectionAccountReady = subject;
    if (controller.hasDeviceChoice) {
      _persistPairedSelection();
      return;
    }
    _savedWorkspaces.clear();
    if (raw != null && raw.startsWith('{')) {
      try {
        final values = (jsonDecode(raw) as Map)['workspaces'];
        if (values is Map) {
          for (final entry in values.entries) {
            if (entry.key is String && entry.value is String) {
              _savedWorkspaces[entry.key as String] = entry.value as String;
            }
          }
        }
      } on Object {
        /* An invalid preference cannot select another device. */
      }
    }
    final saved = raw == null ? null : _parseSavedDesktop(raw);
    if (saved == null) {
      _syncAutomaticDesktop();
      if (interactive) _offerDesktopBind();
      return;
    }
    _desktopBindOffered = true;
    _savedWorkspaceId = saved.workspaceId;
    if (saved.kind == 'cloud') {
      controller.selectDevice(kCloudDeviceId);
      _applySavedWorkspace();
      return;
    }
    final deviceRef = saved.deviceRef;
    if (deviceRef == null || deviceRef.isEmpty) {
      if (interactive) _offerDesktopBind();
      return;
    }
    final id = 'paired.$deviceRef';
    final matches = widget.pairedDesktop?.devices.where(
      (device) => device.deviceRef == deviceRef,
    );
    final known = matches == null || matches.isEmpty ? null : matches.first;
    controller.upsertDevice(
      WbDevice(
        id: id,
        name: known?.displayName ?? 'Desktop',
        kind: WbDeviceKind.local,
        online: known?.online ?? false,
      ),
    );
    controller.selectDevice(id);
    _applySavedWorkspace();
    unawaited(_restoreDesktopConnection(deviceRef: deviceRef, force: true));
  }

  void _persistPairedSelection() {
    if (!controller.hasDeviceChoice) return;
    if (_selectionAccountReady !=
        widget.authentication?.snapshot.identity?.subject) {
      return;
    }
    final saved = _selectionToSave();
    if (saved == null) return;
    final token = '${saved.kind}|${saved.deviceRef}|${saved.workspaceId}';
    if (token == _persistedSelectionToken) return;
    _persistedSelectionToken = token;
    unawaited(_writeDesktopSelection(saved));
  }

  _SavedDesktop? _selectionToSave() {
    final id = controller.selectedDeviceId;
    if (id == kCloudDeviceId) {
      return _SavedDesktop(
        kind: 'cloud',
        workspaceId: _persistableWorkspaceId(),
      );
    }
    if (!id.startsWith('paired.') || id == kPendingDeviceId) return null;
    final deviceRef = id.substring('paired.'.length);
    if (deviceRef.isEmpty || deviceRef == 'pending') return null;
    return _SavedDesktop(
      kind: 'desktop',
      deviceRef: deviceRef,
      workspaceId: _persistableWorkspaceId(),
    );
  }

  String? _persistableWorkspaceId() {
    final id = controller.selectedWorkspaceId;
    if (id.startsWith('dsh.workspace.') || id.startsWith('cloud.')) {
      if (id != 'cloud.pending') return id;
    }
    return _savedWorkspaces[controller.selectedDeviceId];
  }

  void _applySavedWorkspace() {
    final id =
        _savedWorkspaces[controller.selectedDeviceId] ?? _savedWorkspaceId;
    if (id == null) return;
    if (!controller.workspaces.any(
      (workspace) =>
          workspace.id == id &&
          workspace.deviceId == controller.selectedDeviceId,
    )) {
      return;
    }
    if (controller.selectedWorkspaceId != id) controller.selectWorkspace(id);
  }

  Future<void> _rememberDesktop(String deviceRef) {
    final workspaceId = controller.selectedDeviceId == 'paired.$deviceRef'
        ? _persistableWorkspaceId()
        : _savedWorkspaces['paired.$deviceRef'];
    return _writeDesktopSelection(
      _SavedDesktop(
        kind: 'desktop',
        deviceRef: deviceRef,
        workspaceId: workspaceId,
      ),
    );
  }

  Future<void> _writeDesktopSelection(_SavedDesktop saved) async {
    final subject = widget.authentication?.snapshot.identity?.subject;
    final store = widget.deviceSelectionStore;
    if (subject == null || store == null) return;
    if (saved.workspaceId != null &&
        saved.workspaceId != 'cloud.pending' &&
        (saved.workspaceId!.startsWith('dsh.workspace.') ||
            saved.workspaceId!.startsWith('cloud.'))) {
      _savedWorkspaceId = saved.workspaceId;
    }
    final deviceId = saved.kind == 'cloud'
        ? kCloudDeviceId
        : 'paired.${saved.deviceRef}';
    if (saved.workspaceId case final id?) _savedWorkspaces[deviceId] = id;
    final key = _desktopSelectionKey(subject);
    final payload = jsonEncode({
      ...saved.toJson(),
      'workspaces': Map.of(_savedWorkspaces),
    });
    _selectionWrites = _selectionWrites
        .then((_) => store.write(key, payload))
        .catchError((Object error) {
          _persistedSelectionToken = null;
          debugPrint('OpenMuse Desktop selection save: ${error.runtimeType}');
        });
    await _selectionWrites;
  }

  _SavedDesktop? _parseSavedDesktop(String raw) {
    if (!raw.startsWith('{')) {
      if (raw.isEmpty) return null;
      return _SavedDesktop(kind: 'desktop', deviceRef: raw);
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return _SavedDesktop.fromJson(decoded.cast<String, Object?>());
    } on Object {
      return null;
    }
  }

  void _offerDesktopBind() {
    if (!controller.tasksEnabled ||
        widget.remoteAgentEndpoint != null ||
        _desktopBindOffered ||
        !mounted ||
        widget.pairedDesktop?.directory == null) {
      return;
    }
    if (widget.pairedDesktop?.snapshot.connection != null) {
      _desktopBindOffered = true;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          widget.remoteAgentEndpoint != null ||
          _desktopBindOffered ||
          !controller.tasksEnabled ||
          !controller.signedIn) {
        return;
      }
      if (widget.pairedDesktop?.snapshot.connection != null) {
        _desktopBindOffered = true;
        return;
      }
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) {
        // Allow a sign-in transition to finish, never present above another page.
        if (_desktopBindAttempts < 20) {
          _desktopBindAttempts += 1;
          _offerDesktopBind();
        }
        return;
      }
      _desktopBindOffered = true;
      unawaited(_hasDesktop ? _promptBindDesktop() : _chooseDevice());
    });
  }

  OpenMuseWorkspaceHomeContributor? get _workspaceHome {
    final registry = widget.pluginRegistry;
    if (registry == null) return null;
    for (final descriptor in registry.descriptors) {
      if (registry.stateOf(descriptor.id) != OpenMusePluginState.active) {
        continue;
      }
      final plugin = registry.plugin(descriptor.id);
      if (plugin is OpenMuseWorkspaceHomeContributor) {
        return plugin as OpenMuseWorkspaceHomeContributor;
      }
    }
    return null;
  }

  Future<void> _promptBindDesktop({bool reselect = false}) async {
    final localeStrings = stringsOf(context);

    if (!mounted ||
        (!reselect && widget.pairedDesktop?.snapshot.connection != null)) {
      return;
    }
    unawaited(
      widget.pairedDesktop?.directory?.refresh() ?? Future<void>.value(),
    );
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (context) => _DesktopBindSheet(
        paired: widget.pairedDesktop,
        selectedDeviceId: controller.selectedDeviceId,
        onRecent: () {
          Navigator.pop(context);
          controller.toggleDrawer();
        },
        onCloud: () async {
          Navigator.pop(context);
          if (widget.authentication?.snapshot.isAuthenticated != true) {
            await _openLogin();
            if (!mounted ||
                widget.authentication?.snapshot.isAuthenticated != true) {
              return;
            }
          }
          await _loadCloud();
          if (mounted) controller.selectDevice(kCloudDeviceId);
        },
        onConnect: (device) async {
          if (!device.online || !device.supportsPairedDesktop) {
            final deviceId = 'paired.${device.deviceRef}';
            controller.upsertDevice(
              WbDevice(
                id: deviceId,
                name: device.displayName,
                kind: WbDeviceKind.local,
                online: device.online,
              ),
            );
            controller.selectDevice(deviceId);
            unawaited(_rememberDesktop(device.deviceRef));
            if (mounted) {
              ScaffoldMessenger.of(this.context).showSnackBar(
                SnackBar(
                  content: Text(
                    (localeStrings
                        .mobileDesktopSelectedWorkspacesWillLoadWhen38e1c99f()),
                  ),
                ),
              );
            }
            if (context.mounted) Navigator.pop(context);
            unawaited(
              _restoreDesktopConnection(
                deviceRef: device.deviceRef,
                force: true,
              ),
            );
            return;
          }
          final connected = await widget.pairedDesktop?.connectDevice(
            device,
            force: reselect,
          );
          final connection = widget.pairedDesktop?.snapshot.connection;
          if (connected == true && connection != null && mounted) {
            final deviceId = 'paired.${connection.deviceRef}';
            controller.selectDevice(deviceId);
            unawaited(_rememberDesktop(connection.deviceRef));
            await _publishDesktopCatalog(connection, deviceId);
            if (context.mounted) Navigator.pop(context);
            return;
          }
          final message = widget.pairedDesktop?.snapshot.failureMessage;
          final deviceId = 'paired.${device.deviceRef}';
          controller.upsertDevice(
            WbDevice(
              id: deviceId,
              name: device.displayName,
              kind: WbDeviceKind.local,
              online: device.online,
            ),
          );
          controller.selectDevice(deviceId);
          unawaited(_rememberDesktop(device.deviceRef));
          if (mounted && message != null && message.isNotEmpty) {
            ScaffoldMessenger.of(
              this.context,
            ).showSnackBar(SnackBar(content: Text(message)));
          }
          if (context.mounted) Navigator.pop(context);
          unawaited(
            _restoreDesktopConnection(deviceRef: device.deviceRef, force: true),
          );
        },
      ),
    );
  }

  void _syncDevices() {
    _syncNotificationScope();
    final paired = widget.pairedDesktop;
    if (paired == null) return;
    final connection = paired.snapshot.connection;
    final connectionKey = connection == null
        ? null
        : '${connection.deviceRef}:${connection.grantRef}';
    if (_nativeConnectionKey != connectionKey) {
      _nativeConnectionKey = connectionKey;
      _dshConnection?.close();
      _dshConnection = null;
      final subject = connection?.accountRef;
      final scope = connection == null
          ? null
          : '$subject|${connection.deviceRef}';
      if (_recentMessages?.scope != scope) {
        _recentMessages?.dispose();
        _recentMessages = scope == null ? null : MobileDshRecentMessages(scope);
        _recentNativeSessionIds.clear();
      }
      if (connection != null && _recentMessages != null) {
        final transport = MobileDshConnection(connection, _recentMessages!);
        _dshConnection = transport;
        unawaited(
          transport
              .prepare()
              .catchError((Object error) {
                debugPrint('OpenMuse Desktop prewarm: $error');
                throw error;
              })
              .then<void>((_) {}, onError: (Object _) {}),
        );
      }
      _desktopRenewalTimer?.cancel();
      if (connection != null) {
        final renewAt =
            connection.expiresAtMs - const Duration(minutes: 1).inMilliseconds;
        final delayMs = math.max(
          0,
          renewAt - DateTime.now().millisecondsSinceEpoch,
        );
        _desktopRenewalTimer = Timer(
          Duration(milliseconds: delayMs),
          () => unawaited(_restoreDesktopConnection(force: true)),
        );
      }
    }
    for (final device in paired.devices.where(
      (device) => device.kind == AccountDeviceKind.desktop,
    )) {
      controller.upsertDevice(
        WbDevice(
          id: 'paired.${device.deviceRef}',
          name: device.displayName,
          kind: WbDeviceKind.local,
          online: device.online,
        ),
      );
    }
    if (connection != null) {
      final matching = paired.devices.where(
        (device) => device.deviceRef == connection.deviceRef,
      );
      controller.upsertDevice(
        WbDevice(
          id: 'paired.${connection.deviceRef}',
          name: connection.deviceName,
          kind: WbDeviceKind.local,
          online:
              paired.directory == null ||
              (matching.isNotEmpty && matching.first.online),
        ),
      );
    }
    _rememberNativeSession();
    _syncAutomaticDesktop();
  }

  Object? _autoAttempt;
  DateTime? _autoRetryAfter;

  void _syncAutomaticDesktop() {
    final paired = widget.pairedDesktop;
    final directory = paired?.directory;
    final subject = widget.authentication?.snapshot.identity?.subject;
    if (!mounted ||
        subject == null ||
        subject != _selectionAccountReady ||
        controller.hasDeviceChoice ||
        _cloudAgent == null) {
      return;
    }
    if (paired == null || directory == null) {
      controller.selectDevice(kCloudDeviceId, automatic: true);
      return;
    }
    final connection = paired.snapshot.connection;
    final devices = automaticDesktops(
      paired.devices,
      relay: directory.client.cloudOrigin,
      connectedRef: connection?.accountRef == subject
          ? connection?.deviceRef
          : null,
    );
    if (devices.any(
      (d) =>
          controller.selectedDeviceId == 'paired.${d.deviceRef}' &&
          connection?.deviceRef == d.deviceRef &&
          connection?.accountRef == subject,
    )) {
      return;
    }
    // Only a successful grant and a loaded workspace can replace cloud chat.
    // An offline default falls back without moving or replaying a prompt.
    controller.selectDevice(kCloudDeviceId, automatic: true);
    if (devices.isEmpty) {
      _autoRetryAfter = null;
      return;
    }
    if (_autoAttempt != null ||
        !_appForeground ||
        paired.snapshot.connecting ||
        (_autoRetryAfter?.isAfter(DateTime.now()) ?? false)) {
      return;
    }
    final attempt = Object();
    _autoAttempt = attempt;
    unawaited(_connectAutomaticDesktop(paired, devices, subject, attempt));
  }

  Future<void> _connectAutomaticDesktop(
    PairedDesktopMobileController paired,
    List<AccountDevice> devices,
    String subject,
    Object attempt,
  ) async {
    bool current() =>
        mounted &&
        identical(_autoAttempt, attempt) &&
        identical(widget.pairedDesktop, paired) &&
        _selectionAccountReady == subject &&
        widget.authentication?.snapshot.identity?.subject == subject &&
        !controller.hasDeviceChoice &&
        _appForeground;
    bool available(AccountDevice device) => automaticDesktops(
      paired.devices,
      relay: paired.directory!.client.cloudOrigin,
    ).any((d) => d.deviceRef == device.deviceRef);
    try {
      for (final device in devices) {
        if (!current() ||
            _cloudAgent?.sending == true ||
            _cloudAgent?.running == true ||
            _composer.text.isNotEmpty ||
            controller.openTaskId != null) {
          return;
        }
        if (!available(device)) continue;
        try {
          if (!await paired.connectDevice(device) || !current()) continue;
          final connection = paired.snapshot.connection;
          if (connection == null ||
              connection.accountRef != subject ||
              connection.deviceRef != device.deviceRef ||
              !available(device)) {
            continue;
          }
          final id = 'paired.${device.deviceRef}';
          var loaded = false;
          await _publishDesktopCatalog(
            connection,
            id,
            onReady: () => loaded = true,
          );
          if (!current() ||
              paired.snapshot.connection?.grantRef != connection.grantRef ||
              _cloudAgent?.sending == true ||
              _cloudAgent?.running == true ||
              _composer.text.isNotEmpty ||
              controller.openTaskId != null) {
            return;
          }
          if (loaded &&
              available(device) &&
              controller
                  .workspacesFor(id)
                  .any((w) => w.id.startsWith('dsh.workspace.'))) {
            controller.selectDevice(id, automatic: true);
            return;
          }
        } on Object catch (error) {
          debugPrint('OpenMuse automatic Desktop: ${error.runtimeType}');
        }
      }
    } finally {
      if (identical(_autoAttempt, attempt)) {
        _autoAttempt = null;
        if (mounted &&
            !controller.hasDeviceChoice &&
            (controller.selectedDeviceId == kPendingDeviceId ||
                controller.selectedDeviceId == kCloudDeviceId)) {
          _autoRetryAfter = DateTime.now().add(const Duration(seconds: 15));
          controller.selectDevice(kCloudDeviceId, automatic: true);
        }
      }
    }
  }

  Future<void> _restoreDesktopConnection({
    String? deviceRef,
    bool force = false,
  }) {
    final paired = widget.pairedDesktop;
    if (paired == null ||
        paired.directory == null ||
        !mounted ||
        widget.authentication?.snapshot.isAuthenticated == false) {
      return Future<void>.value();
    }
    final connection = paired.snapshot.connection;
    final ref =
        deviceRef ??
        connection?.deviceRef ??
        (controller.selectedDeviceId.startsWith('paired.')
            ? controller.selectedDeviceId.substring('paired.'.length)
            : null);
    if (ref == null) return Future<void>.value();
    if (!force &&
        connection != null &&
        connection.deviceRef == ref &&
        connection.expiresAtMs >
            DateTime.now()
                .add(const Duration(minutes: 1))
                .millisecondsSinceEpoch) {
      return Future<void>.value();
    }
    final pending = _desktopRestoreTask;
    if (pending != null) {
      if (_desktopRestoreDeviceRef == ref) return pending;
      return pending.then(
        (_) => _restoreDesktopConnection(deviceRef: ref, force: force),
      );
    }
    _desktopRestoreDeviceRef = ref;
    return _desktopRestoreTask = _retryDesktopConnection(paired, ref)
        .whenComplete(() {
          _desktopRestoreTask = null;
          _desktopRestoreDeviceRef = null;
        });
  }

  PairedDesktopConnection? _selectedDesktopConnection() {
    final selectedId = controller.selectedDeviceId;
    final connection = widget.pairedDesktop?.snapshot.connection;
    if (connection == null ||
        selectedId != 'paired.${connection.deviceRef}' ||
        connection.expiresAtMs <=
            DateTime.now()
                .add(const Duration(minutes: 1))
                .millisecondsSinceEpoch) {
      return null;
    }
    return connection;
  }

  Future<void> _retryDesktopConnection(
    PairedDesktopMobileController paired,
    String deviceRef,
  ) async {
    final originalGrantRef = paired.snapshot.connection?.grantRef;
    var attempted = false;
    while (mounted &&
        _appForeground &&
        identical(widget.pairedDesktop, paired)) {
      if (widget.authentication?.snapshot.isAuthenticated == false ||
          controller.selectedDeviceId != 'paired.$deviceRef') {
        return;
      }
      final current = paired.snapshot.connection;
      if (attempted &&
          current?.deviceRef == deviceRef &&
          current?.grantRef != originalGrantRef &&
          paired.snapshot.failureMessage == null &&
          current!.expiresAtMs >
              DateTime.now()
                  .add(const Duration(minutes: 1))
                  .millisecondsSinceEpoch) {
        return;
      }
      try {
        await paired.directory?.reconcile();
        if (!mounted ||
            !_appForeground ||
            !identical(widget.pairedDesktop, paired)) {
          return;
        }
        final devices = paired.devices.where(
          (device) => device.deviceRef == deviceRef,
        );
        if (devices.isNotEmpty && devices.first.online) {
          attempted = true;
          final connected = await paired.connectDevice(
            devices.first,
            force: true,
          );
          if (!mounted || !identical(widget.pairedDesktop, paired)) return;
          final connection = paired.snapshot.connection;
          if (connected && connection != null) {
            unawaited(_publishDesktopCatalog(connection, 'paired.$deviceRef'));
            return;
          }
        }
      } on Object catch (error) {
        debugPrint('OpenMuse Desktop reconnect: $error');
      }
      await Future<void>.delayed(const Duration(seconds: 8));
    }
  }

  void _rememberNativeSession() {
    if (_nativeConnectionKey == null) return;
    final task = controller.openTask;
    if (task == null || !task.id.startsWith('dsh.session.')) return;
    final id = task.id.substring('dsh.session.'.length);
    _recentNativeSessionIds.remove(id);
    _recentNativeSessionIds.add(id);
    const maxRetainedSessions = 4;
    if (_recentNativeSessionIds.length > maxRetainedSessions) {
      _recentNativeSessionIds.removeAt(0);
    }
  }

  Future<void> _loadCloud() async {
    if (_cloudAgent != null) {
      await _cloudAgent!.load();
      return;
    }
    final catalog = widget.catalog;
    final signedIn = widget.authentication?.snapshot.isAuthenticated ?? false;
    if (catalog == null || !signedIn) return;
    try {
      final items = await catalog.listWorkspaces();
      if (!mounted) return;
      controller.replaceCloudWorkspaces([
        for (final item in items)
          if (item.placement == WorkspacePlacement.cloud)
            WbWorkspace(
              id: 'cloud.${item.workspaceRef}',
              name: item.title,
              deviceId: kCloudDeviceId,
            ),
      ]);
      _applySavedWorkspace();
    } on Object {
      // Cloud catalog is optional. Local computer and its workspaces stay usable.
    }
  }

  @override
  void dispose() {
    _clearInputs();
    _sharing?.invalidate();
    final notifications = _notifications;
    notifications?.clearScope(_notificationScope);
    if (notifications?.onOpenTasks == _notificationActivation) {
      notifications?.onOpenTasks = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    _dshConnection?.close();
    _recentMessages?.dispose();
    _desktopRenewalTimer?.cancel();
    _speechModels?.dispose();
    controller.removeListener(_syncDrawer);
    controller.removeListener(_syncPluginContexts);
    widget.authentication?.removeListener(_syncAccount);
    widget.pairedDesktop?.removeListener(_syncDevices);
    widget.pairedDesktop?.removeListener(_syncPluginContexts);
    _drawer.dispose();
    final speechSession = _speechSession;
    if (speechSession != null) {
      unawaited(_cancelSpeechOnDispose(speechSession));
    }
    unawaited(_speechEvents?.cancel());
    controller.beforeLeavingApps = null;
    _appsEditing.dispose();
    _managementReturn.dispose();
    controller.removeListener(_locationChanged);
    _cloudAgent?.removeListener(_syncCloudAgent);
    _cloudAgent?.dispose();
    _composer.dispose();
    _focus.dispose();
    _sessionHandle
      ..removeListener(_syncSession)
      ..dispose();
    super.dispose();
  }

  Future<void> _cancelSpeechOnDispose(SpeechSession session) async {
    try {
      await widget.speechRecognition?.cancel(session.ref);
    } on Object {
      // Plugin deactivation may have won the shutdown race.
    }
  }

  Future<void> _openLogin() async {
    final authentication = widget.authentication;
    if (authentication == null) {
      debugPrint('OpenMuse mobile: login aborted, authentication is null');
      return;
    }
    debugPrint(
      'OpenMuse mobile: pushing login route phase=${authentication.snapshot.phase.name}',
    );
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _MobileLoginRoute(
            authentication: authentication,
            cloudLabel: widget.cloudLabel,
          ),
        ),
      );
      debugPrint('OpenMuse mobile: login route popped');
    } catch (error, stackTrace) {
      debugPrint(
        'OpenMuse mobile: login route failed type=${error.runtimeType} error=$error\n$stackTrace',
      );
    }
  }

  bool get _hasDesktop {
    final paired = widget.pairedDesktop;
    return paired != null
        ? paired.devices.any((d) => d.kind == AccountDeviceKind.desktop) ||
              paired.snapshot.connection != null
        : controller.devices.any(
            (d) => d.id.startsWith('paired.') && d.id != kPendingDeviceId,
          );
  }

  Future<DiscoveryResult> _scanDesktop() async {
    if (widget.authentication?.snapshot.isAuthenticated != true) {
      return DiscoveryResult.signIn;
    }
    final directory = widget.pairedDesktop?.directory;
    if (directory == null) return DiscoveryResult.unavailable;
    if (!directory.snapshot.loading) await directory.refresh();
    if (!mounted ||
        directory != widget.pairedDesktop?.directory ||
        directory.snapshot.failureMessage != null ||
        directory.snapshot.loading) {
      return DiscoveryResult.unavailable;
    }
    return _hasDesktop ? DiscoveryResult.found : DiscoveryResult.empty;
  }

  Future<void> _chooseDevice() async {
    final localeStrings = stringsOf(context);

    final selection = await showTaskSheet<String>(
      context,
      (context) => ListenableBuilder(
        listenable: Listenable.merge([
          controller,
          widget.pairedDesktop,
          widget.pairedDesktop?.directory,
        ]),
        builder: (context, _) => !_hasDesktop
            ? DesktopDiscoverySheet(
                account: controller.signedIn
                    ? controller.accountName ?? 'OpenMuse'
                    : null,
                onGuide: controller.closeDrawer,
                onHelp: () => openDesktopSetupGuide(context),
                onAccount: () => Navigator.pop(context, 'account'),
                onCloud: () => Navigator.pop(context, kCloudDeviceId),
                onRetry: _scanDesktop,
              )
            : TaskDevicesSheet(
                selected: controller.selectedDeviceId,
                choices: [
                  if (widget.remoteAgentEndpoint != null)
                    TaskDeviceChoice(
                      id: kCloudDeviceId,
                      name: localeStrings.commonCloudName(),
                      cloud: true,
                    ),
                  if (widget.pairedDesktop != null)
                    for (final device in widget.pairedDesktop!.devices)
                      if (device.kind == AccountDeviceKind.desktop)
                        TaskDeviceChoice(
                          id: 'paired.${device.deviceRef}',
                          name: device.displayName,
                          online: device.online,
                        ),
                  if (widget.pairedDesktop == null)
                    for (final device in controller.devices)
                      if (device.id.startsWith('paired.') &&
                          device.id != kPendingDeviceId)
                        TaskDeviceChoice(
                          id: device.id,
                          name: device.name,
                          online: device.online,
                        ),
                ],
                onPick: (id) => Navigator.pop(context, id),
                onConnect: () => Navigator.pop(context, 'connect'),
              ),
      ),
    );
    if (selection == null || !mounted) return;
    final picked = selection;
    final forceReconnect =
        picked == controller.selectedDeviceId &&
        widget.pairedDesktop?.snapshot.connection == null;
    if (picked == 'account') {
      controller.closeDrawer();
      if (!controller.signedIn) {
        await _openLogin();
      } else {
        await controller.selectTab(WbTab.mine);
      }
      return;
    }
    if (picked == 'connect') {
      await _promptBindDesktop(reselect: true);
      return;
    }
    if (picked == kCloudDeviceId) {
      controller.closeDrawer();
      if (widget.authentication?.snapshot.isAuthenticated != true) {
        await _openLogin();
        if (!mounted ||
            widget.authentication?.snapshot.isAuthenticated != true) {
          return;
        }
        await _loadCloud();
      }
      if (widget.remoteAgentEndpoint == null && _cloudAgent == null) {
        _showCloudDeveloping();
        return;
      }
      controller.selectDevice(picked);
      await controller.selectTab(WbTab.tasks);
      return;
    }
    if (picked.startsWith('paired.')) {
      final ref = picked.substring('paired.'.length);
      final matches = widget.pairedDesktop?.devices.where(
        (item) => item.deviceRef == ref,
      );
      final device = matches == null || matches.isEmpty ? null : matches.first;
      if (device != null) {
        final previousConnection = widget.pairedDesktop?.snapshot.connection;
        final hasCatalog = controller
            .workspacesFor(picked)
            .any((workspace) => workspace.id.startsWith('dsh.workspace.'));
        final connected = await widget.pairedDesktop?.connectDevice(
          device,
          force: forceReconnect,
        );
        final connection = widget.pairedDesktop?.snapshot.connection;
        if (connected == true && connection != null && mounted) {
          controller.selectDevice(picked);
          unawaited(_rememberDesktop(connection.deviceRef));
          if (!hasCatalog ||
              previousConnection?.grantRef != connection.grantRef) {
            await _publishDesktopCatalog(connection, picked);
          }
          return;
        }
        final message = widget.pairedDesktop?.snapshot.failureMessage;
        if (mounted && message != null && message.isNotEmpty) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(message)));
        }
        return;
      }
    }
    controller.selectDevice(picked);
  }

  Future<void> _publishDesktopCatalog(
    PairedDesktopConnection connection,
    String deviceId, {
    VoidCallback? onReady,
  }) async {
    final localeStrings = stringsOf(context);

    final transport = _dshConnection;
    if (transport == null ||
        widget.pairedDesktop?.snapshot.connection?.grantRef !=
            connection.grantRef) {
      return;
    }
    final client = transport.client;
    try {
      await client.initialize();
      bool active() =>
          mounted &&
          identical(_dshConnection, transport) &&
          widget.pairedDesktop?.snapshot.connection?.grantRef ==
              connection.grantRef;
      final workspaces = await client.listWorkspaces();
      if (!active()) return;
      final spaces = [
        for (final workspace in workspaces)
          WbWorkspace(
            id: 'dsh.workspace.${workspace.workspaceId}',
            name: workspace.title,
            deviceId: deviceId,
          ),
      ];
      // Session history can be much slower than the workspace directory.
      controller.replacePairedCatalog(
        deviceId: deviceId,
        workspaces: spaces,
        sessions: controller.tasks
            .where(
              (task) =>
                  task.deviceId == deviceId &&
                  task.id.startsWith('dsh.session.') &&
                  spaces.any((space) => space.id == task.workspaceId),
            )
            .toList(),
      );
      _applySavedWorkspace();
      if (spaces.isNotEmpty) onReady?.call();
      final sessions = await client.listSessions();
      if (!active()) return;
      final byId = {for (final session in sessions) session.sessionId: session};
      controller.replacePairedCatalog(
        deviceId: deviceId,
        workspaces: spaces,
        sessions: [
          for (final workspace in workspaces)
            for (final sessionId in workspace.sessionIds)
              if (byId[sessionId] case final session?)
                WbTask(
                  id: 'dsh.session.$sessionId',
                  title:
                      session.title ??
                      (session.blank
                          ? (localeStrings.mobileNewConversationBcec2f30())
                          : (localeStrings
                                .mobilePreviousConversation196d79ba())),
                  workspaceId: 'dsh.workspace.${workspace.workspaceId}',
                  deviceId: deviceId,
                  status: session.running
                      ? WbTaskStatus.running
                      : WbTaskStatus.completed,
                  showInTaskList: true,
                  hasSentMessage: !session.blank,
                  updatedAt: session.updatedAt,
                  messages: const [],
                ),
        ],
      );
    } catch (error) {
      debugPrint('OpenMuse desktop catalog: ${error.runtimeType}');
    }
  }

  Future<void> _openDesktopSession(WbTask task) async {
    final connection = widget.pairedDesktop?.snapshot.connection;
    if (connection == null || !task.id.startsWith('dsh.session.')) return;
    setState(_cancelPendingPrompt);
    controller.openTaskById(task.id);
  }

  Future<void> _chooseWorkspace() async {
    final deviceId = controller.selectedDeviceId;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => WorkBuddyWorkspacePicker(
          workspaces: controller
              .workspacesFor(deviceId)
              .where((w) => w.id != 'ws.$deviceId.default')
              .toList(),
          selected: controller.selectedWorkspaceId,
        ),
      ),
    );
    if (!mounted || controller.selectedDeviceId != deviceId) return;
    if (picked != null && picked != controller.selectedWorkspaceId) {
      controller.selectWorkspace(picked);
    }
  }

  Future<void> _openRunSettings() async {
    final action = await showTaskSheet<VoidCallback>(
      context,
      (ctx) => ListenableBuilder(
        listenable: Listenable.merge([
          controller,
          _sessionHandle,
          widget.pairedDesktop,
        ]),
        builder: (ctx, _) {
          final s = stringsOf(ctx);
          final device = controller.selectedDevice;
          final workspace = controller.selectedWorkspace;
          final cloud =
              device.kind == WbDeviceKind.cloud ||
              (device.id == kPendingDeviceId && !_hasDesktop);
          final preset = _sessionHandle.snapshot?.permissionPreset;
          final agent = device.id == kCloudDeviceId ? _cloudAgent : null;
          return TaskRunSettingsSheet(
            sharingControl: _aiSharing.control(),
            onUsage: agent == null ? null : () => showCloudCredits(ctx, agent),
            cloud: cloud,
            deviceName: cloud ? s.commonCloudName() : device.name,
            workspaceName:
                workspace.deviceId != device.id ||
                    workspace.id == 'ws.${device.id}.default'
                ? s.mobileChooseWorkspaceShort()
                : workspace.name,
            showWorkspace: device.id != kPendingDeviceId && !cloud,
            permissionLabel:
                preset == null || preset.isEmpty || preset == 'default'
                ? s.mobilePermissionDefaultShort()
                : _permissionLabel(ctx, preset),
            onPermission: () =>
                Navigator.pop<VoidCallback>(ctx, _choosePermission),
            onDevice: () => Navigator.pop<VoidCallback>(ctx, _chooseDevice),
            onWorkspace: () =>
                Navigator.pop<VoidCallback>(ctx, _chooseWorkspace),
          );
        },
      ),
    );
    if (mounted) action?.call();
  }

  Future<void> _submit() async {
    if (!controller.tasksEnabled || _submitting) return;
    _submitting = true;
    try {
      await _submitOnce();
    } finally {
      _submitting = false;
      if (mounted) setState(() => _creatingPrompt = null);
    }
  }

  Future<bool> _sendToCloud(
    RemoteAgentController cloud,
    String text, [
    TurnBatch? inputs,
  ]) => !mounted || !controller.tasksEnabled
      ? Future.value(false)
      : cloud.send(
          text,
          inputs: inputs,
          approve: (recipient) async =>
              mounted &&
              controller.tasksEnabled &&
              identical(_cloudAgent, cloud) &&
              await approveRemoteAgentSend(
                context,
                recipient,
                budgetMicropoints: cloud.budgetMicropoints,
                tokenPricing: cloud.tokenPricing,
                noticeUrl: cloud.modelNotice,
                requestSharing: (price) => _aiSharing.request(
                  context,
                  recipient,
                  price: price,
                  buttonKey: 'remote-agent-consent',
                ),
              ) &&
              mounted &&
              controller.tasksEnabled,
        );

  void _editCloudMessage(String text) {
    final next = _composer.text;
    if (next == text || next.startsWith('$text\n')) {
      _focus.requestFocus();
      return;
    }
    _composer.value = TextEditingValue(
      text: next.isEmpty ? text : '$text\n$next',
      selection: TextSelection.collapsed(offset: text.length),
    );
    _focus.requestFocus();
  }

  Future<void> _submitOnce() async {
    final localeStrings = stringsOf(context);

    final raw = _composer.text.trim();
    final draft = _inputs;
    if ((raw.isEmpty && draft.isEmpty) ||
        draft.busy ||
        _pendingInputs != null) {
      return;
    }
    final text = raw.isEmpty
        ? attachmentPrompt(context, draft.items.length)
        : raw;
    final device = controller.selectedDeviceId,
        workspace = controller.selectedWorkspaceId;
    bool here() =>
        mounted &&
        controller.tasksEnabled &&
        controller.tab == WbTab.tasks &&
        controller.selectedDeviceId == device &&
        controller.selectedWorkspaceId == workspace &&
        identical(_inputDrafts[_currentDraftScope], draft);
    draft.device = device;
    if (!draft.isEmpty && device != kPendingDeviceId) {
      if (draft.pending?.unknown == true) {
        draft.checking();
        var accepted = false;
        try {
          accepted = await draft.pending!.reconcile();
        } catch (_) {
          /* Keep draft locked until acknowledged. */
        }
        if (here() && accepted && _composer.text.trim() == raw) {
          _composer.clear();
        }
        if (accepted && device == kCloudDeviceId) {
          draft.messageKey = _cloudAgent?.inputMessageKey(draft.pending!.id);
        }
        draft.finish(
          sent: accepted,
          history: _sent,
          failure: accepted ? null : const InputFailure('unknown'),
        );

        return;
      }
    }
    if (controller.selectedDeviceId == kPendingDeviceId) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text((localeStrings.mobileConnectToDesktopFirstF10d2933())),
          action: SnackBarAction(
            label: localeStrings.commonDesktopSetupGuide(),
            onPressed: () => unawaited(openDesktopSetupGuide(context)),
          ),
        ),
      );
      return;
    }
    if (controller.selectedDeviceId == kCloudDeviceId) {
      final cloud = _cloudAgent;
      if (cloud == null) {
        _showCloudDeveloping();
        return;
      }
      if (!draft.isEmpty) {
        if (!cloud.canCompose || cloud.sending || cloud.running || !here()) {
          return;
        }
        final batch = draft.freeze(here);
        _focus.unfocus();
        try {
          final sent = await _sendToCloud(cloud, text, batch);
          if (here() && sent && _composer.text.trim() == raw) _composer.clear();
          draft.session = cloud.selectedTask;
          draft.messageKey = cloud.inputMessageKey(batch.id);
          draft.finish(sent: sent, history: _sent);
        } catch (error) {
          draft.finish(sent: false, failure: error);
          draft.session = cloud.selectedTask;
          draft.messageKey = cloud.inputMessageKey(batch.id);
        }
        return;
      }
      if (!cloud.canCompose || cloud.sending || cloud.running || text.isEmpty) {
        return;
      }
      final view = cloud.viewGeneration;
      _locationDrafts.remove(_currentDraftScope);
      _composer.clear();
      _focus.unfocus();
      final sent = await _sendToCloud(cloud, text);
      // Only a cancelled approval needs its original draft back. An inline
      // failure owns its message, including the explicit edit action.
      if (!sent &&
          mounted &&
          identical(cloud, _cloudAgent) &&
          controller.selectedDeviceId == kCloudDeviceId &&
          cloud.viewGeneration == view &&
          !cloud.hasInlineFailure) {
        _editCloudMessage(text);
      }
      return;
    }
    var connection = _selectedDesktopConnection();
    if (connection == null &&
        controller.selectedDeviceId.startsWith('paired.')) {
      final deviceRef = controller.selectedDeviceId.substring('paired.'.length);
      try {
        await _restoreDesktopConnection(
          deviceRef: deviceRef,
          force: true,
        ).timeout(const Duration(seconds: 12));
      } on TimeoutException {
        // The retry continues in the background; the draft stays in the composer.
      }
      if (!mounted) return;
      connection = _selectedDesktopConnection();
      if (connection == null) {
        final failure = widget.pairedDesktop?.snapshot.failureMessage;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              failure == null || failure.isEmpty
                  ? (localeStrings
                        .mobileConnectingToDesktopYourMessageHasBee706b5e0c())
                  : (localeStrings.mobileDesktopIsDisconnected2ddace9d(
                      value1: failure,
                    )),
            ),
          ),
        );
        return;
      }
    }
    if (connection != null) {
      final targetDeviceRef = connection.deviceRef;
      final prompt = text;
      if (!here()) return;
      final task = controller.openTask;
      if (task != null && task.id.startsWith('dsh.session.')) {
        if (!_sessionHandle.ready) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                (localeStrings
                    .mobileConnectingToTheDesktopSessionWaitBef8b792e99()),
              ),
            ),
          );
          return;
        }
        if (!draft.isEmpty) {
          final grant = connection.grantRef;
          final batch = draft.freeze(
            () => here() && _selectedDesktopConnection()?.grantRef == grant,
            sessionId: task.id.substring("dsh.session.".length),
          );
          _focus.unfocus();
          try {
            if (!here()) return;
            await _sessionHandle.send(prompt, inputs: batch);
            if (here() && _composer.text.trim() == raw) _composer.clear();
            draft.finish(sent: true, history: _sent);
          } catch (error) {
            draft.finish(
              sent: false,
              failure: error is DshSendDeclined ? null : error,
            );
          }
          return;
        }
        _composer.clear();
        _focus.unfocus();
        try {
          if (!here()) return;
          await _sessionHandle.send(prompt);
        } on DshSendDeclined {
          if (mounted && _composer.text.isEmpty) _composer.text = text;
        } on Object catch (error) {
          if (mounted) {
            _composer.text = text;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  (localeStrings.mobileUnableToSendF0d76162(value1: error)),
                ),
              ),
            );
          }
          unawaited(
            _restoreDesktopConnection(deviceRef: targetDeviceRef, force: true),
          );
        }
        return;
      }
      if (!controller.selectedWorkspace.id.startsWith('dsh.workspace.')) {
        await _publishDesktopCatalog(
          connection,
          'paired.${connection.deviceRef}',
        );
        if (!mounted) return;
      }
      final workspaceId = controller.selectedWorkspace.id;
      if (!workspaceId.startsWith('dsh.workspace.')) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              (localeStrings.mobileChooseADesktopWorkspaceFirst11a8134f()),
            ),
          ),
        );
        return;
      }
      if (!here()) return;
      final sourceScope = _currentDraftScope;
      if (draft.isEmpty) {
        setState(() => _creatingPrompt = text);
        _composer.clear();
      }
      _focus.unfocus();
      final sessionConnection = connection;
      final transport = _dshConnection;
      if (transport == null) {
        _composer.text = text;
        return;
      }
      if (!draft.isEmpty) {
        final grant = sessionConnection.grantRef;
        draft.freeze(
          () => here() && _selectedDesktopConnection()?.grantRef == grant,
        );
      }
      final client = transport.client;
      try {
        await client.initialize();
        if (!mounted || !controller.tasksEnabled) return;
        final created = await client.createSession(
          workspaceId: workspaceId.substring('dsh.workspace.'.length),
        );
        if (!mounted) return;
        if (controller.selectedDeviceId != 'paired.$targetDeviceRef' ||
            controller.selectedWorkspaceId != workspaceId) {
          if (draft.isEmpty) _composer.text = text;
          return;
        }
        if (!draft.isEmpty && !here()) {
          _locationDrafts[sourceScope] = raw;
          return;
        }
        controller.acceptCreatedPairedSession(
          WbTask(
            id: 'dsh.session.${created.sessionId}',
            title: localeStrings.mobileNewConversationBcec2f30(),
            workspaceId: workspaceId,
            deviceId: 'paired.$targetDeviceRef',
            status: WbTaskStatus.completed,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
            messages: const [],
          ),
        );
        setState(() {
          _creatingPrompt = null;
          _pendingSessionId = created.sessionId;
          _pendingPrompt = prompt;
          _pendingOriginalText = text;
        });
        controller.openTaskById('dsh.session.${created.sessionId}');
        if (!draft.isEmpty) {
          _moveInputs(sourceScope);
          draft.session = created.sessionId;
          _pendingOriginalText = raw;
          _pendingInputs = draft;
          _locationDrafts.remove(sourceScope);
          _composer.text = raw;
        }
        unawaited(
          _publishDesktopCatalog(sessionConnection, 'paired.$targetDeviceRef'),
        );
      } on Object catch (error) {
        if (!draft.isEmpty) {
          draft.finish(sent: false, failure: error);
        } else if (mounted) {
          _composer.text = text;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                (localeStrings.mobileUnableToCreateADesktopSession370dc1c1(
                  value1: error,
                )),
              ),
            ),
          );
        }
      } finally {
        if (draft.busy && !identical(draft, _pendingInputs)) {
          draft.finish(sent: false);
        }
      }
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          (localeStrings.mobileConnectToAnOnlineDesktopFromTheDeviB83a25f3()),
        ),
      ),
    );
  }

  Future<void> _startVoice({SpeechAudioSource? source}) async {
    final localeStrings = stringsOf(context);

    final speech = widget.speechRecognition;
    if (speech == null || _speechOpening || _speechSession != null) return;
    if (_speechModels?.busy == true) {
      await _openSpeechModels();
      return;
    }
    if (source is! SpeechFileSource) {
      if (_checkingMicrophone || !_appForeground) return;
      _checkingMicrophone = true;
      final attempt = ++_voiceAttempt;
      bool current() => mounted && _appForeground && _voiceAttempt == attempt;
      try {
        final probe = await speech.probe();
        if (!current()) return;
        if (probe.localEngine == SpeechEngineAvailability.needsModel) {
          await _offerSpeechModel();
          return;
        }
        if (probe.permission != SpeechPermissionState.granted) {
          if (!await _confirmMicrophoneUse() || !mounted || !_appForeground) {
            return;
          }
          // Permission dialogs interrupt the original hold. Never start
          // capture until a new gesture after permission has been granted.
          final result = await speech.probe(requestPermission: true);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  result.permission == SpeechPermissionState.granted
                      ? localeStrings.mobileMicrophoneReady()
                      : localeStrings.mobileMicrophoneDisabled(),
                ),
              ),
            );
          }
          return;
        }
      } on Object {
        if (mounted) {
          _showSpeechFailure(
            localeStrings.mobileUnableToStartDictationTryAgainLater01330b7f(),
          );
        }
        return;
      } finally {
        _checkingMicrophone = false;
      }
    }

    final selection = _composer.selection;
    final textLength = _composer.text.length;
    final rawStart = selection.isValid ? selection.start : textLength;
    final rawEnd = selection.isValid ? selection.end : textLength;
    _speechDraft = SpeechDraftBuffer.begin(
      text: _composer.text,
      selectionStart: rawStart.clamp(0, textLength),
      selectionEnd: rawEnd.clamp(0, textLength),
    );
    _speechOpening = true;
    _stopSpeechWhenOpened = false;
    _cancelSpeechWhenOpened = false;
    _cancelVoiceOnRelease = false;
    _voiceReleased = false;
    setState(() => _holdingVoice = true);

    try {
      final session = await speech.open(
        SpeechStartRequest(
          requestId:
              'mobile-${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}',
          source: source ?? const SpeechMicrophoneSource(),
          context: const SpeechContext(localeHints: ['zh-CN', 'en-US']),
        ),
      );
      if (!mounted) {
        await speech.cancel(session.ref);
        return;
      }
      _speechSession = session;
      _speechEvents = session.events.listen(_onSpeechEvent);
      if (_cancelSpeechWhenOpened) {
        await speech.cancel(session.ref);
        if (_speechSession == session) _restoreSpeechDraft();
      } else if (_stopSpeechWhenOpened) {
        await speech.stop(session.ref);
      }
    } on SpeechException catch (error) {
      _restoreSpeechDraft();
      if (error.code == 'model_missing') {
        await _offerSpeechModel();
      } else {
        _showSpeechFailure(error.safeMessage);
      }
    } on Object {
      _restoreSpeechDraft();
      _showSpeechFailure(
        (localeStrings.mobileUnableToStartDictationTryAgainLater01330b7f()),
      );
    } finally {
      _speechOpening = false;
    }
  }

  Future<void> _openSpeechModels() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => MobileSpeechModelsPage(manager: _speechModels),
    ),
  );

  Future<void> _offerSpeechModel() async {
    final s = stringsOf(context);
    final install = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                s.mobileModels(),
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                s.mobileModelInstallPrompt(),
                style: const TextStyle(height: 1.5),
              ),
              const SizedBox(height: 8),
              Text(
                s.mobileModelDescription(),
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('wb-install-speech-model'),
                  onPressed: _speechModels == null
                      ? null
                      : () => Navigator.pop(context, true),
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: Text(s.mobileInstallModel()),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (install == true && mounted) {
      unawaited(_speechModels!.install());
      await _openSpeechModels();
    }
  }

  Future<bool> _confirmMicrophoneUse() async {
    final localeStrings = stringsOf(context);

    final proceed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('wb-microphone-purpose'),
        title: Text((localeStrings.mobileMicrophoneAccess86ee6902())),
        content: Text(
          (localeStrings.mobileOpenmuseUsesTheMicrophoneToTurnSpeec80d628f6()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text((localeStrings.mobileNotNow5c258359())),
          ),
          TextButton(
            key: const ValueKey('wb-microphone-continue'),
            onPressed: () => Navigator.pop(context, true),
            child: Text((localeStrings.mobileContinueDcd5e1f3())),
          ),
        ],
      ),
    );
    return proceed ?? false;
  }

  Future<void> _stopVoice() async {
    _voiceAttempt++;
    final localeStrings = stringsOf(context);

    if (_cancelVoiceOnRelease) {
      await _cancelVoice();
      return;
    }
    if (mounted && _holdingVoice) setState(() => _voiceReleased = true);
    _stopSpeechWhenOpened = true;
    final speech = widget.speechRecognition;
    final session = _speechSession;
    if (speech == null || session == null) return;
    try {
      await speech.stop(session.ref);
    } on SpeechException catch (error) {
      _restoreSpeechDraft();
      _showSpeechFailure(error.safeMessage);
    } on Object {
      _restoreSpeechDraft();
      _showSpeechFailure(
        (localeStrings.mobileUnableToFinishDictationTryAgainLaterF198d1db()),
      );
    }
  }

  Future<void> _cancelVoice() async {
    _voiceAttempt++;
    final localeStrings = stringsOf(context);

    _cancelSpeechWhenOpened = true;
    final speech = widget.speechRecognition;
    final session = _speechSession;
    if (speech == null || session == null) return;
    try {
      await speech.cancel(session.ref);
      if (_speechSession == session) _restoreSpeechDraft();
    } on Object {
      _restoreSpeechDraft();
      _showSpeechFailure(
        (localeStrings.mobileUnableToCancelDictationTryAgainLater0bdbf4b0()),
      );
    }
  }

  void _updateVoiceGesture(LongPressMoveUpdateDetails details) {
    final cancel = details.offsetFromOrigin.dy < -72;
    if (cancel != _cancelVoiceOnRelease && mounted) {
      setState(() => _cancelVoiceOnRelease = cancel);
    }
  }

  void _toggleInputMode() {
    if (_holdingVoice || _speechOpening) return;
    final nextVoiceMode = !_voiceMode;
    if (nextVoiceMode) {
      _focus.unfocus();
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
    }
    setState(() => _voiceMode = nextVoiceMode);
    if (!nextVoiceMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  void _onSpeechEvent(SpeechEvent event) {
    if (!mounted || event.session != _speechSession?.ref) return;
    switch (event.kind) {
      case SpeechEventKind.partial:
        _applySpeechSnapshot(_speechDraft?.applyPartial(event.text ?? ''));
      case SpeechEventKind.finalResult:
        final result = event.text?.trim() ?? '';
        if (result.isEmpty) {
          _restoreSpeechDraft();
          _showSpeechFailure(
            (stringsOf(context).mobileNoSpeechWasRecognizedTryAgain8a4b2ce5()),
          );
          break;
        }
        _applySpeechSnapshot(_speechDraft?.applyFinal(result));
        if (widget.debugSpeechSource != null) {
          debugPrint('OPENMUSE_ASR_E2E_FINAL=$result');
        }
        _finishSpeech(revealText: true);
      case SpeechEventKind.error:
        _restoreSpeechDraft();
        _showSpeechFailure(
          event.safeMessage ??
              (stringsOf(
                context,
              ).mobileSpeechRecognitionFailedTryAgain965b77bb()),
        );
      case SpeechEventKind.state:
        if (event.phase == SpeechSessionPhase.cancelled) {
          _restoreSpeechDraft();
        }
    }
  }

  void _applySpeechSnapshot(SpeechDraftSnapshot? snapshot) {
    if (snapshot == null) return;
    _composer.value = TextEditingValue(
      text: snapshot.text,
      selection: TextSelection(
        baseOffset: snapshot.selectionStart,
        extentOffset: snapshot.selectionEnd,
      ),
    );
  }

  void _restoreSpeechDraft() {
    _applySpeechSnapshot(_speechDraft?.cancel());
    _finishSpeech();
  }

  void _finishSpeech({bool revealText = false}) {
    unawaited(_speechEvents?.cancel());
    _speechEvents = null;
    _speechSession = null;
    _speechDraft = null;
    _stopSpeechWhenOpened = false;
    _cancelSpeechWhenOpened = false;
    _cancelVoiceOnRelease = false;
    if (mounted) {
      setState(() {
        _holdingVoice = false;
        _voiceReleased = false;
        if (revealText) _voiceMode = false;
      });
    }
  }

  void _showSpeechFailure(String message) {
    debugPrint('OPENMUSE_ASR_E2E_ERROR=$message');
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _choosePermission() async {
    final localeStrings = stringsOf(context);

    final options = _sessionHandle.options?.permissions ?? const [];
    if (options.isEmpty) {
      _showSessionControlUnavailable(
        (localeStrings.mobileOpenADesktopSessionBeforeChangingWorC6752606()),
      );
      return;
    }
    final current = _sessionHandle.snapshot?.permissionPreset;
    final picked = await showModalBottomSheet<DshNativePermissionOption>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => _ChoiceSheet(
        title: (localeStrings.mobileWorkspacePermissionsEb2b5fb3()),
        children: [
          for (final option in options)
            ListTile(
              key: ValueKey('wb-permission-${option.value}'),
              leading: Icon(
                option.value == 'danger-full-access'
                    ? Icons.warning_amber_rounded
                    : Icons.admin_panel_settings_outlined,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              title: Text(
                _permissionLabel(context, option.value),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              subtitle: option.description == null
                  ? null
                  : Text(option.description!, style: wbSub),
              trailing: current == option.value
                  ? WbIcon(WbGlyph.check, size: 18)
                  : null,
              onTap: () => Navigator.pop(context, option),
            ),
        ],
      ),
    );
    if (picked == null || picked.value == current) return;
    if (!mounted) return;
    if (picked.value == 'danger-full-access' || picked.value == 'auto') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
          title: Text(
            picked.value == 'auto'
                ? (localeStrings.mobileEnableAutomaticApproval424e38bb())
                : (localeStrings.mobileEnableFullAccess91562a40()),
            style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
          ),
          content: Text(
            picked.description ??
                (localeStrings
                    .mobileThisExpandsTheToolsAndFileOperations6adfe213()),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text((localeStrings.mobileCancelCda6010b())),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text((localeStrings.mobileConfirm7f18937e())),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    try {
      await _sessionHandle.selectPermission(picked.value);
    } on Object catch (error) {
      _showSessionControlUnavailable(
        (localeStrings.mobileUnableToChangePermissionsD8c46f1a(value1: error)),
      );
    }
  }

  Future<void> _chooseModel() async {
    final localeStrings = stringsOf(context);

    final options = _sessionHandle.options?.models ?? const [];
    if (options.isEmpty) {
      _showSessionControlUnavailable(
        (localeStrings.mobileDesktopDidNotReturnAnAvailableModel5472c170()),
      );
      return;
    }
    final snapshot = _sessionHandle.snapshot;
    final picked = await showDialog<DshNativeModelOption>(
      context: context,
      builder: (context) => WorkBuddyModelPicker(
        models: options,
        provider: snapshot?.provider,
        model: snapshot?.model,
      ),
    );
    if (picked == null) return;
    if (!mounted) return;
    String? effort;
    if (picked.efforts.isNotEmpty) {
      effort = await showModalBottomSheet<String>(
        context: context,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (context) => _ChoiceSheet(
          title: (localeStrings.mobileReasoningEffort73c10416()),
          children: [
            for (final value in picked.efforts)
              ListTile(
                key: ValueKey('wb-effort-${value.id}'),
                title: Text(
                  value.name,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                subtitle: value.description == null
                    ? null
                    : Text(value.description!, style: wbSub),
                trailing: snapshot?.reasoningEffort == value.id
                    ? WbIcon(WbGlyph.check, size: 18)
                    : null,
                onTap: () => Navigator.pop(context, value.id),
              ),
          ],
        ),
      );
      if (effort == null) return;
    }
    try {
      await _sessionHandle.selectModel(picked, effort: effort);
    } on Object catch (error) {
      _showSessionControlUnavailable(
        (localeStrings.mobileUnableToSwitchModels602eabea(value1: error)),
      );
    }
  }

  Future<void> _showAttachmentActions() async {
    final draft = _inputs, home = _workspaceHome;
    try {
      await selectInputs(
        context,
        draft,
        widget.resources?.controller,
        home is OpenMuseCloudWorkspacePlugin ? home.controller : null,
      );
    } catch (error) {
      if (mounted) showSelectionFailure(context);
    }
  }

  Future<void> _pasteResource() async {
    final c = widget.resources?.controller;
    if (c == null) return;
    final draft = _inputs, temporary = ResourceConversationDraft(c);
    try {
      await temporary.paste();
      draft.add([await DraftInput.resource(c, temporary.items.single.record)]);
    } catch (error) {
      if (mounted) showSelectionFailure(context);
    } finally {
      temporary.dispose();
    }
  }

  void _showSessionControlUnavailable(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openMobileMarket({bool initialMine = false}) async {
    if (RuntimeConfigScope.maybeOf(
          context,
        )?.isEnabled(AppFeature.pluginMarket) ==
        false) {
      return;
    }
    final registered = widget.pluginRegistry?.plugin(
      'com.openmuse.mobile-plugin-market',
    );
    final market = widget.pluginRegistry == null
        ? widget.mobileMarketPlugin
        : registered is OpenMuseMobilePluginMarket
        ? registered
        : null;
    if (market == null) return;
    controller.closeDrawer();
    final connection = widget.pairedDesktop?.snapshot.connection;
    final desktop = connection == null
        ? null
        : PairedDesktopMarketClient(
            origin: Uri.parse(connection.session.origin),
            grantRef: connection.grantRef,
            expiresAtMs: connection.expiresAtMs,
          );
    Widget inventory(VoidCallback? onDiscover) => market.buildMarketPage(
      desktop: desktop,
      mode: initialMine
          ? MobileMarketMode.installed
          : MobileMarketMode.discover,
      onDiscover: controller.appsTabEnabled ? onDiscover : null,
      pluginRegistry: widget.pluginRegistry,
      onOpenBuiltIn: _openBuiltInPlugin,
    );
    if (initialMine) {
      await Navigator.of(context).push<void>(
        InstalledPluginsRoute(
          buddy: controller,
          returnToInventory: _managementReturn,
          inventory: (onDiscover) => inventory(onDiscover),
        ),
      );
    } else {
      await controller.selectAppsSection(AppsSection.discover);
    }
  }

  void _openBuiltInPlugin(OpenMusePlugin plugin) {
    if (plugin is! OpenMuseMobileWorkbenchContributor) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ResourceLinkRouting.capture(
          context,
          MobilePluginDetailPage(
            plugin: plugin,
            contribution: plugin as OpenMuseMobileWorkbenchContributor,
          ),
        ),
      ),
    );
  }

  Future<void> _connectCloudWorkspace(String ref) async {
    final cloud = _cloudAgent;
    if (cloud == null) return;
    bool hasWorkspace() => cloud.workspaces.any((item) => item.id == ref);
    if (cloud.loading || !hasWorkspace()) await cloud.load();
    if (!mounted || cloud != _cloudAgent) return;
    if (!hasWorkspace()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            cloud.availabilityMessage(stringsOf(context)) ??
                stringsOf(context).commonCloudNoWritableWorkspace(),
          ),
        ),
      );
      return;
    }
    controller.selectWorkspace('cloud.$ref');
    await controller.selectTab(WbTab.tasks);
  }

  void _openRemoteAgent() {
    controller.selectDevice(kCloudDeviceId);
    unawaited(controller.selectTab(WbTab.tasks));
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    // The resizing Scaffold consumes the bottom inset before building its body.
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    final drawerWidth = width * 0.84;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: Theme.of(context).brightness == Brightness.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        resizeToAvoidBottomInset: true,
        body: AnimatedBuilder(
          animation: _drawer,
          builder: (context, _) {
            final shift = drawerWidth * _drawer.value;
            return Stack(
              children: [
                Transform.translate(
                  offset: Offset(shift, 0),
                  child: _MainColumn(
                    keyboardVisible: keyboardVisible,
                    controller: controller,
                    cloudAgent: _cloudAgent,
                    pairedDesktop: widget.pairedDesktop,
                    mobileMarket: widget.mobileMarketPlugin,
                    pluginRegistry: widget.pluginRegistry,
                    onOpenBuiltIn: _openBuiltInPlugin,
                    onOpenRemoteAgent: widget.remoteAgentEndpoint == null
                        ? null
                        : _openRemoteAgent,
                    homePage: CloudTaskRouting(
                      connect: _cloudAgent == null
                          ? null
                          : _connectCloudWorkspace,
                      child: ListenableBuilder(
                        listenable: Listenable.merge([widget.pluginRegistry]),
                        builder: (context, _) => widget.resources == null
                            ? ResourceCenterPlaceholder(
                                error: widget.resourceFailure,
                                onRetry: widget.onRetryResources,
                              )
                            : ResourceCenterView(
                                controller: widget.resources!.controller,
                                onConnectRemote: () =>
                                    _promptBindDesktop(reselect: true),
                                sharedBuilder: (context, refresh) =>
                                    _workspaceHome?.buildWorkspaceHome(
                                      context,
                                      onSignIn: _openLogin,
                                      refresh: refresh,
                                    ) ??
                                    Center(
                                      child: Text(
                                        stringsOf(
                                          context,
                                        ).resourcecenterSharedUnavailable(),
                                      ),
                                    ),
                                headerActions: [
                                  if (widget.pluginRegistry
                                      case final registry?)
                                    for (final descriptor
                                        in registry.descriptors)
                                      if (registry.stateOf(descriptor.id) ==
                                          OpenMusePluginState.active)
                                        if (registry.plugin(descriptor.id)
                                            case final OpenMuseWorkspaceActionsContributor
                                                contributor)
                                          if (contributor
                                              is! OpenMuseWorkspaceHomeContributor)
                                            ...contributor
                                                .buildWorkspaceActions(context),
                                ],
                                onAddToConversation: !controller.tasksEnabled
                                    ? null
                                    : (record) async {
                                        try {
                                          final draft = _inputs;
                                          draft.add([
                                            await DraftInput.resource(
                                              widget.resources!.controller,
                                              record,
                                            ),
                                          ]);
                                          if (!context.mounted) return;
                                          controller.selectTab(WbTab.tasks);
                                        } on Object catch (error) {
                                          if (context.mounted) {
                                            showResourceError(context, error);
                                          }
                                        }
                                      },
                              ),
                      ),
                    ),
                    resourceDraft: _inputs,
                    onPasteResource: _pasteResource,
                    workbenchKey: _workbenchKey,
                    appsEditing: _appsEditing,
                    managementReturn: _managementReturn,
                    workbenchPage: widget.pluginRegistry == null
                        ? Center(
                            child: Text(
                              (stringsOf(
                                context,
                              ).mobileTheWorkbenchIsUnavailable9160d296()),
                            ),
                          )
                        : MobileWorkbenchPage(
                            key: _workbenchKey,
                            embedded: true,
                            onEditingChanged: (value) =>
                                _appsEditing.value = value,
                            registry: widget.pluginRegistry!,
                            values:
                                widget.deviceSelectionStore ??
                                const FlutterSecureValueStore(),
                            subject:
                                widget
                                    .authentication
                                    ?.snapshot
                                    .identity
                                    ?.subject ??
                                'local',
                            scope:
                                '${controller.selectedDeviceId}.'
                                '${controller.selectedWorkspaceId}',
                            onDiscover: () => controller.selectAppsSection(
                              AppsSection.discover,
                            ),
                            onManagePlugins: () =>
                                unawaited(_openMobileMarket(initialMine: true)),
                          ),
                    minePage: MobileMyPage(
                      configGate: widget.configGate,
                      creditRow: widget.remoteAgentEndpoint == null
                          ? null
                          : ListenableBuilder(
                              listenable: controller,
                              builder: (context, _) => CloudCreditRow(
                                key: ValueKey((
                                  widget.remoteAgentEndpoint!.origin,
                                  widget
                                      .authentication
                                      ?.snapshot
                                      .identity
                                      ?.subject,
                                )),
                                endpoint: widget.remoteAgentEndpoint!,
                                active: controller.tab == WbTab.mine,
                              ),
                            ),
                      onNotifications: _notifications == null
                          ? null
                          : () => Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) => TaskNotificationsSettings(
                                  notifications: _notifications!,
                                ),
                              ),
                            ),
                      themeMode: widget.themeMode,
                      onThemeMode: widget.onThemeMode ?? (_) {},
                      workspaces: controller.workspacesFor(
                        controller.selectedDeviceId,
                      ),
                      deviceName: controller.selectedDevice.name,
                      authentication: widget.authentication,
                      onSignIn: () => unawaited(_openLogin()),
                      onSignOut: widget.onSignOut == null
                          ? null
                          : () => unawaited(widget.onSignOut!()),
                      onDeleteAccount: widget.onDeleteAccount,
                      registryProviders:
                          widget.mobileMarketPlugin?.registryProviders,
                      speechModels: _speechModels,
                      onDevices: () => unawaited(_chooseDevice()),
                      onPlugins: () =>
                          unawaited(_openMobileMarket(initialMine: true)),
                    ),
                    composer: _composer,
                    focus: _focus,
                    voiceMode: _voiceMode,
                    holdingVoice: _holdingVoice,
                    voiceReleased: _voiceReleased,
                    cancellingVoice: _cancelVoiceOnRelease,
                    onMenu: controller.toggleDrawer,
                    onRunSettings: _openRunSettings,
                    onReconnect: () {
                      final selectedId = controller.selectedDeviceId;
                      if (!selectedId.startsWith('paired.')) return;
                      unawaited(
                        _restoreDesktopConnection(
                          deviceRef: selectedId.substring('paired.'.length),
                          force: true,
                        ),
                      );
                    },
                    onSubmit: _submit,
                    onInputModeToggle: _toggleInputMode,
                    onVoiceDown: () => unawaited(_startVoice()),
                    onVoiceUp: () => unawaited(_stopVoice()),
                    onVoiceMove: _updateVoiceGesture,
                    onNewTask: () async {
                      setState(_cancelPendingPrompt);
                      controller.startNewTask();
                      if (mounted) _focus.requestFocus();
                    },
                    conversationBuilder: () {
                      final conversation = _nativeConversation();
                      return conversation == null
                          ? null
                          : _sent.wrap(
                              conversation,
                              AttachmentViews(widget.pluginRegistry),
                              device: controller.selectedDeviceId,
                              resources: widget.resources?.controller,
                            );
                    },
                    pendingPrompt: _creatingPrompt,
                    sessionHandle: _sessionHandle,
                    onPermission: _choosePermission,
                    onModel: _chooseModel,
                    onAttachment: _showAttachmentActions,
                  ),
                ),
                if (controller.tasksEnabled && _drawer.value > 0)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: drawerWidth,
                    child: _DrawerPanel(
                      controller: controller,
                      onNewTask: () async {
                        controller.startNewTask();
                        if (mounted) _focus.requestFocus();
                      },
                      onDevice: _chooseDevice,
                      onOpenSession: _openDesktopSession,
                    ),
                  ),
                if (controller.tasksEnabled && _drawer.value > 0.95)
                  Positioned(
                    left: drawerWidth,
                    right: 0,
                    top: 0,
                    bottom: 0,
                    child: GestureDetector(
                      key: const ValueKey('wb-drawer-scrim'),
                      behavior: HitTestBehavior.opaque,
                      onTap: controller.closeDrawer,
                    ),
                  ),
                if (widget.pairedDesktop?.snapshot.connection
                    case final connection?)
                  if (controller.selectedDeviceId ==
                      'paired.${connection.deviceRef}')
                    PairedPluginInteractionLayer(connection: connection),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget? _nativeConversation() {
    if (!controller.tasksEnabled) return null;
    if (controller.selectedDeviceId == kCloudDeviceId && _cloudAgent != null) {
      return TaskFilePreview(
        resources: widget.resources,
        agent: _cloudAgent!,
        onEdit: _editCloudMessage,
        onRetry: (text) => _sendToCloud(_cloudAgent!, text),
      );
    }
    final connection = widget.pairedDesktop?.snapshot.connection;
    if (connection == null) return null;
    final tasksBySessionId = {
      for (final task in controller.tasks)
        if (task.id.startsWith('dsh.session.') &&
            task.deviceId == 'paired.${connection.deviceRef}')
          task.id.substring('dsh.session.'.length): task,
    };
    final cached = _recentNativeSessionIds
        .where(tasksBySessionId.containsKey)
        .toList(growable: false);
    if (cached.isEmpty) return null;
    final selectedTask = controller.openTask;
    final selectedId =
        selectedTask != null &&
            selectedTask.deviceId == 'paired.${connection.deviceRef}' &&
            selectedTask.id.startsWith('dsh.session.')
        ? selectedTask.id.substring('dsh.session.'.length)
        : null;
    final index = cached.indexOf(selectedId ?? '');
    final workspaceNames = {
      for (final workspace in controller.workspaces)
        workspace.id: workspace.name,
    };
    return IndexedStack(
      index: index < 0 ? 0 : index,
      children: [
        for (final sessionId in cached)
          NativeDshPage(
            sharing: _aiSharing,
            key: ValueKey(
              'wb-native-session-${connection.grantRef}-$sessionId',
            ),
            session: connection.session,
            connection: _dshConnection,
            knownSession: DshNativeSessionSummary(
              sessionId: sessionId,
              updatedAt: tasksBySessionId[sessionId]!.updatedAt,
              running:
                  tasksBySessionId[sessionId]!.status == WbTaskStatus.running,
              blank: false,
            ),
            workspaceTitle:
                workspaceNames[tasksBySessionId[sessionId]!.workspaceId] ?? '',
            requestedSessionId: sessionId,
            active: selectedId == sessionId && controller.tab == WbTab.tasks,
            embedded: true,
            showComposer: false,
            handle: selectedId == sessionId && controller.tab == WbTab.tasks
                ? _sessionHandle
                : null,
            initialInputs: _pendingSessionId == sessionId
                ? _pendingInputs?.pending
                : null,
            initialPrompt: _pendingSessionId == sessionId
                ? _pendingPrompt
                : null,
            onInitialPromptDeclined: (error) {
              if (!mounted || _pendingSessionId != sessionId) return;
              final inputs = _pendingInputs;
              _pendingInputs = null;
              if (inputs != null) {
                inputs.finish(
                  sent: false,
                  failure: error is DshSendDeclined ? null : error,
                );
              }
              setState(() {
                if (_composer.text.isEmpty) {
                  _composer.text = _pendingOriginalText ?? '';
                }
                _pendingPrompt = null;
                _pendingOriginalText = null;
                _pendingSessionId = null;
              });
            },
            onInitialPromptConsumed: () {
              if (!mounted || _pendingSessionId != sessionId) return;
              if (_pendingInputs != null &&
                  _composer.text == _pendingOriginalText) {
                _composer.clear();
              }
              _pendingInputs?.finish(sent: true, history: _sent);
              _pendingInputs = null;
              setState(() {
                _pendingSessionId = null;
                _pendingPrompt = null;
                _pendingOriginalText = null;
              });
            },
            onConnectionFailure: () {
              if (widget.pairedDesktop?.snapshot.connection?.grantRef !=
                  connection.grantRef) {
                return;
              }
              unawaited(
                _restoreDesktopConnection(
                  deviceRef: connection.deviceRef,
                  force: true,
                ),
              );
            },
          ),
      ],
    );
  }

  void _showCloudDeveloping() {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          (stringsOf(context).mobileCloudConversationsAreComingSoonEcd03ff2()),
        ),
      ),
    );
  }
}

final class _MainColumn extends StatelessWidget {
  const _MainColumn({
    required this.keyboardVisible,
    required this.controller,
    this.cloudAgent,
    required this.pairedDesktop,
    required this.mobileMarket,
    required this.pluginRegistry,
    required this.onOpenBuiltIn,
    this.onOpenRemoteAgent,
    required this.homePage,
    required this.workbenchPage,
    required this.workbenchKey,
    required this.appsEditing,
    required this.managementReturn,
    required this.resourceDraft,
    required this.onPasteResource,
    required this.minePage,
    required this.composer,
    required this.focus,
    required this.voiceMode,
    required this.holdingVoice,
    required this.voiceReleased,
    required this.cancellingVoice,
    required this.onMenu,
    required this.onRunSettings,
    required this.onReconnect,
    required this.onSubmit,
    required this.onInputModeToggle,
    required this.onVoiceDown,
    required this.onVoiceUp,
    required this.onVoiceMove,
    required this.onNewTask,
    required this.conversationBuilder,
    this.pendingPrompt,
    required this.sessionHandle,
    required this.onPermission,
    required this.onModel,
    required this.onAttachment,
  });

  final bool keyboardVisible;
  final WorkBuddyController controller;
  final RemoteAgentController? cloudAgent;
  final PairedDesktopMobileController? pairedDesktop;
  final OpenMuseMobilePluginMarket? mobileMarket;
  final OpenMusePluginRegistry? pluginRegistry;
  final ValueChanged<OpenMusePlugin> onOpenBuiltIn;
  final VoidCallback? onOpenRemoteAgent;
  final AttachmentDraft resourceDraft;
  final Future<void> Function() onPasteResource;
  final Widget homePage;
  final Widget workbenchPage;
  final GlobalKey<MobileWorkbenchPageState> workbenchKey;
  final ValueListenable<bool> appsEditing;
  final ValueListenable<VoidCallback?> managementReturn;
  final Widget minePage;
  final TextEditingController composer;
  final FocusNode focus;
  final bool voiceMode;
  final bool holdingVoice;
  final bool voiceReleased;
  final bool cancellingVoice;
  final VoidCallback onMenu;
  final VoidCallback onRunSettings;
  final VoidCallback onReconnect;
  final VoidCallback onSubmit;
  final VoidCallback onInputModeToggle;
  final VoidCallback onVoiceDown;
  final VoidCallback onVoiceUp;
  final ValueChanged<LongPressMoveUpdateDetails> onVoiceMove;
  final VoidCallback onNewTask;
  final Widget? Function() conversationBuilder;
  final String? pendingPrompt;
  final NativeDshSessionHandle sessionHandle;
  final VoidCallback onPermission;
  final VoidCallback onModel;
  final VoidCallback onAttachment;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, resourceDraft, ?cloudAgent]),
    builder: (context, _) {
      final installedMarket = pluginRegistry?.plugin(
        'com.openmuse.mobile-plugin-market',
      );
      final activeMarket = pluginRegistry == null
          ? mobileMarket
          : installedMarket is OpenMuseMobilePluginMarket
          ? installedMarket
          : null;
      final cloudSelected =
          cloudAgent != null && controller.selectedDeviceId == kCloudDeviceId;
      final showComposer =
          controller.tasksEnabled && controller.tab == WbTab.tasks;
      final light = Theme.of(context).brightness == Brightness.light;
      final snapshot = sessionHandle.snapshot;
      final conversation = conversationBuilder();
      final selectedTask = controller.openTask;
      final nativeTaskSelected =
          selectedTask != null && selectedTask.id.startsWith('dsh.session.');
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: light ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light,
        child: ColoredBox(
          color: Theme.of(context).scaffoldBackgroundColor,
          child: SafeArea(
            child: Stack(
              children: [
                Column(
                  children: [
                    if (showComposer)
                      _HomeHeader(
                        title: cloudSelected ? selectedTask?.title : null,
                        onNewTask: cloudSelected && cloudAgent!.sending
                            ? null
                            : onNewTask,

                        deviceName:
                            controller.selectedDeviceId == kPendingDeviceId ||
                                controller.selectedDevice.kind ==
                                    WbDeviceKind.cloud
                            ? (stringsOf(context).mobileCloud118c7f15())
                            : controller.selectedDevice.name,
                        cloud:
                            controller.selectedDeviceId == kCloudDeviceId ||
                            controller.selectedDeviceId == kPendingDeviceId,
                        workspaceName:
                            controller.selectedDeviceId == kPendingDeviceId
                            ? ''
                            : controller.selectedWorkspace.name,
                        onMenu: onMenu,
                        onSubtitle: onRunSettings,
                      ),
                    if (showComposer &&
                        controller.selectedDeviceId.startsWith('paired.') &&
                        controller.selectedDeviceId != kPendingDeviceId &&
                        pairedDesktop != null)
                      ListenableBuilder(
                        listenable: pairedDesktop!,
                        builder: (context, _) {
                          final connection = pairedDesktop!.snapshot.connection;
                          final connected =
                              connection != null &&
                              controller.selectedDeviceId ==
                                  'paired.${connection.deviceRef}' &&
                              connection.expiresAtMs >
                                  DateTime.now()
                                      .add(const Duration(minutes: 1))
                                      .millisecondsSinceEpoch;
                          if (connected) return const SizedBox.shrink();
                          final snapshot = pairedDesktop!.snapshot;
                          final message = snapshot.connecting
                              ? (stringsOf(
                                  context,
                                ).mobileConnectingToDesktop19a52f17())
                              : snapshot.failureMessage ??
                                    (stringsOf(
                                      context,
                                    ).mobileDesktopIsDisconnected5be7fb00());
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    message,
                                    key: const ValueKey(
                                      'wb-desktop-connection-status',
                                    ),
                                    style: TextStyle(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  key: const ValueKey('wb-reconnect-desktop'),
                                  onPressed: snapshot.connecting
                                      ? null
                                      : onReconnect,
                                  child: Text(
                                    (stringsOf(
                                      context,
                                    ).mobileReconnect87c50d4d()),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    if (showComposer &&
                        onOpenRemoteAgent == null &&
                        controller.selectedDevice.kind == WbDeviceKind.cloud)
                      Padding(
                        padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            (stringsOf(
                              context,
                            ).mobileCloudConversationsAreComingSoonEcd03ff2()),
                            key: ValueKey('wb-cloud-developing'),
                            style: TextStyle(
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                    Expanded(
                      key: const ValueKey('wb-body-pages'),
                      child: LayoutBuilder(
                        builder: (context, constraints) => Column(
                          children: [
                            Expanded(
                              child: _TabBody(
                                onIdea: (value) {
                                  if (composer.text.trim().isEmpty) {
                                    composer.value = TextEditingValue(
                                      text: value,
                                      selection: TextSelection.collapsed(
                                        offset: value.length,
                                      ),
                                    );
                                  }
                                  focus.requestFocus();
                                },
                                controller: controller,
                                onNewTask: onNewTask,
                                conversation: conversation,
                                pendingPrompt: pendingPrompt,
                                homePage: homePage,
                                workbenchPage: workbenchPage,
                                workbenchKey: workbenchKey,
                                appsEditing: appsEditing,
                                managementReturn: managementReturn,
                                minePage: minePage,
                                discoverPage: !controller.appsTabEnabled
                                    ? null
                                    : RuntimeConfigScope.maybeOf(
                                            context,
                                          )?.isEnabled(
                                            AppFeature.pluginMarket,
                                          ) ==
                                          false
                                    ? Center(
                                        child: Text(
                                          stringsOf(
                                            context,
                                          ).commonFeatureUnavailable(),
                                        ),
                                      )
                                    : activeMarket?.buildMarketPage(
                                        embedded: true,
                                        mode: MobileMarketMode.discover,
                                        pluginRegistry: pluginRegistry,
                                        onOpenBuiltIn: onOpenBuiltIn,
                                        onManageWorkbench: () =>
                                            controller.selectAppsSection(
                                              AppsSection.overview,
                                            ),
                                        desktop:
                                            pairedDesktop
                                                    ?.snapshot
                                                    .connection ==
                                                null
                                            ? null
                                            : PairedDesktopMarketClient(
                                                origin: Uri.parse(
                                                  pairedDesktop!
                                                      .snapshot
                                                      .connection!
                                                      .session
                                                      .origin,
                                                ),
                                                grantRef: pairedDesktop!
                                                    .snapshot
                                                    .connection!
                                                    .grantRef,
                                                expiresAtMs: pairedDesktop!
                                                    .snapshot
                                                    .connection!
                                                    .expiresAtMs,
                                              ),
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (showComposer)
                      WorkBuddyComposer(
                        hasAttachments: !resourceDraft.isEmpty,
                        attachments: resourceDraft.isEmpty
                            ? null
                            : InputStrip(
                                resourceDraft,
                                onRetry: onSubmit,
                                views: AttachmentViews(pluginRegistry),
                              ),
                        onPasteResource: onPasteResource,
                        controller: composer,
                        focus: focus,
                        voiceMode: voiceMode,
                        holding: holdingVoice,
                        onSubmit: onSubmit,
                        onInputModeToggle: onInputModeToggle,
                        onVoiceDown: onVoiceDown,
                        onVoiceUp: onVoiceUp,
                        onVoiceMove: onVoiceMove,
                        onModel: cloudSelected ? null : onModel,
                        onAttachment: onAttachment,
                        onCancel: cloudSelected
                            ? cloudAgent!.cancel
                            : sessionHandle.cancel,
                        modelLabel: cloudSelected
                            ? (cloudAgent!.recipient ??
                                  stringsOf(context).commonCloudName())
                            : _workBuddyModelLabel(
                                context,
                                snapshot?.model,
                                snapshot?.reasoningEffort,
                              ),
                        submitEnabled:
                            !resourceDraft.busy &&
                            resourceDraft.error == null &&
                            (!cloudSelected ||
                                (!cloudAgent!.sending && !cloudAgent!.running)),
                        running: cloudSelected || !resourceDraft.isEmpty
                            ? false
                            : snapshot?.running ?? false,
                        enabled:
                            !resourceDraft.busy &&
                            (cloudSelected
                                ? cloudAgent!.canCompose
                                : !nativeTaskSelected || sessionHandle.ready),
                      ),
                    if (!keyboardVisible) _TabBar(controller: controller),
                  ],
                ),
                if (holdingVoice)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: _VoiceHold(
                        cancelling: cancellingVoice,
                        released: voiceReleased,
                        composer: composer,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

final class _HomeHeader extends StatelessWidget {
  final String? title;
  final VoidCallback? onNewTask;
  const _HomeHeader({
    this.title,
    this.cloud = false,
    required this.deviceName,
    required this.workspaceName,
    required this.onMenu,
    required this.onSubtitle,
    required this.onNewTask,
  });

  final bool cloud;
  final String deviceName;
  final String workspaceName;
  final VoidCallback onMenu;
  final VoidCallback onSubtitle;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
    child: Row(
      children: [
        _HeaderControls(
          children: [
            _HeaderAction(
              key: const ValueKey('wb-menu'),
              glyph: WbGlyph.menu,
              tooltip: stringsOf(context).mobileTaskMenu(),
              onPressed: onMenu,
            ),
          ],
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title?.trim().isNotEmpty == true ? title! : 'OpenMuse',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                key: const ValueKey('wb-title'),
                style: cloud ? wbTitle.copyWith(fontSize: 17) : wbTitle,
              ),
              const SizedBox(height: 3),
              GestureDetector(
                key: const ValueKey('wb-device-workspace'),
                onTap: onSubtitle,
                behavior: HitTestBehavior.opaque,
                child: Row(
                  children: [
                    if (cloud)
                      Icon(
                        Icons.cloud_outlined,
                        size: 16,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      )
                    else
                      WbIcon(
                        WbGlyph.desktop,
                        size: 14,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        deviceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: wbSub,
                      ),
                    ),
                    if (workspaceName.isNotEmpty) ...[
                      Text(cloud ? ' · ' : '  |  ', style: wbSub),
                      Flexible(
                        child: Text(
                          workspaceName,
                          key: const ValueKey('wb-workspace-label'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: wbSub,
                        ),
                      ),
                    ],
                    const SizedBox(width: 2),
                    WbIcon(
                      WbGlyph.chevron,
                      size: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        _HeaderControls(
          children: [
            _HeaderAction(
              key: ValueKey(cloud ? 'cloud-new-task' : 'wb-header-new-task'),
              glyph: WbGlyph.compose,
              tooltip: stringsOf(context).mobileNewTaskE8e54ef0(),
              onPressed: onNewTask,
            ),
            _HeaderAction(
              key: ValueKey(cloud ? 'cloud-more' : 'wb-header-more'),
              glyph: WbGlyph.more,
              tooltip: stringsOf(context).commonTaskRunSettings(),
              onPressed: onSubtitle,
            ),
          ],
        ),
      ],
    ),
  );
}

final class _HeaderControls extends StatelessWidget {
  const _HeaderControls({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: children.length == 1 ? 2 : 0,
              vertical: 2,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: dark ? colors.outlineVariant : const Color(0x0d24304d),
                ),
                boxShadow: dark
                    ? null
                    : const [
                        BoxShadow(
                          color: Color(0x0a182338),
                          offset: Offset(0, 1),
                          blurRadius: 3,
                        ),
                        BoxShadow(
                          color: Color(0x08182338),
                          offset: Offset(0, 2),
                          blurRadius: 8,
                        ),
                      ],
              ),
            ),
          ),
        ),
        if (children.length > 1)
          Container(
            width: 1,
            height: 16,
            color: colors.onSurfaceVariant.withValues(alpha: .22),
          ),
        Material(
          type: MaterialType.transparency,
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ],
    );
  }
}

final class _HeaderAction extends StatelessWidget {
  const _HeaderAction({
    super.key,
    required this.glyph,
    required this.tooltip,
    required this.onPressed,
  });
  final WbGlyph glyph;
  final String tooltip;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 44,
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: WbIcon(
        glyph,
        size: 21,
        color: onPressed == null ? Theme.of(context).disabledColor : null,
      ),
    ),
  );
}

final class _TabBody extends StatelessWidget {
  final ValueChanged<String> onIdea;
  const _TabBody({
    required this.onIdea,
    required this.controller,
    required this.onNewTask,
    required this.conversation,
    this.pendingPrompt,
    required this.discoverPage,
    required this.homePage,
    required this.workbenchPage,
    required this.workbenchKey,
    required this.appsEditing,
    required this.managementReturn,
    required this.minePage,
  });

  final WorkBuddyController controller;
  final VoidCallback onNewTask;
  final Widget? conversation;
  final String? pendingPrompt;
  final Widget? discoverPage;
  final Widget homePage;
  final Widget workbenchPage;
  final GlobalKey<MobileWorkbenchPageState> workbenchKey;
  final ValueListenable<bool> appsEditing;
  final ValueListenable<VoidCallback?> managementReturn;
  final Widget minePage;

  @override
  Widget build(BuildContext context) {
    final task = controller.openTask;
    final nativeSelected =
        controller.tab == WbTab.tasks &&
        (controller.selectedDeviceId == kCloudDeviceId &&
                conversation != null ||
            task != null && task.id.startsWith('dsh.session.'));
    final ordinary = _ordinaryTab(context);
    final cachedConversation = conversation;
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: nativeSelected || pendingPrompt != null,
          child: ordinary,
        ),
        if (cachedConversation != null)
          TickerMode(
            enabled: nativeSelected && pendingPrompt == null,
            child: Offstage(
              offstage: !nativeSelected || pendingPrompt != null,
              child: cachedConversation,
            ),
          ),
        if (pendingPrompt case final prompt?)
          Column(
            children: [
              const LinearProgressIndicator(),
              Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(prompt),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _ordinaryTab(BuildContext context) {
    final pages = <Widget>[
      homePage,
      if (!controller.tasksEnabled)
        const SizedBox.shrink()
      else
        controller.openTask != null &&
                !controller.openTask!.id.startsWith('dsh.session.')
            ? _Conversation(task: controller.openTask!)
            : _HomeEmpty(onIdea: onIdea),
      // Keep the IndexedStack positions stable without mounting the hidden page.
      if (!controller.appsTabEnabled)
        const SizedBox.shrink()
      else
        MobileAppsPage(
          key: ValueKey('apps-center-${controller.accountName ?? 'local'}'),
          controller: controller,
          overview: workbenchPage,
          discovery:
              discoverPage ??
              Center(
                child: Text(
                  stringsOf(context).mobileDiscoveryIsUnavailable52d7df72(),
                ),
              ),
          workbenchKey: workbenchKey,
          editing: appsEditing,
          managementReturn: managementReturn,
        ),
      minePage,
    ];
    return IndexedStack(
      index: controller.tab.index,
      children: [
        for (var i = 0; i < pages.length; i++)
          TickerMode(enabled: controller.tab.index == i, child: pages[i]),
      ],
    );
  }
}

final class _HomeEmpty extends StatefulWidget {
  const _HomeEmpty({required this.onIdea});
  final ValueChanged<String> onIdea;
  @override
  State<_HomeEmpty> createState() => _HomeEmptyState();
}

final class _HomeEmptyState extends State<_HomeEmpty> {
  int _offset = 0;

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final theme = Theme.of(context);
    final ideas = [
      (
        Icons.description_outlined,
        s.mobileIdeaSummary(),
        s.mobilePromptSummary(),
      ),
      (Icons.bar_chart_outlined, s.mobileIdeaSheet(), s.mobilePromptSheet()),
      (Icons.chat_bubble_outline, s.mobileIdeaReport(), s.mobilePromptReport()),
      (Icons.checklist, s.mobileIdeaTasks(), s.mobilePromptTasks()),
      (Icons.compare_arrows, s.mobileIdeaCompare(), s.mobilePromptCompare()),
      (Icons.translate, s.mobileIdeaTranslate(), s.mobilePromptTranslate()),
    ];
    return LayoutBuilder(
      builder: (context, bounds) {
        final small = bounds.maxHeight < 300;
        final size = math.min(60.0, bounds.maxHeight);
        return SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Padding(
                padding: EdgeInsets.fromLTRB(28, small ? 0 : 77, 28, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox.square(
                      key: const ValueKey('wb-mascot'),
                      dimension: size,
                      child: const CustomPaint(painter: _WelcomeMarkPainter()),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      s.mobileTaskHeadline(),
                      key: const ValueKey('wb-slogan'),
                      style: const TextStyle(
                        fontSize: 27,
                        height: 1.4,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -.7,
                      ),
                    ),
                    const SizedBox(height: 26),
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        direction: bounds.maxWidth >= 650
                            ? Axis.horizontal
                            : Axis.vertical,
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          for (final idea in ideas.skip(_offset).take(3))
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: math.max(0, bounds.maxWidth - 56),
                              ),
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  backgroundColor: theme.colorScheme.surface,
                                  foregroundColor: theme.colorScheme.onSurface,
                                  minimumSize: const Size(0, 43),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 15,
                                    vertical: 10,
                                  ),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  side: BorderSide(
                                    color: theme.colorScheme.outlineVariant,
                                  ),
                                ),
                                icon: Icon(idea.$1, size: 17),
                                label: Text(
                                  idea.$2,
                                  style: const TextStyle(fontSize: 14),
                                ),
                                onPressed: () => widget.onIdea(idea.$3),
                              ),
                            ),
                        ],
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => setState(() {
                        _offset = (_offset + 3) % ideas.length;
                      }),
                      icon: const Icon(Icons.refresh, size: 17),
                      label: Text(s.mobileMoreIdeas()),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

final class _Conversation extends StatefulWidget {
  const _Conversation({required this.task});

  final WbTask task;

  @override
  State<_Conversation> createState() => _ConversationState();
}

final class _ConversationState extends State<_Conversation> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      ListView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 56),
        children: [
          Center(
            child: Text(
              (stringsOf(context).mobileAiGeneratedContentB3eeebbf()),
              key: ValueKey('wb-ai-disclaimer'),
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(height: 16),
          for (final message in widget.task.messages) ...[
            if (message.fromUser)
              Align(
                alignment: Alignment.centerRight,
                child: Container(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * 0.78,
                  ),
                  margin: const EdgeInsets.only(bottom: 18, left: 36),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Text(
                    message.text,
                    style: wbBody.copyWith(fontSize: 15),
                  ),
                ),
              )
            else ...[
              _StatusRow(status: widget.task.status),
              const SizedBox(height: 8),
              Divider(
                height: 1,
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
              const SizedBox(height: 16),
              if (message.text.isNotEmpty) Text(message.text, style: wbBody),
              for (final block in message.blocks) ...[
                const SizedBox(height: 14),
                Text(
                  block.heading ? '# ${block.text}' : block.text,
                  style: block.heading
                      ? wbBody.copyWith(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          height: 1.3,
                        )
                      : block.file
                      ? wbBody.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 15,
                        )
                      : wbBody,
                ),
              ],
              const SizedBox(height: 12),
              Divider(
                height: 1,
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
              const SizedBox(height: 8),
            ],
          ],
        ],
      ),
      Positioned(
        right: 8,
        bottom: 8,
        child: _CircleButton(
          key: const ValueKey('wb-scroll-end'),
          onTap: () {
            if (!_scroll.hasClients) return;
            _scroll.animateTo(
              _scroll.position.maxScrollExtent,
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOut,
            );
          },
          child: WbIcon(WbGlyph.chevronDown, size: 18),
        ),
      ),
    ],
  );
}

final class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.status});

  final WbTaskStatus status;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      children: [
        WbIcon(
          status == WbTaskStatus.completed ? WbGlyph.check : WbGlyph.alarm,
          size: 16,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 8),
        Text(
          status == WbTaskStatus.completed
              ? (stringsOf(context).mobileCompleted267fbd00())
              : (stringsOf(context).mobileInProgress9591c222()),
          key: const ValueKey('wb-task-status'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 14,
          ),
        ),
        const SizedBox(width: 4),
        WbIcon(
          WbGlyph.chevron,
          size: 12,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ],
    ),
  );
}

String _permissionLabel(BuildContext context, String? value) => switch (value) {
  'read-only' => (stringsOf(context).mobileReadOnlyCb269872()),
  'workspace-write' => (stringsOf(
    context,
  ).mobileWorkspaceWriteAccessFae86ef7()),
  'danger-full-access' => (stringsOf(context).mobileFullAccess6d8c6618()),
  'auto' => (stringsOf(context).mobileAutomaticApproval02a34125()),
  final value? when value.isNotEmpty => value,
  _ => (stringsOf(context).mobileWorkspacePermissionsB43b081a()),
};

String _workBuddyModelLabel(
  BuildContext context,
  String? model,
  String? effort,
) {
  final value = model?.trim();
  if (value == null || value.isEmpty) {
    return (stringsOf(context).mobileChooseAModelD992696e());
  }
  return effort == null || effort.isEmpty ? value : '$value · $effort';
}

final class _VoiceHold extends StatefulWidget {
  const _VoiceHold({
    required this.cancelling,
    required this.released,
    required this.composer,
  });

  final bool cancelling;
  final bool released;
  final TextEditingController composer;

  @override
  State<_VoiceHold> createState() => _VoiceHoldState();
}

final class _VoiceHoldState extends State<_VoiceHold>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final height = (MediaQuery.sizeOf(context).height * 0.38).clamp(
      250.0,
      340.0,
    );
    final accent = widget.cancelling
        ? const Color(0xFFFF8D85)
        : const Color(0xFF7FF5DF);
    return AnimatedContainer(
      key: const ValueKey('wb-voice-overlay'),
      duration: const Duration(milliseconds: 180),
      height: height,
      decoration: BoxDecoration(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(34)),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: widget.cancelling
              ? const [Color(0x001F2026), Color(0xB35C3438), Color(0xFF7B3F43)]
              : const [Color(0x0018CDB0), Color(0xC82CD4B8), Color(0xFF35CDB5)],
          stops: const [0, 0.26, 1],
        ),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.22),
            blurRadius: 42,
            spreadRadius: 12,
            offset: const Offset(0, -16),
          ),
        ],
      ),
      child: Semantics(
        liveRegion: true,
        label: widget.cancelling
            ? (stringsOf(context).mobileReleaseToCancelDictation75875019())
            : widget.released
            ? (stringsOf(context).mobileFinishingSpeechRecognition8a8c1c0b())
            : (stringsOf(
                context,
              ).mobileListeningReleaseToFinishOrSlideUpTo8cca1710()),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 62, 28, 34),
          child: Column(
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 140),
                child: Text(
                  widget.cancelling
                      ? (stringsOf(context).mobileReleaseToCancelC48c1de4())
                      : widget.released
                      ? (stringsOf(
                          context,
                        ).mobileFinishingRecognition0072ccbb())
                      : (stringsOf(
                          context,
                        ).mobileReleaseToFinishSlideUpToCancel354d09d6()),
                  key: ValueKey((widget.cancelling, widget.released)),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: widget.cancelling
                        ? const Color(0xFFFFE7E4)
                        : const Color(0xFF062E28),
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: widget.composer,
                builder: (context, draft, _) => Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: Text(
                    draft.text.trim(),
                    key: const ValueKey('wb-voice-transcript'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: widget.cancelling
                          ? const Color(0xFFFFE7E4)
                          : const Color(0xFF06352E),
                      fontSize: 16,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Center(
                  child: AnimatedBuilder(
                    animation: _animation,
                    builder: (context, _) => SizedBox(
                      width: double.infinity,
                      height: 72,
                      child: CustomPaint(
                        key: const ValueKey('wb-voice-waveform'),
                        painter: _VoiceWaveformPainter(
                          phase: _animation.value,
                          color: widget.cancelling
                              ? const Color(0xFFFFD8D4)
                              : Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _VoiceWaveformPainter extends CustomPainter {
  const _VoiceWaveformPainter({required this.phase, required this.color});

  final double phase;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const bars = 27;
    final spacing = size.width / bars;
    final paint = Paint()
      ..color = color
      ..strokeWidth = math.min(5, spacing * 0.42)
      ..strokeCap = StrokeCap.round;
    for (var index = 0; index < bars; index += 1) {
      final x = spacing * (index + 0.5);
      final wave = (math.sin(index * 0.77 + phase * math.pi * 2) + 1) / 2;
      final envelope = 0.62 + 0.38 * math.sin(index / (bars - 1) * math.pi);
      final barHeight = 12 + 46 * wave * envelope;
      canvas.drawLine(
        Offset(x, (size.height - barHeight) / 2),
        Offset(x, (size.height + barHeight) / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _VoiceWaveformPainter oldDelegate) =>
      oldDelegate.phase != phase || oldDelegate.color != color;
}

final class _TabBar extends StatelessWidget {
  const _TabBar({required this.controller});

  final WorkBuddyController controller;

  @override
  Widget build(BuildContext context) {
    final items = [
      (WbTab.home, WbGlyph.home, stringsOf(context).resourcecenterHome()),
      if (controller.tasksEnabled)
        (
          WbTab.tasks,
          WbGlyph.bubble,
          (stringsOf(context).mobileTasks49bc7474()),
        ),
      if (controller.appsTabEnabled)
        (WbTab.apps, WbGlyph.apps, stringsOf(context).mobileApps()),
      (
        WbTab.mine,
        WbGlyph.person,
        (stringsOf(context).mobileAccountA10e8da3()),
      ),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 4, top: 2),
      child: Row(
        children: [
          for (final item in items)
            Expanded(
              child: _TabButton(
                label: item.$3,
                glyph: item.$2,
                selected: controller.tab == item.$1,
                onTap: () => controller.selectTab(item.$1),
              ),
            ),
        ],
      ),
    );
  }
}

final class _TabButton extends StatelessWidget {
  const _TabButton({
    required this.label,
    required this.glyph,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final WbGlyph glyph;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected
        ? Theme.of(context).colorScheme.primary
        : Theme.of(context).colorScheme.onSurfaceVariant;
    return GestureDetector(
      key: ValueKey('wb-tab-$label'),
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            WbIcon(glyph, size: 22, color: color),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(color: color, fontSize: 11),
                ),
              ),
            ),
            const SizedBox(height: 4),
            AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: selected ? 22 : 0,
              height: 2.5,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _CircleButton extends StatelessWidget {
  const _CircleButton({super.key, required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainer,
    shape: const CircleBorder(),
    child: InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: SizedBox(width: 40, height: 40, child: Center(child: child)),
    ),
  );
}

final class _DrawerPanel extends StatelessWidget {
  const _DrawerPanel({
    required this.controller,
    required this.onNewTask,
    required this.onDevice,
    required this.onOpenSession,
  });

  final WorkBuddyController controller;
  final VoidCallback onNewTask;
  final VoidCallback onDevice;
  final ValueChanged<WbTask> onOpenSession;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final spaces = controller.workspacesFor(controller.selectedDeviceId);
      final recent = controller.recentTasks;
      return Material(
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        key: const ValueKey('wb-drawer-device'),
                        onTap: onDevice,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            children: [
                              if (controller.selectedDeviceId ==
                                      kPendingDeviceId ||
                                  controller.selectedDevice.kind ==
                                      WbDeviceKind.cloud)
                                const Icon(Icons.cloud_outlined, size: 24)
                              else
                                const WbIcon(WbGlyph.desktop, size: 22),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  controller.selectedDeviceId ==
                                              kPendingDeviceId ||
                                          controller.selectedDevice.kind ==
                                              WbDeviceKind.cloud
                                      ? (stringsOf(
                                          context,
                                        ).mobileCloud118c7f15())
                                      : controller.selectedDevice.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurface,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              WbIcon(
                                WbGlyph.chevronDown,
                                size: 16,
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('wb-drawer-close'),
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).closeButtonTooltip,
                      onPressed: controller.closeDrawer,
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                OutlinedButton(
                  key: const ValueKey('wb-new-task'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                    side: BorderSide(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: onNewTask,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const WbIcon(WbGlyph.compose, size: 20),
                      SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          stringsOf(context).mobileNewTaskE8e54ef0(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 16),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      _SectionLabel(
                        label: (stringsOf(context).mobileRecentTasksCdbbd048()),
                        expanded: controller.tasksExpanded,
                        onTap: controller.toggleTasks,
                      ),
                      if (controller.tasksExpanded && recent.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Text(
                            stringsOf(context).mobileNoRecentTasks(),
                            style: TextStyle(
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (controller.tasksExpanded)
                        for (final task in recent)
                          _DrawerRow(
                            key: ValueKey('wb-recent-task-${task.id}'),
                            title: task.title,
                            indent: 0,
                            onTap: () => task.id.startsWith('dsh.session.')
                                ? onOpenSession(task)
                                : controller.openTaskById(task.id),
                          ),
                      const SizedBox(height: 8),
                      _SectionLabel(
                        label: stringsOf(context).mobileDrawerWorkspaces(),
                        expanded: controller.spacesExpanded,
                        onTap: controller.toggleSpaces,
                      ),
                      if (controller.spacesExpanded)
                        for (final workspace in spaces) ...[
                          _WorkspaceRow(
                            workspace: workspace,
                            expanded: controller.expandedWorkspaces.contains(
                              workspace.id,
                            ),
                            onToggle: () =>
                                controller.toggleWorkspace(workspace.id),
                            onPlus: () {
                              controller.selectWorkspace(workspace.id);
                              onNewTask();
                            },
                          ),
                          if (controller.expandedWorkspaces.contains(
                            workspace.id,
                          ))
                            for (final task in controller.tasksIn(workspace.id))
                              _DrawerRow(
                                key: ValueKey('wb-space-task-${task.id}'),
                                title: task.title,
                                indent: 28,
                                onTap: () => task.id.startsWith('dsh.session.')
                                    ? onOpenSession(task)
                                    : controller.openTaskById(task.id),
                              ),
                        ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

final class _SectionLabel extends StatelessWidget {
  const _SectionLabel({
    required this.label,
    required this.expanded,
    required this.onTap,
  });

  final String label;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 14,
              ),
            ),
          ),
          const SizedBox(width: 4),
          WbIcon(
            expanded ? WbGlyph.chevronDown : WbGlyph.chevron,
            size: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    ),
  );
}

final class _DrawerRow extends StatelessWidget {
  const _DrawerRow({
    super.key,
    required this.title,
    required this.indent,
    this.onTap,
  });
  final String title;
  final double indent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Container(
      alignment: AlignmentDirectional.centerStart,
      constraints: const BoxConstraints(minHeight: 46),
      padding: EdgeInsetsDirectional.only(start: indent, top: 6, bottom: 6),
      child: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurface,
          fontSize: 15.5,
        ),
      ),
    ),
  );
}

final class _WorkspaceRow extends StatelessWidget {
  const _WorkspaceRow({
    required this.workspace,
    required this.expanded,
    required this.onToggle,
    required this.onPlus,
  });

  final WbWorkspace workspace;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback onPlus;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        WbIcon(
          WbGlyph.folder,
          size: 18,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            workspace.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 16,
            ),
          ),
        ),
        IconButton(
          onPressed: onToggle,
          icon: WbIcon(
            expanded ? WbGlyph.chevronDown : WbGlyph.chevron,
            size: 14,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        IconButton(
          key: ValueKey('wb-space-plus-${workspace.id}'),
          onPressed: onPlus,
          icon: WbIcon(
            WbGlyph.plus,
            size: 16,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    ),
  );
}

final class _ChoiceSheet extends StatelessWidget {
  const _ChoiceSheet({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Text(
                title,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ...children,
          ],
        ),
      ),
    ),
  );
}

final class _WelcomeMarkPainter extends CustomPainter {
  const _WelcomeMarkPainter();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 100, size.height / 100);
    final main = Path()
      ..moveTo(48, 7)
      ..cubicTo(43, 31, 31, 43, 7, 49)
      ..cubicTo(31, 55, 43, 67, 48, 93)
      ..cubicTo(54, 67, 66, 55, 92, 49)
      ..cubicTo(66, 43, 54, 31, 48, 7)
      ..close();
    final small = Path()
      ..moveTo(81, 4)
      ..cubicTo(79, 13, 75, 17, 66, 19)
      ..cubicTo(75, 21, 79, 25, 81, 34)
      ..cubicTo(83, 25, 87, 21, 96, 19)
      ..cubicTo(87, 17, 83, 13, 81, 4)
      ..close();
    canvas.drawPath(main, Paint()..color = const Color(0xff4565b1));
    canvas.drawPath(
      small,
      Paint()..color = const Color(0xff4565b1).withValues(alpha: .4),
    );
  }

  @override
  bool shouldRepaint(_WelcomeMarkPainter oldDelegate) => false;
}

final class _MobileLoginRoute extends StatefulWidget {
  const _MobileLoginRoute({required this.authentication, this.cloudLabel});

  final OpenMuseAuthenticationController authentication;
  final String? cloudLabel;

  @override
  State<_MobileLoginRoute> createState() => _MobileLoginRouteState();
}

final class _MobileLoginRouteState extends State<_MobileLoginRoute> {
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    widget.authentication.addListener(_onAuthenticationChanged);
    _onAuthenticationChanged();
  }

  @override
  void dispose() {
    widget.authentication.removeListener(_onAuthenticationChanged);
    super.dispose();
  }

  void _onAuthenticationChanged() {
    if (_closing || !widget.authentication.snapshot.isAuthenticated) return;
    _closing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  @override
  Widget build(BuildContext context) => OpenMuseLoginScreen(
    mobileLayout: true,
    termsUri: RuntimeConfigScope.maybeOf(
      context,
    )?.linkUri(LinkId.terms, locale: stringsOf(context).locale),
    privacyUri: RuntimeConfigScope.maybeOf(
      context,
    )?.linkUri(LinkId.privacy, locale: stringsOf(context).locale),
    onAnonymous: () => Navigator.maybePop(context),
    authentication: widget.authentication,
    cloudLabel: widget.cloudLabel,
  );
}

Future<void> openDesktopSetupGuide(BuildContext context) async {
  final locale = stringsOf(context).locale.startsWith('zh') ? 'zh-CN' : 'en';
  final guide = await rootBundle.loadString(
    'packages/openmuse_resource_center_host/assets/welcome/OpenMuse-User-Guide.v1.0.4.$locale.md',
  );
  final start = guide.indexOf('## 9.');
  final end = guide.indexOf('\n## 10.', start < 0 ? 0 : start);
  final section = start >= 0 && end > start
      ? guide.substring(start, end)
      : guide;
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(
          title: Text(stringsOf(context).commonDesktopSetupGuide()),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: MarkdownBody(
            data: section,
            selectable: true,
            styleSheet: MarkdownStyleSheet(
              p: const TextStyle(fontSize: 16, height: 1.6),
            ),
            onTapLink: (_, href, _) async {
              final uri = Uri.tryParse(href ?? '');
              if (uri == null || !{'https', 'mailto'}.contains(uri.scheme)) {
                return;
              }
              await launchUrl(uri, mode: LaunchMode.externalApplication);
            },
          ),
        ),
      ),
    ),
  );
}

final class _DesktopBindSheet extends StatelessWidget {
  const _DesktopBindSheet({
    required this.paired,
    required this.selectedDeviceId,
    required this.onConnect,
    required this.onCloud,
    required this.onRecent,
  });

  final PairedDesktopMobileController? paired;
  final String selectedDeviceId;
  final Future<void> Function(AccountDevice device) onConnect;
  final VoidCallback onCloud;
  final VoidCallback onRecent;

  @override
  Widget build(BuildContext context) {
    final source = paired;
    if (source == null) return _body(context, const []);
    return ListenableBuilder(
      listenable: source,
      builder: (context, _) => _body(
        context,
        source.devices
            .where((device) => device.kind == AccountDeviceKind.desktop)
            .toList(growable: false),
      ),
    );
  }

  Widget _body(BuildContext context, List<AccountDevice> desktops) {
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      stringsOf(context).mobileConnectDesktopA9885c8c(),
                      key: const ValueKey('wb-bind-desktop'),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('desktop-setup-guide'),
                    icon: const Icon(Icons.help_outline, size: 17),
                    label: Text(stringsOf(context).commonCloudConnectHelp()),
                    onPressed: () => openDesktopSetupGuide(context),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    tooltip: MaterialLocalizations.of(context).closeButtonLabel,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              if (paired?.directory?.snapshot.loading == true)
                const LinearProgressIndicator(),
              const SizedBox(height: 12),
              ListTile(
                key: const ValueKey('wb-open-history'),
                leading: const Icon(Icons.history),
                title: Text(stringsOf(context).mobileRecentTasksCdbbd048()),
                onTap: onRecent,
              ),
              ListTile(
                key: const ValueKey('wb-device-cloud'),
                leading: const Icon(Icons.cloud_outlined),
                title: Text(stringsOf(context).mobileCloud118c7f15()),
                trailing: selectedDeviceId == kCloudDeviceId
                    ? const Icon(Icons.check)
                    : null,
                onTap: onCloud,
              ),
              if (desktops.isEmpty &&
                  paired?.directory?.snapshot.loading != true)
                Text(
                  paired?.directory?.snapshot.failureMessage != null
                      ? stringsOf(context).commonCloudDesktopError()
                      : stringsOf(context).commonCloudNoDesktop(),
                  style: wbSub,
                )
              else
                for (final device in desktops)
                  _DeviceStatusRow(
                    key: ValueKey('wb-desktop-${device.deviceRef}'),
                    id: 'paired.${device.deviceRef}',
                    name: device.displayName,
                    online: device.online,
                    current: selectedDeviceId == 'paired.${device.deviceRef}',
                    connected:
                        paired?.snapshot.connection?.deviceRef ==
                            device.deviceRef &&
                        (paired?.snapshot.connection?.expiresAtMs ?? 0) >
                            DateTime.now()
                                .add(const Duration(minutes: 1))
                                .millisecondsSinceEpoch,
                    connecting:
                        paired?.snapshot.connecting == true &&
                        selectedDeviceId == 'paired.${device.deviceRef}',
                    refreshing: paired?.directory?.snapshot.loading == true,
                    onBind: device.online && device.supportsPairedDesktop
                        ? () => onConnect(device)
                        : null,
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _DeviceStatusRow extends StatelessWidget {
  const _DeviceStatusRow({
    super.key,
    required this.id,
    required this.name,
    required this.online,
    required this.current,
    required this.connected,
    required this.onBind,
    this.connecting = false,
    this.refreshing = false,
  });

  final String id;
  final String name;
  final bool online;
  final bool current;
  final bool connected;
  final bool connecting;
  final bool refreshing;
  final VoidCallback? onBind;

  static const onlineDot = Color(0xFF34C759);
  static const offlineDot = Color(0xFF8E8E93);

  @override
  Widget build(BuildContext context) {
    final trailing = refreshing
        ? SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          )
        : !online
        ? Text((stringsOf(context).mobileOffline054e29cd()), style: wbSub)
        : connected
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                (stringsOf(context).mobileConnectedAfe95341()),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontSize: 14,
                ),
              ),
              IconButton(
                key: ValueKey('wb-device-reconnect-$id'),
                tooltip: stringsOf(context).mobileReconnectF80f36fd(),
                onPressed: onBind,
                icon: const Icon(Icons.refresh),
              ),
            ],
          )
        : connecting
        ? Text(
            (stringsOf(context).mobileConnecting3ac1dd38()),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 14,
            ),
          )
        : TextButton(
            key: ValueKey('wb-device-bind-$id'),
            onPressed: onBind,
            child: Text(
              current
                  ? (stringsOf(context).mobileReconnectF80f36fd())
                  : (stringsOf(context).mobileConnect99f44b5c()),
            ),
          );
    return InkWell(
      key: ValueKey('wb-device-select-$id'),
      onTap: online && !connecting && !refreshing ? onBind : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Container(
              key: ValueKey('wb-device-dot-$id'),
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: online ? onlineDot : offlineDot,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 16,
                ),
              ),
            ),
            trailing,
          ],
        ),
      ),
    );
  }
}
