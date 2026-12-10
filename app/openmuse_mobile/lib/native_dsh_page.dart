import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'mobile_build_locale.dart';
import 'mobile_dsh_connection.dart';
import 'ai_content_reporting.dart';

import 'dart:async';
import 'package:openmuse_dsh_conversation_web/openmuse_dsh_conversation_web.dart';
import 'package:openmuse_mobile_plugin_runtime/openmuse_mobile_plugin_runtime.dart';

import 'package:flutter/material.dart';
import 'package:muse_dsh_conversation_core/muse_dsh_conversation_core.dart';
import 'package:muse_dsh_conversation_flutter/muse_dsh_conversation_flutter.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_mobile_core/openmuse_mobile_core.dart';

final class NativeDshSessionHandle extends ChangeNotifier {
  DshConversationController? _conversation;
  StreamSubscription<void>? _changes;
  StreamSubscription<DshTaskOutcome>? _taskChanges;
  void Function(DshTaskOutcome)? onTaskOutcome;
  DshNativeSessionOptions? _options;

  DshConversationSnapshot? get snapshot => _conversation?.store.snapshot;
  DshNativeSessionOptions? get options => _options;
  bool get ready => _conversation != null;
  bool isBoundToClient(DshNativeGatewayClient client) =>
      identical(_conversation?.client, client);

  void attach(
    DshConversationController conversation,
    DshNativeSessionOptions? options,
  ) {
    _changes?.cancel();
    _taskChanges?.cancel();
    _conversation = conversation;
    _options = options;
    _changes = conversation.store.changes.listen((_) => notifyListeners());
    _taskChanges = conversation.store.taskOutcomes.listen(
      (event) => onTaskOutcome?.call(event),
    );
    notifyListeners();
  }

  void detach(DshConversationController conversation) {
    if (!identical(_conversation, conversation)) return;
    _taskChanges?.cancel();
    _taskChanges = null;
    _changes?.cancel();
    _changes = null;
    _conversation = null;
    _options = null;
    notifyListeners();
  }

  Future<void> send(String text, {String mode = 'queue'}) async {
    final conversation = _conversation;
    if (conversation == null) throw StateError('DSH session is not ready');
    await conversation.send(text, mode: mode);
  }

  Future<void> cancel() async => _conversation?.cancel();

  Future<void> selectModel(
    DshNativeModelOption option, {
    String? effort,
  }) async {
    final conversation = _conversation;
    final sessionId = conversation?.store.snapshot.sessionId;
    if (conversation == null || sessionId == null) return;
    await conversation.client.selectModel(
      sessionId: sessionId,
      provider: option.provider,
      model: option.id,
      reasoningEffort: effort,
    );
  }

  Future<void> selectPermission(String preset) async {
    final conversation = _conversation;
    final sessionId = conversation?.store.snapshot.sessionId;
    if (conversation == null || sessionId == null) return;
    await conversation.client.selectPermission(
      sessionId: sessionId,
      preset: preset,
    );
  }

  @override
  void dispose() {
    _taskChanges?.cancel();
    onTaskOutcome = null;
    _changes?.cancel();
    super.dispose();
  }
}

DshNativeSessionSummary? chooseNativeDshSession(
  DshSessionDescriptor descriptor,
  List<DshNativeSessionSummary> sessions, {
  String? requestedSessionId,
}) {
  if (requestedSessionId != null) {
    for (final session in sessions) {
      if (session.sessionId == requestedSessionId) return session;
    }
    return null;
  }
  final segments = Uri(path: descriptor.path).pathSegments;
  if (segments.length >= 2 && segments.first == 'session') {
    final requested = segments[1];
    for (final session in sessions) {
      if (session.sessionId == requested) return session;
    }
  }
  for (final session in sessions) {
    if (session.running) return session;
  }
  for (final session in sessions) {
    if (!session.blank) return session;
  }
  return sessions.isEmpty ? null : sessions.first;
}

final class NativeDshPage extends StatefulWidget {
  const NativeDshPage({
    super.key,
    required this.session,
    required this.workspaceTitle,
    this.requestedSessionId,
    this.connection,
    this.knownSession,
    this.active = true,
    this.embedded = false,
    this.showComposer = true,
    this.handle,
    this.initialPrompt,
    this.onInitialPromptDeclined,
    this.onInitialPromptConsumed,
    this.onConnectionFailure,
    this.webPluginStore,
  });

