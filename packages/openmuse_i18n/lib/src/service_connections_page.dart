import 'package:flutter/material.dart';

import 'client_runtime.dart';
import 'controller.dart';

/// Reads and refreshes the same verified runtime used by credential adapters.
/// It never rebinds an active session, changes trust roots, or restarts the app.
final class OpenMuseServiceConnectionsPage extends StatefulWidget {
  const OpenMuseServiceConnectionsPage({super.key});

  @override
  State<OpenMuseServiceConnectionsPage> createState() =>
      _OpenMuseServiceConnectionsPageState();
}

final class _OpenMuseServiceConnectionsPageState
    extends State<OpenMuseServiceConnectionsPage> {
  bool _checking = false;
  bool _checked = false;

  Future<void> _refresh(OpenMuseClientRuntime runtime) async {
    if (_checking) return;
    setState(() => _checking = true);
    await runtime.refresh();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _checked = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final runtime = OpenMuseRuntimeHost.maybeOf(context);
    final available = runtime?.client.bundle.discoveryUris.isNotEmpty == true;
    final status = _checking
        ? s.commonCheckingConfig()
        : runtime?.lastError != null && _checked
        ? s.commonConfigCheckFailed()
        : runtime?.pendingRestart != null
        ? s.commonConfigNextLaunch()
        : !available
        ? s.commonConfigBundled()
        : _checked
        ? s.commonConfigLatest()
        : null;
    return Scaffold(
      appBar: AppBar(title: Text(s.commonServiceConnections())),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(s.commonConfigAbout()),
          const SizedBox(height: 24),
          Card(
            child: ListTile(
              key: const ValueKey('service-check-config'),
              leading: _checking
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync_outlined),
              title: Text(s.commonCheckConfig()),
              subtitle: status == null
                  ? null
                  : Semantics(liveRegion: true, child: Text(status)),
              onTap: !available || _checking ? null : () => _refresh(runtime!),
            ),
          ),
        ],
      ),
    );
  }
}
