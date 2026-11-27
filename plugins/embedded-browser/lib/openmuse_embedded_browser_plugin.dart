import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:muse_embedded_browser/muse_embedded_browser.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

/// Host adapter: the browser runtime itself has no Host or SDK dependency.
final class OpenMuseEmbeddedBrowserPlugin extends ChangeNotifier
    implements
        OpenMusePlugin,
        OpenMuseToolContributor,
        OpenMuseMobileWorkbenchContributor,
        OpenMuseMobileNativeDetailContributor {
  OpenMuseEmbeddedBrowserPlugin({EmbeddedBrowser? browser})
    : browser = browser ?? EmbeddedBrowser();
  final EmbeddedBrowser browser;
  final tasks = <String, ({String caller, Map<String, Object?> state})>{};
  @override
  OpenMusePluginDescriptor get descriptor => const OpenMusePluginDescriptor(
    id: 'io.openmuse/browser',
    name: 'Muse Browser',
    version: '0.2.0',
    runtime: OpenMusePluginRuntime.builtIn,
    activationEvents: ['onStartup'],
    permissions: {'network.browser'},
    panels: [
      OpenMusePanelContribution(
        id: 'browser.tasks',
        region: OpenMuseSurfaceRegion.rightSidebar,
      ),
    ],
  );
  @override
  OpenMuseWorkbenchCard get workbenchCard => const OpenMuseWorkbenchCard(
    title: 'Muse Browser',
    summary: 'Agent 浏览任务与用户接管',
    height: OpenMuseWidgetHeight.small,
  );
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
          {
            'id': 'root',
            'component': 'Column',
            'children': ['status'],
          },
          {
            'id': 'status',
            'component': 'Text',
            'text': '${tasks.length} 个浏览任务 · 点击打开',
          },
        ],
      },
    },
  ];
  @override
  Widget buildMobileDetail(BuildContext context) =>
      SafeArea(child: _BrowserPanel(plugin: this));
  @override
  String buildMobileDetailDocument(Brightness brightness) =>
      '<!doctype html><p>请使用原生浏览器表面。</p>';
  @override
  Future<Object?> handleMobileDetailRequest(
    String method,
    Object? arguments,
  ) async => throw UnsupportedError('Native browser surface required');
  static const actions = [
    'create',
    'navigate',
    'back',
    'forward',
    'reload',
    'snapshot',
    'click',
    'fill',
    'select',
    'focus',
    'hover',
    'wait',
    'press',
    'type',
    'scroll',
    'read',
    'screenshot',
    'status',
    'handoff',
    'close',
  ];
  Map<String, Object?> properties(String action) => {
    if (action != 'create') 'taskId': {'type': 'string', 'maxLength': 100},
    if (action == 'navigate') 'url': {'type': 'string', 'maxLength': 8192},
    if ([
      'click',
      'fill',
      'select',
      'focus',
      'hover',
      'wait',
    ].contains(action)) ...{
      'ref': {'type': 'string', 'maxLength': 200},
      'selector': {'type': 'string', 'maxLength': 2000},
    },
    if (['fill', 'type'].contains(action))
      'text': {'type': 'string', 'maxLength': 16000},
    if (action == 'select') 'value': {'type': 'string', 'maxLength': 2000},
    if (action == 'press') 'key': {'type': 'string', 'maxLength': 200},
    if (action == 'wait') ...{
      'state': {
        'type': 'string',
        'enum': ['attached', 'detached', 'visible', 'hidden'],
      },
      'timeout': {'type': 'integer', 'minimum': 1, 'maximum': 10000},
    },
    if (action == 'read') ...{
      'selector': {'type': 'string', 'maxLength': 2000},
      'limit': {'type': 'integer', 'minimum': 1, 'maximum': 100},
    },
    if (action == 'scroll') ...{
      'dx': {'type': 'number', 'minimum': -10000, 'maximum': 10000},
      'dy': {'type': 'number', 'minimum': -10000, 'maximum': 10000},
    },
  };
  @override
  List<Map<String, Object?>> get contributedTools => [
    for (final action in actions)
      {
        'name': 'browser_$action',
        'description': switch (action) {
          'create' =>
            'Create an isolated browser task embedded in Muse. Page data returned to the caller may be sent to its configured model. Uses bundled ego-browser open-source automation profile embedded-dom/1.',
          'snapshot' =>
            'Read main-frame DOM snapshot with upstream ego-browser refs. Refs remain bound to the same live node; refresh after navigation/removal. Does not provide Chromium AX or cross-origin iframe support.',
          'handoff' =>
            'Cancel pending automation and give control to user. Only user UI can resume Agent control. Already completed page effects cannot be undone.',
          'click' =>
            'Click through upstream ego-browser element resolver and action driver. The embedded DOM transport uses synthetic input, not trusted OS events.',
          'wait' =>
            'Wait for selector state through upstream ego-browser polling with a bounded timeout.',
          _ =>
            '$action within this caller-owned embedded browser task (ego-browser DOM profile).',
        },
        'inputSchema': {
          'type': 'object',
          'properties': properties(action),
          'required': [
            if (action != 'create') 'taskId',
            if (action == 'navigate') 'url',
            if (['fill', 'type'].contains(action)) 'text',
            if (action == 'select') 'value',
            if (action == 'press') 'key',
          ],
          'additionalProperties': false,
        },
        'annotations': {
          'readOnlyHint': [
            'snapshot',
            'screenshot',
            'status',
            'read',
          ].contains(action),
        },
      },
  ];
  Future<Map<String, Object?>> perform(
    String caller,
    String action,
    Map<String, Object?> args,
  ) async {
    final result = await browser.call(action, caller, args);
    final id = result['taskId'] as String? ?? args['taskId'] as String?;
    if (id != null) {
      if (action == 'close') {
        tasks.remove(id);
      } else if (result.containsKey('owner')) {
        tasks[id] = (caller: caller, state: result);
      }
      notifyListeners();
    }
    return result;
  }

  @override
  Future<Map<String, Object?>> callContributedTool(
    String caller,
    String name,
    Map<String, Object?> arguments,
  ) async {
    try {
      if (!name.startsWith('browser_')) {
        throw const FormatException('Unknown browser tool');
      }
      final action = name.substring(8);
      if (!actions.contains(action)) {
        throw const FormatException('Unknown browser action');
      }
      final tool = contributedTools.firstWhere((t) => t['name'] == name);
      final schema = tool['inputSchema'] as Map;
      final properties = schema['properties'] as Map;
      if (arguments.keys.any((k) => !properties.containsKey(k)) ||
          (schema['required'] as List).any((k) => arguments[k] is! String)) {
        throw const FormatException('Invalid browser arguments');
      }
      for (final entry in arguments.entries) {
        final rule = properties[entry.key] as Map;
        if (rule['type'] == 'string') {
          if (entry.value is! String ||
              (entry.value as String).length > (rule['maxLength'] as int) ||
              (rule['enum'] is List &&
                  !(rule['enum'] as List).contains(entry.value)))
            throw const FormatException('Invalid browser arguments');
        } else {
          if (entry.value is! num ||
              !(entry.value as num).isFinite ||
              (rule['type'] == 'integer' && entry.value is! int) ||
              (entry.value as num) < (rule['minimum'] as num) ||
              (entry.value as num) > (rule['maximum'] as num))
            throw const FormatException('Invalid browser arguments');
        }
      }
      if ([
            'click',
            'fill',
            'select',
            'focus',
            'hover',
            'wait',
          ].contains(action) &&
          (arguments['selector'] ?? arguments['ref']) is! String)
        throw const FormatException('Selector required');
      final result = await perform(caller, action, arguments);
      if (action == 'screenshot') {
        return {
          'content': [
            {
              'type': 'image',
              'mimeType': result['mimeType'],
              'data': result['data'],
            },
          ],
        };
      }
      return {
        if (result.containsKey('error')) 'isError': true,
        'content': [
          {'type': 'text', 'text': jsonEncode(result)},
        ],
        'structuredContent': result,
      };
    } on PlatformException catch (error) {
      return _error(error.code);
    } on Object {
      return _error('BROWSER_OPERATION_UNAVAILABLE');
    }
  }

  Map<String, Object?> _error(String code) => {
    'isError': true,
    'content': [
      {'type': 'text', 'text': code},
    ],
  };
  @override
  Future<void> disposeToolCaller(String caller) async {
    await browser.call('disposeCaller', caller);
    tasks.removeWhere((_, task) => task.caller == caller);
    notifyListeners();
  }

  @override
  Future<void> activate(OpenMusePluginContext context) async {}
  @override
  Future<void> deactivate() async {
    for (final caller in tasks.values.map((t) => t.caller).toSet()) {
      await disposeToolCaller(caller);
    }
  }

  @override
  Widget buildEditor(BuildContext context, OpenMuseResource resource) =>
      const SizedBox.shrink();
  @override
  Widget? buildPanel(BuildContext context, String panelId) =>
      panelId == 'browser.tasks' ? _BrowserPanel(plugin: this) : null;
}