  final DshSessionDescriptor session;
  final String workspaceTitle;
  final String? requestedSessionId;
  final MobileDshConnection? connection;
  final DshNativeSessionSummary? knownSession;
  final bool active;
  final bool embedded;
  final bool showComposer;
  final NativeDshSessionHandle? handle;
  final String? initialPrompt;
  final ValueChanged<String>? onInitialPromptDeclined;
  final VoidCallback? onInitialPromptConsumed;
  final VoidCallback? onConnectionFailure;
  final MobilePluginStore? webPluginStore;

  @override
  State<NativeDshPage> createState() => _NativeDshPageState();
}

final class _NativeDshPageState extends State<NativeDshPage> {
  DshNativeGatewayClient? _client;
  DshConversationStore? _cachedStore;
  ConnectionSpan? _firstTranscript;
  StreamSubscription<void>? _cacheChanges;
  Timer? _cacheTimer;
  DshConversationController? _conversation;
  DshNativeNegotiation? _negotiation;
  DshNativeSessionOptions? _options;
  String? _failure;
  bool _webFallback = false;
  bool _started = false;
  DshWebRenderer? _renderer;
  bool _nativeSurface = false;
  bool _downloadedRenderer = false;

  void _rendererPolicyChanged() {
    final store = widget.webPluginStore;
    if (store == null || !mounted) return;
    if ((_downloadedRenderer && !store.isInstalled(DshWebRenderer.id)) ||
        (store.isInstalled(DshWebRenderer.id) &&
            !store.isEnabled(DshWebRenderer.id))) {
      setState(() => _nativeSurface = true);
    }
  }

  @override
  void initState() {
    super.initState();
    _downloadedRenderer =
        widget.webPluginStore?.isInstalled(DshWebRenderer.id) == true;
    widget.webPluginStore?.addListener(_rendererPolicyChanged);
    unawaited(
      DshWebRenderer.select(widget.webPluginStore)
          .then((renderer) {
            if (mounted) setState(() => _renderer = renderer);
          })
          .catchError((Object _) {
            // Missing or incompatible bytes retain the established native surface.
          }),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.active) _ensureOpen();
  }

  void _ensureOpen() {
    if (_started) return;
    _started = true;
    _firstTranscript ??= widget.connection?.client.trace.start(
      'mobile.transcript_first_frame',
    );
    unawaited(_restoreCached());
    unawaited(_openWithRetry());
  }

