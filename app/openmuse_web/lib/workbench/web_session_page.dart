import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:openmuse_cloud_workspace_plugin/openmuse_cloud_workspace_plugin.dart'
    show CloudTaskRouting;
import 'package:flutter/material.dart';
import 'package:openmuse_pdf_component/openmuse_pdf_component.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_remote_agent_frontend/openmuse_remote_agent_frontend.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue_web.dart';

import 'browser_paired_client.dart';
import 'cloud_task_files.dart';
import 'dsh_pane.dart';
import 'native_conversation.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'paired_workspace_mirror_port.dart';
import 'web_workbench_page.dart';
import 'browser_cloud_documents.dart';
import 'package:openmuse_resource_center/openmuse_resource_center.dart';

final class WebSessionPage extends StatefulWidget {
  const WebSessionPage({
    super.key,
    required this.authentication,
    this.pairedClient,
    this.config,
    this.initialDocument,
    this.openCloudDocuments = BrowserCloudDocuments.open,
    this.networkGuard,
  });

  final GoTrueAuthenticationController authentication;
  final BrowserPairedClient? pairedClient;
  final RuntimeConfig? config;
  final void Function()? networkGuard;
  final ({String workspaceId, String viewId})? initialDocument;
  final BrowserCloudDocumentsOpener openCloudDocuments;

  @override
  State<WebSessionPage> createState() => _WebSessionPageState();
}

final class _WebSessionPageState extends State<WebSessionPage> {
  late final BrowserPairedClient _paired =
      widget.pairedClient ??
      BrowserPairedClient(
        authentication: widget.authentication,
        origin: widget.config?.webServiceUri(ServiceId.relay, Uri.base),
        cloudOrigin: widget.config?.webServiceUri(ServiceId.cloud, Uri.base),
      );
  List<BrowserDesktopDevice>? _desktops;
  BrowserPairedConnection? _connection;
  BrowserDesktopDevice? _activeDesktop;
  PairedWorkspaceMirrorPort? _mirror;
  String? _error;
  bool _busy = false;
  BrowserCloudDocuments? _documents;
  bool _cloudSelected = remoteAgentEnabled;
  RemoteAgentController? _cloudAgent;
  WebNativeConversation? _desktopAgent;
  String? _selectionDevice;
  int _connectEpoch = 0;
  final Map<
    String,
    ({
      String? workspace,
      String? session,
      Map<String, String> drafts,
      Map<String, String?> sessions,
    })
  >
  _desktopSelections = {};
  bool _openingDocuments = false;
  Object? _documentError;

  @override
  void initState() {
    super.initState();
    if (remoteAgentEnabled) {
      _cloudAgent = RemoteAgentController(
        endpoint: RemoteAgentEndpoint(
          widget.config?.webServiceUri(ServiceId.cloud, Uri.base) ??
              Uri.parse(Uri.base.origin),
          widget.authentication.accessToken,
          networkGuard: widget.networkGuard,
        ),
      );
      _cloudAgent!.addListener(_agentChanged);
      unawaited(_cloudAgent!.load());
    }
    unawaited(_load());
    unawaited(_openDocuments());
  }

  void _agentChanged() {
    if (mounted) setState(() {});
  }

  void _rememberDesktop() {
    final desktop = _activeDesktop, agent = _desktopAgent;
    if (desktop != null && agent != null) {
      _desktopSelections[desktop.ref] = (
        workspace: agent.workspace,
        session: agent.session,
        drafts: agent.savedDrafts,
        sessions: agent.savedSessions,
      );
    }
  }

