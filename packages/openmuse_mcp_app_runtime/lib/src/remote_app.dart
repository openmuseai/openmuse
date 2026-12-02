import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'remote_app_view.dart';
import 'mcp_resource_source.dart';

/// Explicit developer installation, separate from the production marketplace.
/// Only verified, self-contained UI bytes enter the sandbox. Credentials stay
/// in the Host secure store; the backend owns project authorization.
final class RemoteMcpApp extends ChangeNotifier
    implements
        OpenMusePlugin,
        OpenMuseWorkspaceActionsContributor,
        OpenMuseNavigationContributor,
        OpenMuseMobileWorkbenchContributor,
        OpenMuseMobileNativeDetailContributor,
        OpenMuseResourceSourceContributor {
  RemoteMcpApp._(
    this.definition,
    this.directory,
    this.html,
    this.scope,
    this.readSecret,
    this.writeSecret, {
    this.forwardRequest,
  });
  final Future<Map<String, Object?>> Function(String, Map<String, Object?>)?
  forwardRequest;
  bool _forwardRevoked = false;

  /// An installed App delegated by an authenticated paired Desktop. No backend
  /// credential or endpoint is copied to Mobile. UI is pinned for this grant.
  static RemoteMcpApp paired({
    required Map<String, dynamic> definition,
    required String Function() scope,
    required Future<Map<String, Object?>> Function(String, Map<String, Object?>)
    request,
  }) {
    final html = definition['html'];
    if (html is! String ||
        utf8.encode(html).length > 8 * 1024 * 1024 ||
        sha256.convert(utf8.encode(html)).toString() !=
            definition['uiSha256'] ||
        definition['id'] is! String ||
        !RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(definition['id']) ||
        definition['title'] is! String ||
        definition['uiResourceUri'] is! String ||
        !definition['uiResourceUri'].startsWith('ui://'))
      throw const FormatException('Invalid paired App');
    return RemoteMcpApp._(
      {...definition, 'owner': sha256.convert(utf8.encode(scope())).toString()},
      Directory.systemTemp,
      html,
      scope,
      (_) async => null,
      (_, __) async {},
      forwardRequest: request,
    );
  }

  final Map<String, dynamic> definition;
  final Directory directory;
  final String html;
  final String Function() scope;
  final Future<String?> Function(String) readSecret;
  final Future<void> Function(String, String) writeSecret;
  McpClient? _client;
  int _epoch = 0;
  Future<McpClient>? _connecting;
  String? _connectedScope;
  List<Tool> _tools = [];
  VoidCallback? onOpen;
  Map<String, Object?> _navigationState = const {};
  String? _navigationOwner;
  Map<String, Object?> get navigationState =>
      _navigationOwner == _owner ? _navigationState : const {};

  /// UI-only, account-scoped selection projection, never a server capability.
  void selectNavigation(Map<String, Object?> value) {
    _check(_owner);
    if (value.length > 12 ||
        value.entries.any(
          (e) =>
              !RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{0,39}$').hasMatch(e.key) ||
              !(e.value == null ||
                  e.value is bool ||
                  e.value is num ||
                  e.value is String && (e.value as String).length <= 2048),
        ) ||
        utf8.encode(jsonEncode(value)).length > 4096)
      throw StateError('APP_NAVIGATION_INVALID');
    if (jsonEncode(value) == jsonEncode(_navigationState)) return;
    _navigationState = Map.unmodifiable(value);
    _navigationOwner = _owner;
    notifyListeners();
    onOpen?.call();
  }

  @override
  List<OpenMuseNavigationItem> get navigationItems => [
    OpenMuseNavigationItem(
      id: id,
      title: title,
      icon: definition['navigationIcon'] as String? ?? 'plugin',
      sidebar: (context) => definition['desktopNavigation'] == 1
          ? RemoteMcpAppView(app: this, presentation: 'navigation')
          : ListView(
              children: [
                ListTile(
                  leading: const Icon(Icons.open_in_new, size: 16),
                  title: Text(title),
                  onTap: onOpen,
                ),
              ],
            ),
      onOpenWorkspace: onOpen,
    ),
  ];

  /// Host auditing hook. No arguments, results or credentials are included.
  void Function(String method, String? tool, bool agent)? onRequestCompleted;

  /// Host-owned, explicitly granted public capabilities. Paired clients call
  /// the same owner-scoped route; no backend credential leaves Desktop.
  List<Map<String, Object?>> hostTools = const [];
  Future<Map<String, Object?>> Function(String, Map<String, Object?>)?
  callHostTool;
  String get id => definition['id'] as String;
  String get title => definition['title'] as String;
  @override
  List<ResourceProvider> createResourceSources(ResourceSourceContext context) =>
      [McpDataResourceSource(this, context)];

  /// Native read-only data uses MCP resources; it never replaces reviewed UI.
  Future<Map<String, Object?>> readDataResource(String uri) async {
    if (uri.startsWith('ui:')) throw StateError('APP_RESOURCE_UNDECLARED');
    final owner = _owner, epoch = _epoch;
    _check(owner);
    if (forwardRequest case final forward?) {
      final result = await forward('data/read', {'uri': uri});
      _check(owner);
      if (epoch != _epoch) throw StateError('APP_SESSION_REVOKED');
      if (utf8.encode(jsonEncode(result)).length > 12 * 1024 * 1024)
        throw StateError('APP_RESULT_TOO_LARGE');
      onRequestCompleted?.call('resources/read', null, false);
      return result;
    }
    final client = await _connect();
    _check(owner);
    final declared = await client.listResources();
    if (!declared.resources.any((r) => r.uri == uri))
      throw StateError('APP_RESOURCE_UNDECLARED');
    final result =
        (await client
                .readResource(ReadResourceRequest(uri: uri))
                .timeout(const Duration(seconds: 30)))
            .toJson();
    _check(owner);
    if (epoch != _epoch) throw StateError('APP_SESSION_REVOKED');
    if (utf8.encode(jsonEncode(result)).length > 12 * 1024 * 1024)
      throw StateError('APP_RESULT_TOO_LARGE');
    onRequestCompleted?.call('resources/read', null, false);
    return result;
  }

  String get panelId => '$id.main';
  String get uiUri => definition['uiResourceUri'] as String;
  String get _owner => sha256.convert(utf8.encode(scope())).toString();

  static Future<List<RemoteMcpApp>> load({
    required Directory directory,
    required String Function() scope,
    required Future<String?> Function(String) readSecret,
    required Future<void> Function(String, String) writeSecret,
  }) async {
    final manifest = File('${directory.path}/apps.json');
    if (!await manifest.exists()) return [];
    final entries = jsonDecode(await manifest.readAsString()) as List;
    final result = <RemoteMcpApp>[];
    for (final raw in entries) {
      final d = Map<String, dynamic>.from(raw as Map);
      if (!RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(d['id'] as String) ||
          d['uiResourceUri'] is! String ||
          !('${d['uiResourceUri']}').startsWith('ui://')) {
        throw const FormatException('Invalid remote App identity');
      }
      final endpoint = Uri.parse(d['endpoint'] as String);
      if (endpoint.userInfo.isNotEmpty ||
          endpoint.hasQuery ||
          endpoint.hasFragment ||
          !(endpoint.scheme == 'https' ||
              (endpoint.scheme == 'http' &&
                  const [
                    'localhost',
                    '127.0.0.1',
                    '::1',
                  ].contains(endpoint.host)))) {
        throw const FormatException(
          'Remote App requires HTTPS or development loopback',
        );
      }
      final file = d['uiFile'] as String;
      if (!RegExp(r'^[a-zA-Z0-9._-]+\.html$').hasMatch(file)) {
        throw const FormatException('Invalid reviewed UI file');
      }
      final bytes = await File('${directory.path}/$file').readAsBytes();
      if (bytes.length > 8 * 1024 * 1024 ||
          sha256.convert(bytes).toString() != d['uiSha256']) {
        throw StateError('APP_UI_DIGEST_MISMATCH');
      }
      result.add(
        RemoteMcpApp._(
          d,
          directory,
          utf8.decode(bytes),
          scope,
          readSecret,
          writeSecret,
        ),
      );
    }
    if (result.map((a) => a.id).toSet().length != result.length) {
      throw const FormatException('Duplicate remote App identity');
    }
    return result;
  }

  void _check(String owner) {
    if (_forwardRevoked ||
        _owner != owner ||
        (definition['owner'] != null && definition['owner'] != owner)) {
      throw StateError('APP_ACCOUNT_SCOPE_REVOKED');
    }
  }

  Future<McpClient> _connect() async {
    final owner = _owner;
    _check(owner);
    if (_client != null && _connectedScope == owner) return _client!;
    if (_connecting != null) return _connecting!;
    final connecting = _open(owner, _epoch);
    _connecting = connecting;
    try {
      return await connecting;
    } finally {
      _connecting = null;
    }
  }

  Future<McpClient> _open(String owner, int epoch) async {
    _check(owner);
    final key = 'openmuse.remote-app.$id.$owner';
    Future<String?> readCredential() async {
      try {
        return await readSecret(key);
      } on Object {
        throw StateError('APP_CREDENTIAL_READ_FAILED');
      }
    }

    var token = await readCredential();
    final bootstrap = File('${directory.path}/$id.token');
    if (token == null && await bootstrap.exists()) {
      final candidate = (await bootstrap.readAsString()).trim();
      _check(owner);
      if (candidate.isEmpty || candidate.contains('\n'))
        throw StateError('APP_CREDENTIAL_INVALID');
      try {
        await writeSecret(key, candidate);
      } on Object {
        throw StateError('APP_CREDENTIAL_WRITE_FAILED');
      }
      _check(owner);
      // Verify durable secure storage before consuming the one-time import.
      token = await readCredential();
      if (token != candidate) throw StateError('APP_CREDENTIAL_STORAGE_FAILED');
      definition['owner'] = owner;
      final profiles = File('${directory.path}/apps.json');
      final list = jsonDecode(await profiles.readAsString()) as List;
      for (final d in list) {
        if (d['id'] == id) d['owner'] = owner;
      }
      await profiles.writeAsString(jsonEncode(list), flush: true);
      await bootstrap.delete();
    }
    if (token == null) throw StateError('APP_CREDENTIAL_REQUIRED');
    _check(owner);
    final client = McpClient(
      const Implementation(name: 'OpenMuse remote App Host', version: '0.1.0'),
      options: const McpClientOptions(protocol: McpProtocol.require2026),
    );
    try {
      await client
          .connect(
            StreamableHttpClientTransport(
              Uri.parse(definition['endpoint'] as String),
              opts: StreamableHttpClientTransportOptions(
                requestInit: {
                  'headers': {'Authorization': 'Bearer $token'},
                },
              ),
            ),
          )
          .timeout(const Duration(seconds: 20));
      _check(owner);
      final tools = (await client.listTools()).tools;
      if (tools.any(
        (t) =>
            t.name.startsWith('host_versions_') ||
            t.name == 'openmuse_navigation_select',
      )) {
        throw StateError('APP_RESERVED_TOOL_NAMESPACE');
      }
      if (!tools.any(
        (t) =>
            (t.toJson()['_meta'] as Map?)?['ui'] is Map &&
            ((t.toJson()['_meta'] as Map)['ui'] as Map)['resourceUri'] == uiUri,
      )) {
        throw StateError('APP_ENTRY_NOT_DISCOVERED');
      }
      final resource = (await client.readResource(
        ReadResourceRequest(uri: uiUri),
      )).toJson();
      final contents = resource['contents'] as List;
      if (contents.length != 1 ||
          contents.single['uri'] != uiUri ||
          contents.single['mimeType'] != 'text/html;profile=mcp-app' ||
          contents.single['text'] is! String ||
          sha256
                  .convert(utf8.encode(contents.single['text'] as String))
                  .toString() !=
              definition['uiSha256']) {
        throw StateError('APP_REMOTE_UI_DIGEST_MISMATCH');
      }
      _check(owner);
      if (epoch != _epoch) throw StateError('APP_SESSION_REVOKED');
      _tools = tools;
      _connectedScope = owner;
      _client = client;
      return client;
    } catch (_) {
      await client.close();
      rethrow;
    }
  }

  bool _visible(Tool tool, bool agent) {
    final ui = (tool.toJson()['_meta'] as Map?)?['ui'];
    final visibility = ui is Map ? ui['visibility'] : null;
    return visibility == null ||
        (visibility is List && visibility.contains(agent ? 'model' : 'app'));
  }

  bool _visibleHostTool(Map<String, Object?> tool, bool agent) {
    final meta = tool['_meta'];
    final ui = meta is Map ? meta['ui'] : null;
    final visibility = ui is Map ? ui['visibility'] : null;
    return visibility == null ||
        (visibility is List && visibility.contains(agent ? 'model' : 'app'));
  }

  Future<Map<String, Object?>> request(
    String method,
    Map<String, Object?> params, {
    bool agent = false,
  }) async {
    final owner = _owner, epoch = _epoch;
    _check(owner);
    if (forwardRequest case final forward?) {
      if (agent) throw StateError('APP_AGENT_FORWARD_UNAVAILABLE');
      if (!const {
        'tools/list',
        'tools/call',
        'resources/list',
        'resources/read',
      }.contains(method))
        throw StateError('APP_METHOD_UNAVAILABLE');
      final result = await forward(method, params);
      _check(owner);
      if (epoch != _epoch) throw StateError('APP_SESSION_REVOKED');
      if (utf8.encode(jsonEncode(result)).length > 12 * 1024 * 1024)
        throw StateError('APP_RESULT_TOO_LARGE');
      onRequestCompleted?.call(method, params['name'] as String?, agent);
      return result;
    }
    if (method == 'tools/call' &&
        params['name'] == 'openmuse_navigation_select') {
      if (agent || definition['desktopNavigation'] != 1)
        throw StateError('APP_TOOL_NOT_VISIBLE');
      selectNavigation(
        Map<String, Object?>.from(params['arguments'] as Map? ?? {}),
      );
      return {
        'content': <Object?>[],
        'structuredContent': {'selected': true},
      };
    }
    final client = await _connect();
    _check(owner);
    Object? result;
    switch (method) {
      case 'tools/list':
        result = {
          'tools': [
            ..._tools.where((t) => _visible(t, agent)).map((t) => t.toJson()),
            ...hostTools.where((tool) => _visibleHostTool(tool, agent)),
          ],
        };
      case 'tools/call':
        final name = params['name'];
        if (hostTools.any((t) => t['name'] == name)) {
          final tool = hostTools.singleWhere((t) => t['name'] == name);
          if (!_visibleHostTool(tool, agent))
            throw StateError('APP_TOOL_NOT_VISIBLE');
          final arguments = Map<String, Object?>.from(
            params['arguments'] as Map? ?? {},
          );
          result = await callHostTool!(name as String, arguments);
          break;
        }
        final tool = _tools.singleWhere(
          (t) => t.name == name,
          orElse: () => throw StateError('APP_TOOL_UNDECLARED'),
        );
        if (!_visible(tool, agent)) throw StateError('APP_TOOL_NOT_VISIBLE');
        final arguments = Map<String, dynamic>.from(
          params['arguments'] as Map? ?? {},
        );
        tool.inputSchema.validate(arguments);
        result =
            (await client
                    .callTool(
                      CallToolRequest(
                        name: name as String,
                        arguments: arguments,
                      ),
                    )
                    .timeout(const Duration(seconds: 90)))
                .toJson();
      case 'resources/list':
        result = (await client.listResources()).toJson();
      case 'resources/read':
        if (params['uri'] != uiUri) throw StateError('APP_RESOURCE_UNDECLARED');
        // Use the reviewed local UI, never replace it with remote executable bytes.
        result = {
          'contents': [
            {
              'uri': uiUri,
              'mimeType': 'text/html;profile=mcp-app',
              'text': html,
            },
          ],
        };
      default:
        throw UnsupportedError('APP_METHOD_UNAVAILABLE');
    }
    _check(owner);
    if (epoch != _epoch) throw StateError('APP_SESSION_REVOKED');
    if (utf8.encode(jsonEncode(result)).length > 8 * 1024 * 1024)
      throw StateError('APP_RESULT_TOO_LARGE');
    onRequestCompleted?.call(method, params['name'] as String?, agent);
    return Map<String, Object?>.from(result as Map);
  }

  Future<void> closeSession() async {
    if (forwardRequest != null) _forwardRevoked = true;
    _epoch++;
    _navigationState = const {};
    _navigationOwner = null;
    notifyListeners();
    final client = _client;
    _client = null;
    _tools = [];
    _connectedScope = null;
    await client?.close();
  }

  @override
  OpenMusePluginDescriptor get descriptor => OpenMusePluginDescriptor(
    id: id,
    name: title,
    version: definition['version'] as String? ?? '0.1.0',
    runtime: OpenMusePluginRuntime.webView,
    activationEvents: const ['onStartup'],
    panels: [
      OpenMusePanelContribution(
        id: panelId,
        region: OpenMuseSurfaceRegion.rightSidebar,
      ),
    ],
  );
  @override
  Future<void> activate(OpenMusePluginContext context) async {}
  @override
  Future<void> deactivate() => closeSession();
  @override
  Widget buildEditor(BuildContext context, OpenMuseResource resource) =>
      RemoteMcpAppView(app: this);
  @override
  Widget buildPanel(BuildContext context, String panelId) =>
      RemoteMcpAppView(app: this);
  @override
  Widget buildMobileDetail(BuildContext context) => RemoteMcpAppView(app: this);
  @override
  List<Widget> buildWorkspaceActions(BuildContext context) => [
    TextButton.icon(
      icon: const Icon(Icons.account_tree_outlined, size: 18),
      label: Text(title),
      onPressed: () {
        if (onOpen != null) {
          onOpen!();
          return;
        }
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ResourceLinkRouting.capture(
              context,
              Scaffold(
                appBar: AppBar(title: Text(title)),
                body: RemoteMcpAppView(app: this),
              ),
            ),
          ),
        );
      },
    ),
  ];
  @override
  OpenMuseWorkbenchCard get workbenchCard =>
      OpenMuseWorkbenchCard(title: title, summary: '已安装 · 点击打开');
  @override
  Listenable get workbenchChanges => this;
  @override
  List<Map<String, Object?>> buildWorkbenchPreview() => [
    {
      'version': 'v0.9',
      'createSurface': {
        'surfaceId': 'main',
        'catalogId':
            'https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json',
      },
    },
    {
      'version': 'v0.9',
      'updateComponents': {
        'surfaceId': 'main',
        'components': [
          {'id': 'root', 'component': 'Text', 'text': '$title · 点击打开插件工作台'},
        ],
      },
    },
  ];
  @override
  String buildMobileDetailDocument(Brightness brightness) => html;
  @override
  Future<Object?> handleMobileDetailRequest(String method, Object? arguments) =>
      request(method, Map<String, Object?>.from(arguments as Map? ?? {}));
}

