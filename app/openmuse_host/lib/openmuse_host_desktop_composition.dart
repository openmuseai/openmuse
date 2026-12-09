/// Public composition API for optional Desktop distributions. Product domain
/// implementations stay in their own packages; the standard Host imports none.
library;

export 'src/host/desktop_plugin_assembly.dart';
export 'src/host/local_settings.dart' show OpenMuseLocalSettings;
export 'src/host/mcp_market.dart' show McpMarketEntry, McpRegistryMarket;
export 'src/host/workspace_controller.dart' show LocalWorkspaceController;
