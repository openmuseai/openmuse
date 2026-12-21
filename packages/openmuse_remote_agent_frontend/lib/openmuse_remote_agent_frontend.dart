library;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'src/bridge.dart';
import 'src/carrier_stub.dart'
    if (dart.library.io) 'src/carrier_io.dart'
    if (dart.library.js_interop) 'src/carrier_web.dart';

export 'src/bridge.dart';

typedef DshFrontendCarrierBuilder =
    Widget Function(BuildContext context, RemoteAgentFrontendBridge bridge);

/// Desktop/Web carrier of the pinned native DSH conversation and composer.
/// Mobile intentionally continues to use RemoteAgentConversation.
final class RemoteAgentDshConversation extends StatefulWidget {
  const RemoteAgentDshConversation({
    super.key,
    required this.controller,
    this.showComposer = true,
    this.carrierBuilder,
    this.onOpenArtifact,
    this.onDownloadArtifact,
  });
  final RemoteAgentController controller;
  final bool showComposer;
  final Future<void> Function(TaskArtifact)? onOpenArtifact, onDownloadArtifact;
  final DshFrontendCarrierBuilder? carrierBuilder;
  @override
  State<RemoteAgentDshConversation> createState() =>
      _RemoteAgentDshConversationState();
}

final class _RemoteAgentDshConversationState
    extends State<RemoteAgentDshConversation> {
  late RemoteAgentFrontendBridge _bridge;
  late final AppLifecycleListener _lifecycle;
  bool _pageVisible = false;
  static bool _licensesRegistered = false;
  TaskArtifact _artifact(String ref) {
    final controller = widget.controller;
    for (final row in controller.transcriptEvents) {
      if (row['method'] != 'artifact.ready' || row['seq'] is! int) continue;
      final file = controller.artifactAt(row['seq'] as int);
      if (file != null && file.ref == ref) return file;
    }
    throw StateError('CLOUD_RESOURCE_NOT_FOUND');
  }

  void _createBridge() {
    if (!_licensesRegistered) {
      _licensesRegistered = true;
      LicenseRegistry.addLicense(() async* {
        final notices = await rootBundle.loadString(
          'packages/openmuse_remote_agent_frontend/assets/LICENSES.txt',
        );
        yield LicenseEntryWithLineBreaks(['DSH frontend'], notices);
      });
    }
    _bridge = RemoteAgentFrontendBridge(
      controller: widget.controller,
      canCompose: widget.showComposer,
      language: () => Localizations.localeOf(context).languageCode,
      appearance: () =>
          Theme.of(context).brightness == Brightness.dark ? 'dark' : 'light',
      unavailableLabel: () => stringsOf(context).commonRemoteAgentUnavailable(),
      resourceLabel: () => stringsOf(context).commonCloudName(),
      retryLabel: () => stringsOf(context).commonRemoteAgentRetry(),
      approve: (recipient) => approveRemoteAgentSend(
        context,
        recipient,
        budgetMicropoints: widget.controller.budgetMicropoints,
        tokenPricing: widget.controller.tokenPricing,
        noticeUrl: widget.controller.modelNotice,
      ),
      downloadResource: widget.onDownloadArtifact == null
          ? null
          : (resource) => widget.onDownloadArtifact!(_artifact(resource)),
      openResource: (resource) async {
        if (widget.onOpenArtifact case final open?) {
          return open(_artifact(resource));
        }
        final task = widget.controller.selectedTask;
        final data = await widget.controller.preview(resource);
        if (!mounted || widget.controller.selectedTask != task) return;
        final preview = data['preview'] as Map?;
        await showDialog<void>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(stringsOf(context).commonCloudDocument()),
            content: SingleChildScrollView(
              child: SelectableText(
                (preview?['text'] ??
                        (data['paragraphs'] as List?)?.join('\n\n') ??
                        data['text'] ??
                        '')
                    .toString(),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: Text(MaterialLocalizations.of(dialog).closeButtonLabel),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  void initState() {
    super.initState();
    _createBridge();
    _lifecycle = AppLifecycleListener(onStateChange: _visibility);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pageVisible = TickerMode.valuesOf(context).enabled;
    _visibility(WidgetsBinding.instance.lifecycleState);
    _bridge.refreshPresentation();
  }

  void _visibility(AppLifecycleState? state) =>
      widget.controller.setTaskViewVisible(
        _pageVisible &&
            (state == null ||
                state == AppLifecycleState.resumed ||
                state == AppLifecycleState.inactive),
      );
  @override
  void didUpdateWidget(RemoteAgentDshConversation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.revokePendingSend();
      oldWidget.controller.setTaskViewVisible(false);
      _bridge.dispose();
      _createBridge();
      _visibility(WidgetsBinding.instance.lifecycleState);
    }
    _bridge.canCompose = widget.showComposer;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.controller.revokePendingSend();
    widget.controller.setTaskViewVisible(false);
    _bridge.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) => Column(
      children: [
        if (widget.controller.loading) const LinearProgressIndicator(),
        if (widget.controller.availabilityMessage(stringsOf(context))
            case final message?)
          MaterialBanner(
            content: Text(message),
            actions: [
              TextButton(
                onPressed: widget.controller.load,
                child: Text(stringsOf(context).commonRemoteAgentRetry()),
              ),
            ],
          ),
        Expanded(
          child: KeyedSubtree(
            key: ObjectKey(_bridge),
            child:
                widget.carrierBuilder?.call(context, _bridge) ??
                buildDshCarrier(_bridge),
          ),
        ),
      ],
    ),
  );
}