/// The Agent sees only installed Apps, their discovered schemas and results.
/// Business tools, projects and release state remain owned by each plugin.
final class RemoteMcpAppsRouter {
  RemoteMcpAppsRouter(this.apps);
  final List<RemoteMcpApp> apps;
  Future<Map<String, Object?>> call(
    String name,
    Map<String, Object?> args,
  ) async {
    if (name == 'apps_list')
      return _result({
        'apps': [
          for (final a in apps)
            {'id': a.id, 'title': a.title, 'uiResourceUri': a.uiUri},
        ],
      });
    final app = apps.singleWhere((a) => a.id == args['appId']);
    if (name == 'apps_open') {
      app.onOpen?.call();
      return _result({'opened': app.id});
    }
    if (name == 'apps_tools_list')
      return _result(await app.request('tools/list', {}, agent: true));
    if (name == 'apps_call_tool')
      return app.request('tools/call', {
        'name': args['name'],
        'arguments': args['arguments'] ?? {},
      }, agent: true);
    throw UnsupportedError('APP_ROUTER_METHOD_UNAVAILABLE');
  }

  Map<String, Object?> _result(Map<String, Object?> data) => {
    'content': [
      {'type': 'text', 'text': jsonEncode(data)},
    ],
    'structuredContent': data,
  };
}
