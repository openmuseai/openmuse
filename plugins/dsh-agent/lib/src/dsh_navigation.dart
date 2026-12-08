import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'dsh_sidecar.dart';
import 'dsh_web_view.dart';

/// The original DSH SidebarRoot and workspace plugin own every list/action.
/// This adapter owns consent, lifecycle and the Host's in-flow slot only.
final class DshNavigation extends StatefulWidget {
  const DshNavigation({
    super.key,
    required this.supervisor,
    required this.activeMount,
    required this.onActivateWorkspace,
    required this.onOpenResource,
  });
  final DshSidecarSupervisor supervisor;
  final ValueListenable<String?> activeMount;
  final Future<void> Function(String path) onActivateWorkspace;
  final Future<void> Function(DshResourceOpenMessage request) onOpenResource;
  @override
  State<DshNavigation> createState() => _DshNavigationState();
}

final class _DshNavigationState extends State<DshNavigation> {
  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    if (!widget.supervisor.aiSharingAllowed) return;
    try {
      await widget.supervisor.ensureStarted();
    } catch (_) {
      /* Show real state and retry below. */
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.supervisor, widget.activeMount]),
    builder: (context, _) {
      if (!widget.supervisor.aiSharingAllowed) {
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            stringsOf(
              context,
            ).format('agent.confirm.ai.data.sharing.in.the.agent.pane'),
          ),
        );
      }
      final endpoint = widget.supervisor.endpoint;
      if (widget.supervisor.state == DshSidecarState.ready &&
          endpoint != null) {
        return DshWebView(
          key: ValueKey('dsh.original-sidebar.$endpoint'),
          url: endpoint,
          presentation: 'navigation',
          activeMountPath: widget.activeMount.value,
          requestedSession: widget.supervisor.requestedSession,
          requestedPanel: widget.supervisor.requestedPanel,
          onNavigation: widget.supervisor.selectNavigation,
          onActivateWorkspace: widget.onActivateWorkspace,
          onOpenResource: widget.onOpenResource,
          reloadToken: 0,
        );
      }
      if (widget.supervisor.state == DshSidecarState.failed ||
          widget.supervisor.state == DshSidecarState.configurationRequired) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                stringsOf(
                  context,
                ).format('agent.unable.to.connect.to.dsh.sidebar'),
              ),
              TextButton(
                onPressed: _start,
                child: Text(stringsOf(context).format('mobile.retry.4c2e361c')),
              ),
            ],
          ),
        );
      }
      return const Center(
        child: SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    },
  );
}