  Future<void> _openLocalPdf(BrowserCloudDocuments workspace) async {
    final subject = widget.authentication.snapshot.identity?.subject;
    bool current() =>
        mounted &&
        identical(workspace, _documents) &&
        subject != null &&
        widget.authentication.snapshot.isAuthenticated &&
        widget.authentication.snapshot.identity?.subject == subject;
    if (!current()) return;
    try {
      final selection = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
        withData: false,
        withReadStream: true,
      );
      if (selection == null || !current()) return;
      final file = selection.files.single;
      if (file.size > OpenMusePdfComponent.maxBytes) {
        throw const ResourceFailure('RESOURCE_TOO_LARGE');
      }
      final stream = file.readStream;
      if (stream == null || !file.name.toLowerCase().endsWith('.pdf')) {
        throw const ResourceFailure('INVALID_REFERENCE');
      }
      final bytes = Uint8List(file.size);
      var offset = 0;
      await for (final chunk in stream) {
        if (!current()) return;
        bytes.setRange(offset, offset + chunk.length, chunk);
        offset += chunk.length;
      }
      if (!mounted || !current()) return;
      if (offset != bytes.length) {
        throw const ResourceFailure('DIGEST_MISMATCH');
      }
      final preview = workspace.pdf.previewBytes(bytes, name: file.name);
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(
              title: Text(file.name, overflow: TextOverflow.ellipsis),
            ),
            body: preview,
          ),
        ),
      );
    } on Object catch (error) {
      if (mounted && current()) showResourceError(context, error);
    }
  }

  Future<void> _openDocuments() async {
    if (_openingDocuments) return;
    setState(() {
      _openingDocuments = true;
      _documentError = null;
    });
    try {
      final previous = _documents;
      _documents = null;
      await previous?.close();
      final value = await widget.openCloudDocuments(
        authentication: widget.authentication,
        origin:
            widget.config?.webServiceUri(ServiceId.cloud, Uri.base) ??
            Uri.parse(Uri.base.origin),
        presentEditor: (presentation) async {
          final value = _documents;
          if (!mounted || value == null) throw const ResourceFailure('DENIED');
          final link = value.documents.browserLinkForResource(
            presentation.session.record,
          );
          await presentResourceEditor(
            context,
            value.center,
            presentation,
            routeName: link == null ? null : '${link.fragment}/edit',
          );
        },
      );
      if (!mounted) {
        await value.close();
        return;
      }
      setState(() => _documents = value);
      final target = widget.initialDocument;
      if (target != null) {
        await value.openDocument(target.workspaceId, target.viewId);
      }
    } on Object catch (error) {
      if (mounted) setState(() => _documentError = error);
    } finally {
      if (mounted) setState(() => _openingDocuments = false);
    }
  }

  Future<void> _load() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final desktops = await _paired.listDesktops();
      if (!mounted) return;
      setState(() => _desktops = desktops);
      if (desktops.length == 1 &&
          !_cloudSelected &&
          _desktopAgent == null &&
          _connection == null) {
        await _connect(desktops.single);
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect(BrowserDesktopDevice desktop) async {
    final epoch = ++_connectEpoch;
    _selectionDevice = desktop.ref;
    _rememberDesktop();
    _desktopAgent?.activate(false);
    _connection = null;
    _cloudAgent?.revokePendingSend();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final connection = await _paired.connect(desktop);
      if (!mounted ||
          epoch != _connectEpoch ||
          _selectionDevice != desktop.ref) {
        return;
      }
      _mirror?.close();
      _desktopAgent?.removeListener(_agentChanged);
      _desktopAgent?.dispose();
      final remembered = _desktopSelections[desktop.ref];
      final native = WebNativeConversation(
        DshNativeGatewayClient(
          origin: Uri.parse(Uri.base.origin),
          bootstrapPath: '',
          pathPrefix: '/openmuse/dsh',
        ),
        initialWorkspace: remembered?.workspace,
        initialSession: remembered?.session,
        initialDrafts: remembered?.drafts ?? const {},
        initialSessions: remembered?.sessions ?? const {},
      );
      _desktopAgent = native..addListener(_agentChanged);
      unawaited(native.load());
      setState(() {
        _cloudSelected = false;
        _connection = connection;
        _activeDesktop = desktop;
        _mirror = PairedWorkspaceMirrorPort();
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _connectEpoch++;
    _cloudAgent?.removeListener(_agentChanged);
    _cloudAgent?.dispose();
    _desktopAgent?.removeListener(_agentChanged);
    _desktopAgent?.dispose();
    unawaited(_documents?.close());
    _paired.close();
    _mirror?.close();
    super.dispose();
  }

  String _accountLabel(BuildContext context) {
    final identity = widget.authentication.snapshot.identity;
    return identity == null
        ? stringsOf(context).format('auth.accountSectionTitle')
        : authIdentityDisplayLabel(context, identity);
  }

  void _account() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('OpenMuse 账号'),
      content: Text(_accountLabel(context)),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.pop(context);
            _mirror?.close();
            setState(() {
              _connection = null;
              _activeDesktop = null;
              _mirror = null;
            });
            unawaited(_load());
          },
          child: const Text('切换 Desktop'),
        ),
        TextButton(
          onPressed: () {
            Navigator.pop(context);
            unawaited(widget.authentication.signOut());
          },
          child: const Text('退出登录'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.initialDocument != null && _documentError != null) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('智能文档'),
          actions: [TextButton(onPressed: _account, child: const Text('账号'))],
        ),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('无法打开文档，请确认当前账号具有访问权限。'),
              TextButton(
                onPressed: _openingDocuments ? null : _openDocuments,
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    final connection = _connection;
    final mirror = _mirror;
    return WebWorkbenchPage(
      workspaceActions: [
        if (remoteAgentEnabled)
          TextButton.icon(
            key: const ValueKey('open-cloud-remote-agent'),
            onPressed: _openRemoteAgent,
            icon: const Icon(Icons.auto_awesome_outlined),
            label: Text(stringsOf(context).commonCloudChooseDevice()),
          ),
        ..._documentActions(context),
      ],
      navigationBuilder: (context, tree) => Material(
        type: MaterialType.transparency,
        child: _conversationNavigation(context, tree),
      ),
      desktopRef: _cloudSelected ? 'cloud' : connection?.desktopRef,
      workspaceRef: _cloudSelected
          ? _cloudAgent?.selectedWorkspace
          : connection?.workspaceRef,
      mirrorPort: _cloudSelected ? null : mirror,
      onSettings: _account,
      disconnectedWorkspace: _cloudSelected
          ? const SizedBox.shrink()
          : _connectionPanel(),
      workspaceStatus: _cloudSelected || connection == null
          ? null
          : _connectionStatus(),
      onReconnect: () => unawaited(_reconnect()),
      dshPaneBuilder: (_) => _cloudSelected && _cloudAgent != null
          ? RemoteAgentDshConversation(
              controller: _cloudAgent!,
              onOpenArtifact: (file) =>
                  showTaskFile(context, _cloudAgent!, file),
              onDownloadArtifact: (file) =>
                  saveTaskFile(context, _cloudAgent!, file),
              showComposer: true,
            )
          : connection == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (remoteAgentEnabled)
                      FilledButton(
                        key: const ValueKey('dsh-open-cloud-remote-agent'),
                        onPressed: _openRemoteAgent,
                        child: Text(
                          stringsOf(context).commonRemoteAgentTitle(),
                        ),
                      )
                    else
                      const Text('连接 Desktop 后使用 DSH'),
                    TextButton(
                      onPressed: _busy ? null : () => unawaited(_load()),
                      child: const Text('重试连接'),
                    ),
                  ],
                ),
              ),
            )
          : WebDesktopConversationView(
              controller: _desktopAgent!,
              fallback: OpenMuseDshPane(
                key: ObjectKey(connection),
                bootstrapPath: connection.bootstrapPath,
              ),
            ),
    );
  }

  List<Widget> _documentActions(BuildContext context) => [
    if (_documents case final documents?) ...[
      TextButton.icon(
        key: const ValueKey('web-open-local-pdf'),
        onPressed: () => _openLocalPdf(documents),
        icon: const Icon(Icons.picture_as_pdf_outlined),
        label: const Text('PDF'),
      ),
      if (remoteAgentEnabled)
        _workspaceActions(documents)
      else
        ...documents.cloud.buildWorkspaceActions(context),
    ] else
      TextButton.icon(
        key: const ValueKey('web-cloud-documents-load'),
        onPressed: _openingDocuments ? null : _openDocuments,
        icon: const Icon(Icons.description_outlined),
        label: Text(_documentError != null ? '重试协作文档' : '协作文档'),
      ),
  ];

  Widget _workspaceActions(BrowserCloudDocuments documents) => CloudTaskRouting(
    connect: _openCloudWorkspace,
    child: Builder(
      builder: (context) =>
          Wrap(children: documents.cloud.buildWorkspaceActions(context)),
    ),
  );

  void _selectCloud() {
    _rememberDesktop();
    _desktopAgent?.activate(false);
    _selectionDevice = 'cloud';
    _connectEpoch++;
    setState(() => _cloudSelected = true);
  }

  void _openCloudWorkspace(String workspace) {
    final cloud = _cloudAgent;
    if (!mounted ||
        cloud == null ||
        !widget.authentication.snapshot.isAuthenticated) {
      return;
    }
    // The shared document catalog can include read-only workspaces.
    final busy = cloud.loading || cloud.sending;
    if (busy || !cloud.workspaces.any((item) => item.id == workspace)) {
      final strings = stringsOf(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            busy
                ? strings.commonCloudBusy()
                : strings.cloudSharedWorkspacesUnavailable(),
          ),
        ),
      );
      return;
    }
    _selectCloud();
    if (cloud.selectedWorkspace != workspace) {
      unawaited(cloud.selectTask(null, workspace: workspace));
    }
  }

  void _openRemoteAgent() => unawaited(_chooseDevice());

  Future<void> _chooseDevice() async {
    await _load();
    if (!mounted) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(stringsOf(context).commonCloudChooseDevice()),
              trailing: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ),
            ListTile(
              key: const ValueKey('cloud-device-choice'),
              leading: const Icon(Icons.cloud_outlined),
              title: Text(stringsOf(context).commonCloudName()),
              trailing: _cloudSelected ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(context, 'cloud'),
            ),
            for (final device in _desktops ?? <BrowserDesktopDevice>[])
              ListTile(
                leading: const Icon(Icons.desktop_windows_outlined),
                title: Text(device.name),
                onTap: () => Navigator.pop(context, device.ref),
              ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'cloud') {
      _selectCloud();
      return;
    }
    final device = _desktops!.firstWhere((device) => device.ref == choice);
    _cloudAgent?.revokePendingSend();
    if (_activeDesktop?.ref == device.ref &&
        _connection != null &&
        _desktopAgent != null) {
      _selectionDevice = device.ref;
      _desktopAgent!.activate(true);
      setState(() => _cloudSelected = false);
    } else {
      await _connect(device);
    }
  }

  Widget _conversationNavigation(BuildContext context, Widget tree) {
    if (_cloudAgent == null &&
        (_desktopAgent == null || !_desktopAgent!.compatible)) {
      return tree;
    }
    final strings = stringsOf(context),
        cloud = _cloudAgent,
        native = _desktopAgent;
    final deviceLabel = _cloudSelected
        ? strings.commonCloudName()
        : _activeDesktop?.name ?? strings.commonCloudChooseDevice();
    final spaces = _cloudSelected
        ? [
            for (final w
                in cloud?.workspaces ?? <({String id, String title})>[])
              (id: w.id, title: w.title),
          ]
        : [
            for (final w in native?.workspaces ?? <DshNativeWorkspaceSummary>[])
              (id: w.workspaceId, title: w.title),
          ];
    final workspace = _cloudSelected
        ? cloud?.selectedWorkspace
        : native?.workspace;
    final tasks = _cloudSelected
        ? [
            for (final t in cloud?.tasks ?? <Map<String, dynamic>>[])
              if (t['workspaceId'] == workspace)
                (id: t['id'] as String, title: t['title'] as String),
          ]
        : [
            for (final t in native?.sessions ?? <DshNativeSessionSummary>[])
              if (native?.workspaces
                      .where((w) => w.workspaceId == workspace)
                      .firstOrNull
                      ?.sessionIds
                      .contains(t.sessionId) ==
                  true)
                (id: t.sessionId, title: t.title ?? ''),
          ];
    final selected = _cloudSelected ? cloud?.selectedTask : native?.session;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          key: const ValueKey('unified-device-selector'),
          dense: true,
          leading: Icon(
            _cloudSelected
                ? Icons.cloud_outlined
                : Icons.desktop_windows_outlined,
          ),
          title: Text(
            deviceLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.expand_more),
          onTap: () => unawaited(_chooseDevice()),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: OutlinedButton.icon(
            key: const ValueKey('unified-new-task'),
            onPressed:
                (_cloudSelected
                    ? cloud?.sending == true
                    : native?.loading == true)
                ? null
                : () => _cloudSelected
                      ? unawaited(cloud!.selectTask(null))
                      : unawaited(
                          native?.select(workspace, null) ??
                              Future<void>.value(),
                        ),
            icon: const Icon(Icons.add_comment_outlined),
            label: Text(strings.commonCloudNewTask()),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(
            strings.mobileWorkspaces3d22293a(value1: spaces.length),
            style: Theme.of(context).textTheme.labelSmall,
          ),
        ),
        for (final w in spaces)
          ListTile(
            dense: true,
            title: Text(w.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            selected: w.id == workspace,
            onTap: () => _cloudSelected
                ? unawaited(cloud!.selectTask(null, workspace: w.id))
                : unawaited(native!.chooseWorkspace(w.id)),
          ),
        Expanded(
          child: ListView(
            children: [
              for (final task in tasks)
                ListTile(
                  key: ValueKey('unified-task-${task.id}'),
                  selected: task.id == selected,
                  title: Text(
                    task.title.isEmpty
                        ? strings.commonCloudNewTask()
                        : task.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => _cloudSelected
                      ? unawaited(
                          cloud!.selectTask(
                            cloud.tasks.firstWhere((t) => t['id'] == task.id),
                          ),
                        )
                      : unawaited(native!.select(workspace, task.id)),
                ),
            ],
          ),
        ),
        if (_cloudSelected) Wrap(children: _documentActions(context)),
        if (!_cloudSelected) ...[
          const Divider(height: 1),
          Expanded(child: tree),
        ],
      ],
    );
  }

  Future<void> _reconnect() async {
    final desktop = _activeDesktop;
    if (desktop == null) {
      await _load();
    } else {
      await _connect(desktop);
    }
  }

  Widget _connectionStatus() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
    child: Column(
      children: [
        Row(
          children: [
            const Icon(Icons.desktop_windows_outlined, size: 16),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _activeDesktop?.name ?? 'Desktop',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              tooltip: '重连 Desktop',
              icon: const Icon(Icons.refresh, size: 18),
              onPressed: _busy ? null : () => unawaited(_reconnect()),
            ),
          ],
        ),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
  );

  Widget _connectionPanel() => ListView(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
    children: [
      const Text(
        'Desktop Workspace',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 8),
      Text(
        _accountLabel(context),
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: 14),
      if (_busy) const Center(child: CircularProgressIndicator()),
      if (_error != null) ...[
        Text(
          _error!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
        const SizedBox(height: 10),
      ],
      if (_desktops?.isEmpty == true)
        const Text('没有在线的 Desktop。请确认 Desktop 已登录同一账号。'),
      if (_desktops case final desktops?)
        for (final desktop in desktops)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(desktop.name, overflow: TextOverflow.ellipsis),
            subtitle: Text(desktop.ref, overflow: TextOverflow.ellipsis),
            onTap: _busy ? null : () => unawaited(_connect(desktop)),
          ),
      const SizedBox(height: 12),
      OutlinedButton(
        onPressed: _busy ? null : () => unawaited(_load()),
        child: const Text('刷新并重连'),
      ),
    ],
  );
}
