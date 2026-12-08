import 'dart:async';
import 'package:flutter/material.dart';
import 'package:muse_dsh_conversation_core/muse_dsh_conversation_core.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:muse_dsh_conversation_flutter/muse_dsh_conversation_flutter.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';

/// Browser adapter for the same native DSH contract used by Mobile Desktop.
/// Pairing cookies stay in the browser; switching views never cancels a turn.
final class WebNativeConversation extends ChangeNotifier {
  WebNativeConversation(
    this.client, {
    this.initialWorkspace,
    this.initialSession,
    Map<String, String> initialDrafts = const {},
    Map<String, String?> initialSessions = const {},
  }) {
    _drafts.addAll(initialDrafts);
    _lastSession.addAll(initialSessions);
  }
  final DshNativeGatewayClient client;
  final String? initialWorkspace, initialSession;
  List<DshNativeWorkspaceSummary> workspaces = [];
  List<DshNativeSessionSummary> sessions = [];
  DshNativeNegotiation? negotiation;
  DshConversationController? conversation;
  DshNativeSessionOptions? options;
  DshConversationStore get store => conversation?.store ?? _empty;
  final _empty = DshConversationStore();
  final draft = TextEditingController();
  final Map<String, String> _drafts = {};
  final Map<String, String?> _lastSession = {};
  String? workspace, session;
  bool loading = true, compatible = true, _disposed = false, _active = true;
  Object? failure;
  BuildContext? _sendContext;
  int _epoch = 0, _selectionEpoch = 0;
  StreamSubscription<void>? _changes;
  bool _hasSelection = false;
  Map<String, String> get savedDrafts => {
    ..._drafts,
    if (_hasSelection) _scope: draft.text,
  };
  Map<String, String?> get savedSessions => Map.of(_lastSession);
  String get _scope => '${workspace ?? ''}/${session ?? 'new'}';
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    final epoch = ++_epoch;
    loading = true;
    failure = null;
    _notify();
    try {
      final hello = await client.initialize();
      if (_disposed || epoch != _epoch) return;
      compatible = hello.supported;
      if (!compatible) return;
      final values = await Future.wait<Object>([
        client.listWorkspaces(),
        client.listSessions(),
        client.negotiate(DshNativeCapabilities.standard()),
      ]);
      if (_disposed || epoch != _epoch) return;
      workspaces = values[0] as List<DshNativeWorkspaceSummary>;
      sessions = values[1] as List<DshNativeSessionSummary>;
      negotiation = values[2] as DshNativeNegotiation;
      final targetWorkspace = workspaces.any((w) => w.workspaceId == workspace)
          ? workspace
          : workspaces.any((w) => w.workspaceId == initialWorkspace)
          ? initialWorkspace
          : workspaces.firstOrNull?.workspaceId;
      final ids =
          workspaces
              .where((w) => w.workspaceId == targetWorkspace)
              .firstOrNull
              ?.sessionIds ??
          [];
      final target =
          _hasSelection &&
              targetWorkspace == workspace &&
              (session == null || ids.contains(session))
          ? session
          : targetWorkspace == initialWorkspace &&
                (initialSession == null || ids.contains(initialSession))
          ? initialSession
          : ids.firstOrNull;
      await select(targetWorkspace, target);
    } on Object catch (e) {
      if (!_disposed && epoch == _epoch) failure = e;
    } finally {
      if (!_disposed && epoch == _epoch) {
        loading = false;
        _notify();
      }
    }
  }

  Future<void> select(String? workspaceId, String? sessionId) async {
    final epoch = ++_selectionEpoch;
    if (_hasSelection) _drafts[_scope] = draft.text;
    final previous = conversation;
    previous?.revokeSendApproval();
    await _changes?.cancel();
    _changes = null;
    conversation = null;
    await previous?.dispose();
    if (_disposed || epoch != _selectionEpoch) return;
    workspace = workspaceId;
    session = sessionId;
    options = null;
    _lastSession[workspaceId ?? ''] = sessionId;
    _hasSelection = true;
    draft.text = _drafts[_scope] ?? '';
    if (sessionId != null) {
      final controller = DshConversationController(
        client: client,
        ownsClient: false,
        approveSend: (snapshot, text) {
          final context = _sendContext;
          if (context == null || !context.mounted) return Future.value(false);
          return _approve(context, snapshot, text);
        },
      );
      conversation = controller;
      _changes = controller.store.changes.listen((_) => _notify());
      await controller.start(
        sessionId,
        running:
            sessions
                .where((s) => s.sessionId == sessionId)
                .firstOrNull
                ?.running ??
            false,
      );
      if (!_active) controller.pause();
      try {
        final value = await client.sessionOptions(sessionId);
        if (!_disposed && identical(conversation, controller)) options = value;
      } on Object {
        /* Unknown settings disable recipient approval, never assume a provider. */
      }
    }
    _notify();
  }

  Future<void> chooseWorkspace(String id) => select(id, _lastSession[id]);
  void activate(bool value) {
    _active = value;
    if (value) {
      conversation?.resume();
    } else {
      conversation?.revokeSendApproval();
      conversation?.pause();
    }
  }

  Future<bool> _approve(
    BuildContext context,
    DshConversationSnapshot snapshot,
    String text,
  ) async {
    final active = conversation;
    if (snapshot.sessionId != session || !_active || _disposed) return false;
    final epoch = _epoch;
    final id = session;
    DshNativeSessionOptions? value;
    try {
      value = await client.sessionOptions(id!);
    } on Object {
      return false;
    }
    if (!context.mounted ||
        _disposed ||
        !_active ||
        !identical(active, conversation)) {
      return false;
    }
    final provider = snapshot.provider ?? value.defaultModel.provider,
        model = snapshot.model ?? value.defaultModel.model;
    final matches = value.models
        .where((m) => m.provider == provider && m.id == model)
        .toList();
    if (matches.length != 1 ||
        matches.single.providerName.isEmpty ||
        matches.single.name.isEmpty) {
      return false;
    }
    final strings = stringsOf(context);
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => AlertDialog(
        title: Text(strings.commonAiSharingTitle()),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.commonAiSharingBody(
                  provider: matches.single.providerName,
                  model: matches.single.name,
                ),
              ),
              Text(
                strings.format('privacy.gateway', {
                  'gateway': client.origin.origin,
                }),
              ),
              Text(strings.format('privacy.send_scope')),
              const SizedBox(height: 16),
              SelectableText(
                text.length > 500 ? '${text.substring(0, 500)}…' : text,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(strings.commonAiSharingCancel()),
          ),
          FilledButton(
            key: const ValueKey('ai-sharing-allow'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(strings.commonAiSharingAllow()),
          ),
        ],
      ),
    );
    return accepted == true &&
        !_disposed &&
        _active &&
        epoch == _epoch &&
        session == id &&
        identical(active, conversation);
  }

  Future<void> send(
    BuildContext context,
    String text, {
    String mode = 'queue',
  }) async {
    if (!_active || _disposed || workspace == null) {
      throw const DshSendDeclined();
    }
    if (conversation == null) {
      final targetWorkspace = workspace;
      final created = await client.createSession(workspaceId: targetWorkspace!);
      if (_disposed || !_active || workspace != targetWorkspace) {
        throw const DshSendDeclined();
      }
      await select(targetWorkspace, created.sessionId);
      sessions = [
        DshNativeSessionSummary(
          sessionId: created.sessionId,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
          running: false,
          blank: true,
        ),
        ...sessions,
      ];
      workspaces = [
        for (final w in workspaces)
          if (w.workspaceId == targetWorkspace)
            DshNativeWorkspaceSummary(
              workspaceId: w.workspaceId,
              title: w.title,
              sessionIds: [created.sessionId, ...w.sessionIds],
              createdAt: w.createdAt,
              updatedAt: w.updatedAt,
            )
          else
            w,
      ];
    }
    final current = conversation!;
    if (!context.mounted) throw const DshSendDeclined();
    _sendContext = context;
    try {
      // The core owns recipient/consent validation and calls the same dialog.
      // Keep context only for this explicit send; absent context fails closed.
      await current.send(text, mode: mode);
      if (_active && identical(current, conversation) && draft.text == text) {
        draft.clear();
      }
      _notify();
    } finally {
      _sendContext = null;
    }
  }

  Future<void> chooseModel(BuildContext context) async {
    final current = conversation, available = options;
    if (current == null || available == null) return;
    current.revokeSendApproval();
    final selected = await showModalBottomSheet<DshNativeModelOption>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final model in available.models)
              ListTile(
                title: Text(model.name),
                subtitle: Text(model.providerName),
                onTap: () => Navigator.pop(sheet, model),
              ),
          ],
        ),
      ),
    );
    if (selected == null ||
        _disposed ||
        !_active ||
        !identical(current, conversation)) {
      return;
    }
    try {
      await client.selectModel(
        sessionId: session!,
        provider: selected.provider,
        model: selected.id,
      );
      options = await client.sessionOptions(session!);
      _notify();
    } on Object catch (e) {
      failure = e;
      _notify();
    }
  }

  Future<void> choosePermission(BuildContext context) async {
    final current = conversation, available = options;
    if (current == null || available == null) return;
    current.revokeSendApproval();
    final selected = await showModalBottomSheet<DshNativePermissionOption>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final permission in available.permissions)
              ListTile(
                title: Text(permission.name),
                onTap: () => Navigator.pop(sheet, permission),
              ),
          ],
        ),
      ),
    );
    if (selected == null ||
        _disposed ||
        !_active ||
        !identical(current, conversation)) {
      return;
    }
    try {
      await client.selectPermission(
        sessionId: session!,
        preset: selected.value,
      );
      options = await client.sessionOptions(session!);
      _notify();
    } on Object catch (e) {
      failure = e;
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _epoch++;
    _changes?.cancel();
    unawaited(conversation?.dispose() ?? Future<void>.value());
    client.close();
    draft.dispose();
    unawaited(_empty.dispose());
    super.dispose();
  }
}

