import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'local_settings.dart';
import 'mcp_market.dart';
import 'workspace_controller.dart';

/// Optional binary distributions supply their own adapters. The standard Host
/// has no dependency on their document models, native libraries or sources.
abstract interface class DesktopPluginAssembly {
  Set<String> get pluginIds;
  Future<void> registerInstalled(McpMarketEntry entry);
  Future<void> restoreBundled();
}

typedef DesktopPluginAssemblyFactory =
    DesktopPluginAssembly Function(DesktopPluginAssemblyContext context);

final class DesktopPluginAssemblyContext {
  const DesktopPluginAssemblyContext({
    required this.registry,
    required this.receipts,
    required this.settings,
    required this.workspace,
  });
  final OpenMusePluginRegistry registry;
  final McpRegistryMarket receipts;
  final OpenMuseLocalSettings settings;
  final LocalWorkspaceController workspace;
}