class _BrowserPanel extends StatefulWidget {
  const _BrowserPanel({required this.plugin});
  final OpenMuseEmbeddedBrowserPlugin plugin;
  @override
  State<_BrowserPanel> createState() => _BrowserPanelState();
}

class _BrowserPanelState extends State<_BrowserPanel> {
  String? selected;
  String? error;
  final address = TextEditingController();
  @override
  void dispose() {
    address.dispose();
    super.dispose();
  }

  Future<void> run(
    String caller,
    String action,
    Map<String, Object?> args,
  ) async {
    try {
      final value = await widget.plugin.perform(caller, action, args);
      if (mounted) {
        setState(() {
          error = null;
          selected = value['taskId'] as String? ?? selected;
        });
      }
    } on Object {
      if (mounted) {
        setState(() {
          error = '浏览器操作失败，请刷新任务状态。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.plugin,
    builder: (context, _) {
      final plugin = widget.plugin;
      if (!plugin.tasks.containsKey(selected)) {
        selected = plugin.tasks.keys.firstOrNull;
      }
      final task = plugin.tasks[selected];
      return Column(
        children: [
          Row(
            children: [
              const Padding(
                padding: EdgeInsets.all(8),
                child: Text('Muse Browser'),
              ),
              const Spacer(),
              IconButton(
                tooltip: '新建浏览任务',
                onPressed: () => run('browser-user', 'create', {}),
                icon: const Icon(Icons.add),
              ),
              OpenMuseSurfaceChrome.trailingOf(context) ??
                  const SizedBox.shrink(),
            ],
          ),
          if (plugin.tasks.isNotEmpty)
            DropdownButton<String>(
              isExpanded: true,
              value: selected,
              items: [
                for (final entry in plugin.tasks.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(
                      '${entry.value.state['owner']} · ${entry.value.state['title'] == '' ? entry.value.state['url'] : entry.value.state['title']}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (value) => setState(() {
                selected = value;
              }),
            ),
          if (task != null) ...[
            Wrap(
              children: [
                TextButton(
                  onPressed: () =>
                      run(task.caller, 'handoff', {'taskId': selected}),
                  child: const Text('接管 / 停止'),
                ),
                if (task.state['owner'] == 'user')
                  TextButton(
                    onPressed: () =>
                        run(task.caller, 'resume', {'taskId': selected}),
                    child: const Text('允许 Agent 继续'),
                  ),
                TextButton(
                  onPressed: () =>
                      run(task.caller, 'status', {'taskId': selected}),
                  child: const Text('刷新状态'),
                ),
                TextButton(
                  onPressed: () =>
                      run(task.caller, 'close', {'taskId': selected}),
                  child: const Text('关闭'),
                ),
              ],
            ),
            TextField(
              controller: address,
              decoration: const InputDecoration(
                hintText: 'https://…',
                contentPadding: EdgeInsets.all(8),
              ),
              onSubmitted: (url) => run(task.caller, 'userNavigate', {
                'taskId': selected,
                'url': url,
              }),
            ),
            if (error != null) Text(error!),
            Expanded(child: plugin.browser.view(task.caller, selected!)),
          ] else
            const Expanded(child: Center(child: Text('Agent 创建的浏览任务会在此显示。'))),
        ],
      );
    },
  );
}