final class WebDesktopConversationView extends StatelessWidget {
  const WebDesktopConversationView({
    super.key,
    required this.controller,
    required this.fallback,
  });
  final WebNativeConversation controller;
  final Widget fallback;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (!controller.compatible) return fallback;
      return Column(
        children: [
          if (controller.loading) const LinearProgressIndicator(),
          if (controller.failure != null)
            TextButton(
              onPressed: controller.load,
              child: Text(stringsOf(context).commonRemoteAgentRetry()),
            ),
          Expanded(
            child: DshConversationSurface(
              store: controller.store,
              composer: controller.draft,
              showHeader: false,
              composerModelLabel: controller.options?.models
                  .where(
                    (m) =>
                        m.id ==
                        (controller.store.snapshot.model ??
                            controller.options?.defaultModel.model),
                  )
                  .firstOrNull
                  ?.name,
              composerPermissionLabel: controller.options?.permissions
                  .where(
                    (p) =>
                        p.value ==
                        (controller.store.snapshot.permissionPreset ??
                            controller.options?.defaultPermission),
                  )
                  .firstOrNull
                  ?.name,
              onSelectModel: controller.options == null
                  ? null
                  : () => unawaited(controller.chooseModel(context)),
              onSelectPermission: controller.options == null
                  ? null
                  : () => unawaited(controller.choosePermission(context)),
              nativeContributions:
                  controller.negotiation?.contributions ?? const [],
              compatibilityPlugins: controller.negotiation?.plugins ?? const [],
              onSend: (text, {mode = 'queue'}) =>
                  controller.send(context, text, mode: mode),
              onCancel: () async => controller.conversation?.cancel(),
              onLoadOlder: controller.conversation?.loadOlder,
              onFallbackRequested: () {},
              onQuestionAnswer: (answers) => controller.client.answerQuestion(
                sessionId: controller.session!,
                answers: answers,
              ),
              onLoadWorkspaceChanges: (seq) => controller.client
                  .workspaceChanges(sessionId: controller.session!, seq: seq),
              onLoadWorkspaceChangePreview: (seq, index) =>
                  controller.client.workspaceChangePreview(
                    sessionId: controller.session!,
                    seq: seq,
                    index: index,
                  ),
              onOpenWorkspaceChange: (seq, index) =>
                  controller.client.openWorkspaceChangeOnDesktop(
                    sessionId: controller.session!,
                    seq: seq,
                    index: index,
                  ),
              onOpenPresentedFile: (seq, index, action) =>
                  controller.client.openPresentedFile(
                    sessionId: controller.session!,
                    seq: seq,
                    index: index,
                    action: action,
                  ),
            ),
          ),
        ],
      );
    },
  );
}
