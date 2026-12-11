import 'dart:async';
import 'package:flutter/material.dart';
import 'package:openmuse_dsh_plugin/openmuse_dsh_plugin.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'bridge.dart';
import 'loopback.dart';

Widget buildDshCarrier(RemoteAgentFrontendBridge bridge) =>
    _NativeCarrier(bridge: bridge);

final class _NativeCarrier extends StatefulWidget {
  const _NativeCarrier({required this.bridge});
  final RemoteAgentFrontendBridge bridge;
  @override
  State<_NativeCarrier> createState() => _NativeCarrierState();
}

final class _NativeCarrierState extends State<_NativeCarrier> {
  DshFrontendLoopback? _server;
  Object? _error;
  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      final server = await DshFrontendLoopback.start(widget.bridge);
      if (!mounted) {
        await server.close();
        return;
      }
      setState(() => _server = server);
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void dispose() {
    unawaited(_server?.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null)
      return Center(
        child: Text(stringsOf(context).commonRemoteAgentUnavailable()),
      );
    final server = _server;
    if (server == null) return const Center(child: CircularProgressIndicator());
    return DshWebView(
      url: server.launchUrl,
      activeMountPath: null,
      onActivateWorkspace: (_) async {},
      onOpenResource: (_) async {},
      reloadToken: 0,
    );
  }
}
