import 'package:flutter/material.dart';

import 'client_runtime.dart';
import 'controller.dart';
import 'region_bootstrap.dart';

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
    final country = OpenMuseServiceCountryScope.maybeOf(context);
    final checked = runtime?.lastChecked;
    final colors = Theme.of(context).colorScheme;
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
          if (country != null) ...[
            const SizedBox(height: 24),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(17),
                ),
                child: Icon(
                  Icons.cloud_outlined,
                  color: colors.onPrimaryContainer,
                  size: 26,
                ),
              ),
            ),
            const SizedBox(height: 17),
            Text(
              s.mobileKeepConnected(),
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 10),
            Text(
              s.mobileConnectionInfo(),
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            Card(
              child: Column(
                children: [
                  ListTile(
                    minTileHeight: 60,
                    title: Text(s.commonServiceRegion()),
                    trailing: Text(country.region.label(s.locale)),
                  ),
                  const Divider(height: 1, indent: 16, endIndent: 16),
                  ListTile(
                    minTileHeight: 60,
                    title: Text(s.mobileLastCheck()),
                    trailing: Text(
                      checked == null
                          ? '—'
                          : MaterialLocalizations.of(context).formatTimeOfDay(
                              TimeOfDay.fromDateTime(checked),
                              alwaysUse24HourFormat:
                                  MediaQuery.alwaysUse24HourFormatOf(context),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ] else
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
          if (country != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                s.mobileConnectionNext(),
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }
}
