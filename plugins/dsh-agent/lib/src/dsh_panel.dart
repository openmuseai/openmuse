import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

import 'dsh_sidecar.dart';
import 'dsh_web_view.dart';
import 'managed_model.dart';
import 'plugin_interaction.dart';

final class DshPanel extends StatefulWidget {
  const DshPanel({
    super.key,
    required this.supervisor,
    required this.desktopInteraction,
    required this.activeMount,
    required this.onActivateWorkspace,
    required this.onOpenResource,
  });
  final DshSidecarSupervisor supervisor;
  final ValueNotifier<PluginInteraction?> desktopInteraction;
  final ValueListenable<String?> activeMount;
  final Future<void> Function(String path) onActivateWorkspace;
  final Future<void> Function(DshResourceOpenMessage request) onOpenResource;

  @override
  State<DshPanel> createState() => _DshPanelState();
}

final class _DshPanelState extends State<DshPanel> {
  int _reloadToken = 0;
  bool _approving = false;
  String? _approvalError;

  Future<void> _enableManaged() async {
    setState(() {
      _approving = true;
      _approvalError = null;
    });
    try {
      await widget.supervisor.approveManagedModel();
    } on Object catch (error) {
      if (mounted)
        setState(
          () => _approvalError = error is ManagedModelFailure
              ? error.code
              : 'MODEL_SERVICE_UNAVAILABLE',
        );
    } finally {
      if (mounted) setState(() => _approving = false);
    }
  }

  @override
  void initState() {
    super.initState();
    widget.desktopInteraction.addListener(_presentDesktopInteraction);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _presentDesktopInteraction(),
    );
    Future<void>.microtask(_start);
  }

  @override
  void didUpdateWidget(covariant DshPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.desktopInteraction != widget.desktopInteraction) {
      oldWidget.desktopInteraction.removeListener(_presentDesktopInteraction);
      widget.desktopInteraction.addListener(_presentDesktopInteraction);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _presentDesktopInteraction(),
      );
    }
  }

  void _presentDesktopInteraction() {
    if (!mounted) return;
    final interaction = widget.desktopInteraction.value;
    if (interaction == null) return;
    widget.desktopInteraction.value = null;
    unawaited(showPluginInteraction(context, interaction));
  }

  @override
  void dispose() {
    widget.desktopInteraction.removeListener(_presentDesktopInteraction);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paneMenu = OpenMuseSurfaceChrome.trailingOf(context);
    return ListenableBuilder(
      listenable: Listenable.merge([widget.supervisor, widget.activeMount]),
      builder: (context, _) => ColoredBox(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xff202228)
            : const Color(0xfffbfbfc),
        child: Stack(
          children: [
            Column(
              children: [
                if (widget.supervisor.managedWallet case final wallet?)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 42, 8),
                    child: Text(
                      stringsOf(context).dshManagedWallet(
                        plan: wallet.plan,
                        available: displayManagedPoints(wallet.available),
                        reserved: displayManagedPoints(wallet.reserved),
                      ),
                    ),
                  ),
                Expanded(
                  child: !widget.supervisor.aiSharingAllowed
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  stringsOf(
                                    context,
                                  ).format('dsh.ai.data.sharing'),
                                  style: Theme.of(context).textTheme.titleLarge,
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  stringsOf(context).format(
                                    'dsh.your.messages.attachments.and.file.content.you.ask.the.assistant',
                                  ),
                                ),
                                const SizedBox(height: 20),
                                FilledButton(
                                  key: const ValueKey('allow-ai-sharing'),
                                  onPressed: () {
                                    widget.supervisor.allowAiSharing();
                                    unawaited(_start());
                                  },
                                  child: Text(
                                    stringsOf(
                                      context,
                                    ).format('dsh.allow.ai.sharing'),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : widget.supervisor.managedQuote != null &&
                            !widget.supervisor.managedApproved
                      ? _ManagedConsent(
                          quote: widget.supervisor.managedQuote!,
                          busy: _approving,
                          error: _approvalError,
                          approve: _enableManaged,
                        )
                      : _PanelBody(
                          supervisor: widget.supervisor,
                          activeMountPath: widget.activeMount.value,
                          onActivateWorkspace: widget.onActivateWorkspace,
                          onOpenResource: widget.onOpenResource,
                          reloadToken: _reloadToken,
                        ),
                ),
              ],
            ),
            if (paneMenu != null) Positioned(top: 4, right: 4, child: paneMenu),
          ],
        ),
      ),
    );
  }

  Future<void> _start() async {
    try {
      await widget.supervisor.ensureStarted();
    } catch (_) {
      // State and redacted diagnostics remain inside the plugin panel.
    }
  }
}

final class _ManagedConsent extends StatelessWidget {
  const _ManagedConsent({
    required this.quote,
    required this.busy,
    required this.error,
    required this.approve,
  });
  final ManagedQuote quote;
  final bool busy;
  final String? error;
  final VoidCallback approve;

  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    final points = displayManagedPoints(quote.budget);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(quote.title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              Text(strings.dshManagedConsent(points: points)),
              const SizedBox(height: 8),
              SelectableText(quote.notice.toString()),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(strings.dshManagedUnavailable()),
              ],
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey('enable-managed-ai'),
                onPressed: busy ? null : approve,
                child: Text(strings.dshManagedEnable()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _PanelBody extends StatelessWidget {
  const _PanelBody({
    required this.supervisor,
    required this.activeMountPath,
    required this.onActivateWorkspace,
    required this.onOpenResource,
    required this.reloadToken,
  });
  final DshSidecarSupervisor supervisor;
  final String? activeMountPath;
  final Future<void> Function(String path) onActivateWorkspace;
  final Future<void> Function(DshResourceOpenMessage request) onOpenResource;
  final int reloadToken;

  @override
  Widget build(BuildContext context) {
    if (supervisor.state == DshSidecarState.ready) {
      return DshWebView(
        key: ValueKey<String>(supervisor.endpoint.toString()),
        url: supervisor.endpoint!,
        activeMountPath: activeMountPath,
        onActivateWorkspace: onActivateWorkspace,
        onOpenResource: onOpenResource,
        reloadToken: reloadToken,
        requestedSession: supervisor.requestedSession,
        requestedPanel: supervisor.requestedPanel,
        onNavigation: supervisor.selectNavigation,
      );
    }
    if (supervisor.state == DshSidecarState.starting ||
        supervisor.state == DshSidecarState.stopped) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
      child: Align(
        alignment: Alignment.topLeft,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Theme.of(context).dividerColor),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Agent 可选组件',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                _friendlyError(context, supervisor.lastError) ??
                    'DSH sidecar 未能自动启动。',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () =>
                    context.findAncestorStateOfType<_DshPanelState>()?._start(),
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xff2f6de1),
                  padding: EdgeInsets.zero,
                ),
                child: const Text('重试启动'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String? _friendlyError(BuildContext context, Object? error) {
  if (error == null) return null;
  if (error is ManagedModelFailure)
    return switch (error.code) {
      'SIGN_IN_REQUIRED' => stringsOf(context).dshManagedSignIn(),
      'MODEL_DISABLED' => stringsOf(context).dshManagedDisabled(),
      _ => stringsOf(context).dshManagedUnavailable(),
    };
  return error.toString().replaceFirst(
    RegExp(r'^(Bad state|StateError):\s*'),
    '',
  );
}