  void _transcriptVisible() {
    final span = _firstTranscript;
    if (span == null) return;
    _firstTranscript = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      span.end(ok: mounted);
    });
  }

  Future<void> _restoreCached() async {
    final messages = widget.connection?.messages;
    final id = widget.requestedSessionId;
    if (messages == null || id == null) return;
    final restore = widget.connection!.client.trace.start(
      'mobile.cache_restore',
    );
    await messages.ready;
    if (!mounted || _conversation != null) {
      restore.end(ok: false);
      return;
    }
    final page = messages.read(id);
    restore.mark('lookup', reused: page != null);
    if (page == null) {
      restore.end();
      return;
    }
    final store = DshConversationStore()..apply(page);
    store.connecting(id, reconnecting: true);
    setState(() => _cachedStore = store);
    if (store.snapshot.rows.isNotEmpty) _transcriptVisible();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      restore.end(ok: mounted);
    });
  }

  void _reportAuthorizationFailure(Object error) {
    if (error is DshNativeGatewayException &&
        (error.statusCode == 401 || error.statusCode == 403)) {
      widget.onConnectionFailure?.call();
    }
  }

  @override
  void didUpdateWidget(covariant NativeDshPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.webPluginStore != widget.webPluginStore) {
      oldWidget.webPluginStore?.removeListener(_rendererPolicyChanged);
      widget.webPluginStore?.addListener(_rendererPolicyChanged);
      _rendererPolicyChanged();
    }
    if (widget.active && !oldWidget.active) _ensureOpen();
    final conversation = _conversation;
    if (conversation == null) return;
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        conversation.resume();
      } else {
        conversation.idle();
      }
    }
    if (oldWidget.handle != widget.handle) {
      oldWidget.handle?.detach(conversation);
      widget.handle?.attach(conversation, _options);
    }
  }

  Future<void> _openWithRetry() async {
    final localeStrings = stringsOf(context);

    var attempt = 0;
    while (mounted) {
      if (!widget.active) {
        _started = false;
        return;
      }
      try {
        await _open();
        return;
      } catch (error) {
        if (widget.connection == null) _client?.close();
        _client = null;
        if (!mounted) return;
        debugPrint('OpenMuse native DSH open: attempt=$attempt error=$error');
        setState(
          () => _failure = (localeStrings
              .mobileDesktopIsUnavailableRetryingAutomaticaC2b4ac01()),
        );
        _reportAuthorizationFailure(error);
        final seconds = 1 << attempt.clamp(0, 3);
        attempt++;
        await Future<void>.delayed(Duration(seconds: seconds));
      }
    }
  }

  Future<void> _open() async {
    final client =
        widget.connection?.client ??
        DshNativeGatewayClient(
          origin: Uri.parse(widget.session.origin),
          bootstrapPath: widget.session.path,
          allowInsecureLoopback: widget.session.allowInsecureLoopback,
          allowInsecurePrivateNetworkForTesting:
              widget.session.allowInsecurePrivateNetworkForTesting,
        );
    _client = client;
    final hello = await client.initialize();
    if (!hello.contractSupported) {
      if (widget.connection == null) client.close();
      _useWebFallback();
      return;
    }
    final values = await Future.wait<Object>([
      widget.connection?.prepare() ??
          client.negotiate(DshNativeCapabilities.standard()),
      widget.knownSession != null &&
              widget.knownSession!.sessionId == widget.requestedSessionId
          ? Future.value([widget.knownSession!])
          : client.listSessions(),
    ]);
    final negotiation = values[0] as DshNativeNegotiation;
    final sessions = values[1] as List<DshNativeSessionSummary>;
    final selected = chooseNativeDshSession(
      widget.session,
      sessions,
      requestedSessionId: widget.requestedSessionId,
    );
    if (selected == null) {
      if (widget.connection == null) client.close();
      debugPrint(
        'OpenMuse native DSH: session ${widget.requestedSessionId} '
        'is absent from Desktop catalog',
      );
      _useWebFallback();
      return;
    }
    final conversation = DshConversationController(
      client: client,
      ownsClient: widget.connection == null,
      onConnectionFailure: _reportAuthorizationFailure,
      approveSend: _approveSharing,
    );
    final messages = widget.connection?.messages;
    if (messages != null) {
      await messages.ready;
      final cached = messages.read(selected.sessionId);
      if (cached != null) conversation.store.apply(cached);
    }
    if (!mounted) {
      await conversation.dispose();
      return;
    }
    await conversation.start(selected.sessionId, running: selected.running);
    if (!widget.active) conversation.idle();
    if (!mounted) {
      await conversation.dispose();
      return;
    }
    setState(() {
      _conversation = conversation;
      _negotiation = negotiation;
      _failure = null;
    });
    if (messages != null) {
      _cacheChanges = conversation.store.changes.listen((_) {
        if (_firstTranscript != null &&
            conversation.store.snapshot.rows.isNotEmpty) {
          _transcriptVisible();
        }
        _cacheTimer ??= Timer(const Duration(milliseconds: 500), () {
          _cacheTimer = null;
          messages.put(selected.sessionId, conversation.store.cachePage());
        });
      });
    }
    if (conversation.store.snapshot.rows.isNotEmpty) _transcriptVisible();
    final visible = client.trace.start('mobile.conversation_bound');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      visible.end(ok: mounted);
    });
    widget.handle?.attach(conversation, null);
    unawaited(_loadOptions(conversation, selected.sessionId));
    final initialPrompt = widget.initialPrompt?.trim();
    if (initialPrompt != null && initialPrompt.isNotEmpty) {
      try {
        await conversation.send(initialPrompt);
        widget.onInitialPromptConsumed?.call();
      } catch (error) {
        if (error is DshSendDeclined) {
          widget.onInitialPromptDeclined?.call(initialPrompt);
        }
        debugPrint('OpenMuse native DSH prompt: $error');
      }
    }
  }

  Future<bool> _approveSharing(
    DshConversationSnapshot snapshot,
    String text,
  ) async {
    final strings = stringsOf(context);
    DshNativeSessionOptions? options;
    try {
      options = await _client?.sessionOptions(snapshot.sessionId!);
    } on Object {
      // Unknown recipients never inherit an earlier sharing decision.
    }
    if (!mounted) return false;
    final gateway = _conversation?.client.origin;
    final gatewayOrigin =
        gateway != null &&
            {'http', 'https'}.contains(gateway.scheme) &&
            gateway.host.isNotEmpty &&
            gateway.userInfo.isEmpty
        ? gateway.origin
        : null;
    final provider = snapshot.provider ?? options?.defaultModel.provider;
    final model = snapshot.model ?? options?.defaultModel.model;
    final matches =
        options?.models
            .where((value) => value.provider == provider && value.id == model)
            .toList() ??
        [];
    if (gatewayOrigin == null ||
        provider == null ||
        provider.trim().isEmpty ||
        model == null ||
        model.trim().isEmpty ||
        matches.length != 1 ||
        matches.single.providerName.trim().isEmpty ||
        matches.single.name.trim().isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(strings.commonAiSharingTitle()),
          content: Text(strings.commonAiSharingUnknown()),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(strings.commonAiSharingCancel()),
            ),
          ],
        ),
      );
      return false;
    }
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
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
                strings.format('privacy.gateway', {'gateway': gatewayOrigin}),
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
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.commonAiSharingCancel()),
          ),
          FilledButton(
            key: const ValueKey('ai-sharing-allow'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.commonAiSharingAllow()),
          ),
        ],
      ),
    );
    return accepted == true && mounted;
  }

  Future<void> _loadOptions(
    DshConversationController conversation,
    String sessionId,
  ) async {
    try {
      final options = await conversation.client.sessionOptions(sessionId);
      if (!mounted || !identical(_conversation, conversation)) return;
      _options = options;
      widget.handle?.attach(conversation, options);
    } on Object {
      // Older pinned bridge builds can still render and send safely.
    }
  }

  void _useWebFallback({String? failure}) {
    if (!mounted) return;
    setState(() {
      _webFallback = true;
      _failure = failure;
    });
  }

  @override
  void dispose() {
    widget.webPluginStore?.removeListener(_rendererPolicyChanged);
    _firstTranscript?.end(ok: false);
    _cacheTimer?.cancel();
    unawaited(_cacheChanges?.cancel());
    final conversation = _conversation;
    if (conversation != null) {
      widget.connection?.messages.put(
        widget.requestedSessionId ?? conversation.store.snapshot.sessionId!,
        conversation.store.cachePage(),
      );
      widget.handle?.detach(conversation);
      unawaited(conversation.dispose());
    } else {
      if (widget.connection == null) _client?.close();
    }
    unawaited(_cachedStore?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reports = AiContentReportScope.maybeOf(context);
    if (_webFallback) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(stringsOf(context).commonDesktopUpdateNeeded()),
        ),
      );
    }
    final conversation = _conversation;
    final nativeContent = conversation == null && _cachedStore != null
        ? DshConversationSurface(
            store: _cachedStore!,
            onSend: (text, {mode = 'queue'}) async {},
            onCancel: () async {},
            onFallbackRequested: _useWebFallback,
            showHeader: !widget.embedded,
            showComposer: false,
          )
        : conversation == null
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.initialPrompt case final prompt?) ...[
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(prompt),
                  ),
                ],
                const CircularProgressIndicator.adaptive(),
                const SizedBox(height: 12),
                Text(
                  _failure ??
                      (stringsOf(context).mobileConnectingToDesktop46ee792f()),
                ),
              ],
            ),
          )
        : DshConversationSurface(
            store: conversation.store,
            nativeContributions: _negotiation?.contributions ?? const [],
            compatibilityPlugins: _negotiation?.plugins ?? const [],
            onSend: conversation.send,
            onLoadOlder: conversation.loadOlder,
            onCancel: conversation.cancel,
            onReportResponse: reports == null
                ? null
                : (row) => unawaited(
                    showAiContentReport(
                      context: context,
                      client: reports,
                      response: row.text.isEmpty
                          ? stringsOf(context).commonAiReportAttachments()
                          : row.text,
                      provider: conversation.store.snapshot.provider ?? '',
                      model: conversation.store.snapshot.model ?? '',
                    ),
                  ),
            onFallbackRequested: _useWebFallback,
            onQuestionAnswer: (answers) => conversation.client.answerQuestion(
              sessionId: conversation.store.snapshot.sessionId!,
              answers: answers,
            ),
            onLoadWorkspaceChanges: (seq) =>
                conversation.client.workspaceChanges(
                  sessionId: conversation.store.snapshot.sessionId!,
                  seq: seq,
                ),
            onLoadWorkspaceChangePreview: (seq, index) =>
                conversation.client.workspaceChangePreview(
                  sessionId: conversation.store.snapshot.sessionId!,
                  seq: seq,
                  index: index,
                ),
            onOpenWorkspaceChange: (seq, index) =>
                conversation.client.openWorkspaceChangeOnDesktop(
                  sessionId: conversation.store.snapshot.sessionId!,
                  seq: seq,
                  index: index,
                ),
            onOpenPresentedFile: (seq, index, action) async {
              final locate = ResourceLinkRouting.maybeOf(context)?.locate;
              if (locate == null) {
                throw const ResourceFailure('SOURCE_UNAVAILABLE');
              }
              if (action == 'reveal') {
                await conversation.client.openPresentedFile(
                  sessionId: conversation.store.snapshot.sessionId!,
                  seq: seq,
                  index: index,
                  action: action,
                );
              } else {
                await locate(
                  ResourceLocator(
                    owner: 'dsh',
                    kind: 'presented',
                    context: {
                      'sessionId': conversation.store.snapshot.sessionId!,
                      'seq': seq,
                      'index': index,
                    },
                  ),
                );
              }
            },
            showHeader: !widget.embedded,
            showComposer: widget.showComposer,
          );
    final content = conversation == null
        ? nativeContent
        : StreamBuilder<void>(
            stream: conversation.store.changes,
            builder: (context, _) {
              final renderer = _renderer;
              final nativeKeys =
                  (_negotiation?.contributions ??
                          const <DshNativeContribution>[])
                      .map((contribution) => contribution.key)
                      .toSet();
              final needsNativeContribution = conversation.store.snapshot.rows
                  .any(
                    (row) =>
                        row.nativeKey != null &&
                        nativeKeys.contains(row.nativeKey),
                  );
              return !_nativeSurface &&
                      !needsNativeContribution &&
                      !widget.showComposer &&
                      renderer != null &&
                      conversation.store.webProjection()['unsupported'] != true
                  ? DshConversationWebSurface(
                      key: ValueKey((conversation, renderer.version)),
                      renderer: renderer,
                      changes: conversation.store.changes,
                      isCurrent: () =>
                          mounted &&
                          !_nativeSurface &&
                          widget.active &&
                          identical(_conversation, conversation),
                      projection: (_) => {
                        ...conversation.store.webProjection(),
                        'locale': Localizations.localeOf(context).languageCode,
                        'theme': Theme.of(context).brightness.name,
                      },
                      loadOlder: conversation.loadOlder,
                      openLink: (target) async {
                        if (!mounted ||
                            !identical(_conversation, conversation)) {
                          return;
                        }
                        final routing = ResourceLinkRouting.maybeOf(context);
                        final uri = Uri.tryParse(target);
                        if (uri != null &&
                            {'https', 'http'}.contains(uri.scheme)) {
                          await routing?.open(target);
                        } else {
                          await routing?.locate?.call(
                            ResourceLocator(
                              owner: 'dsh',
                              kind: 'path',
                              target: target,
                              context: {
                                'sessionId':
                                    conversation.store.snapshot.sessionId!,
                              },
                            ),
                          );
                        }
                      },
                      onFallback: () {
                        if (mounted) setState(() => _nativeSurface = true);
                      },
                    )
                  : nativeContent;
            },
          );
    return widget.embedded ? content : Scaffold(body: content);
  }
}
