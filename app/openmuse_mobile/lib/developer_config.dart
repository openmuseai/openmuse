import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

import 'mobile_plugins/mobile_my_page.dart';
import 'task_conversation_gate.dart';

String _t(BuildContext context, String cn, String en) =>
    Localizations.localeOf(context).languageCode == 'zh' ? cn : en;
String developerLabel(BuildContext c) => _t(c, '开发者选项配置', 'Developer options');
String _stage(BuildContext c, String s) => switch (s) {
  'test' => _t(c, '测试', 'Test'),
  'gray' => _t(c, '灰度', 'Canary'),
  'production' => _t(c, '正式', 'Production'),
  _ => '—',
};
void _open(BuildContext c, Widget page) =>
    Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => page));

enum _Page { main, environment, configuration, services }

class DeveloperConfigPage extends StatelessWidget {
  const DeveloperConfigPage(this.gate, {super.key}) : _page = _Page.main;
  const DeveloperConfigPage._(this.gate, this._page);
  final TaskConversationGate gate;
  final _Page _page;
  @override
  Widget build(BuildContext context) {
    String t(String zh, String en) => _t(context, zh, en);
    if (!developerConfigBuild || gate.closed || !gate.unlocked) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: gate,
      builder: (c, _) {
        final runtime = gate.runtime.client.current;
        final service = runtime.json['environment'].toString();
        final title = switch (_page) {
          _Page.main => developerLabel(c),
          _Page.environment => t('环境切换', 'Environments'),
          _Page.configuration => t('配置环境', 'Configuration environment'),
          _Page.services => t('服务环境', 'Service environment'),
        };
        final config = _stage(c, gate.stage), active = _stage(c, service);
        void open(_Page p) => _open(c, DeveloperConfigPage._(gate, p));
        final services = {
          ServiceId.auth: t('账号与登录', 'Authentication'),
          ServiceId.cloud: t('云端与文档', 'Cloud and documents'),
          ServiceId.relay: t('设备中继', 'Device relay'),
          ServiceId.pluginRegistry: t('插件服务', 'Plugin registry'),
          ServiceId.updates: t('版本更新', 'Updates'),
        };
        return MobileSettingsPage(
          title: title,
          children: [
            if (_page == _Page.configuration)
              _DeliveryInfo(gate)
            else
              Text(
                '${gate.region.toUpperCase()}   /   ${runtime.json["productId"]}',
                style: Theme.of(c).textTheme.labelLarge,
              ),
            const SizedBox(height: 12),
            SettingsGroup(
              children: switch (_page) {
                _Page.main => [
                  SettingsRow(
                    title: t('环境切换', 'Environments'),
                    icon: Icons.swap_horiz_rounded,
                    subtitle: t(
                      '配置 · $config    服务 · $active',
                      'Config · $config    Services · $active',
                    ),
                    onTap: () => open(_Page.environment),
                  ),
                  SettingsRow(
                    title: t('在线参数配置', 'Online parameters'),
                    icon: Icons.tune_rounded,
                    onTap: () => _open(c, _Parameters(gate)),
                  ),
                ],
                _Page.environment => [
                  SettingsRow(
                    title: t('配置环境', 'Configuration environment'),
                    icon: Icons.tune_rounded,
                    value: config,
                    onTap: () => open(_Page.configuration),
                  ),
                  SettingsRow(
                    title: t('服务环境', 'Service environment'),
                    icon: Icons.dns_outlined,
                    value: active,
                    onTap: () => open(_Page.services),
                  ),
                ],
                _Page.configuration => [
                  for (final stage in const ['test', 'gray', 'production'])
                    SettingsRow(
                      key: ValueKey('stage-$stage'),
                      title: _stage(c, stage),
                      icon: stage == gate.stage
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      trailing: stage == gate.stage
                          ? Icon(
                              Icons.check_rounded,
                              color: Theme.of(c).colorScheme.primary,
                            )
                          : const SizedBox.shrink(),
                      onTap: gate.loading || !gate.authenticated
                          ? null
                          : () async {
                              final ok = await gate.selectStage(stage);
                              if (!c.mounted) return;
                              ScaffoldMessenger.of(c)
                                ..clearSnackBars()
                                ..showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      ok
                                          ? t(
                                              '已切换到${_stage(c, stage)}环境',
                                              'Using ${_stage(c, stage)} configuration',
                                            )
                                          : t(
                                              '拉取失败，已保留原配置',
                                              'Fetch failed. Previous configuration retained.',
                                            ),
                                    ),
                                  ),
                                );
                            },
                    ),
                ],
                _Page.services => [
                  for (final stage in const ['test', 'gray', 'production'])
                    SettingsRow(
                      title: _stage(c, stage),
                      icon: stage == service
                          ? Icons.check_circle_outline
                          : Icons.lock_outline,
                      trailing: Text(
                        stage == service
                            ? t('当前使用', 'Current')
                            : t('未配置', 'Unavailable'),
                      ),
                    ),
                ],
              },
            ),
            if (gate.loading) const LinearProgressIndicator(),
            const SizedBox(height: 16),
            if (_page == _Page.services)
              SettingsGroup(
                children: [
                  for (final e in runtime.services.entries)
                    SettingsRow(
                      title: services[e.key] ?? e.key.name,
                      subtitle: e.value.host,
                      icon: Icons.dns_outlined,
                      trailing: const SizedBox.shrink(),
                    ),
                ],
              )
            else
              Text(
                !gate.authenticated
                    ? t('请先登录验证账号。', 'Sign in to a test account first.')
                    : t(
                        '仅切换在线配置。账号、文档和会话服务保持不变，重新启动后恢复默认环境。',
                        'Only configuration changes. Accounts, files and chat stay on the same services. Restart to restore defaults.',
                      ),
                style: Theme.of(c).textTheme.bodySmall,
              ),
          ],
        );
      },
    );
  }
}

// Shared files contain only the identifiers and verdict needed to reproduce a match.
// Never serialize the raw response, bearer token, subject, nonce or user-provided parameters.
String diagnosticExport(Map<String, Object?> data) =>
    const JsonEncoder.withIndent('  ').convert({
      for (final k in const [
        'projectId',
        'moduleId',
        'scope',
        'sequence',
        'configId',
        'reason',
        'value',
        'version',
        'channel',
        'os',
        'expires',
      ])
        if (data.containsKey(k)) k: data[k],
    });

// Keep the on-screen list separate from the redacted file export.
List<Map<String, Object?>> visibleConfigurations(Map<String, Object?>? data) {
  final items = data?['configurations'];
  if (items is! List) return const [];
  return [
    for (final item in items)
      if (item is Map &&
          item['configId'] is int &&
          item['name'] is String &&
          item['config'] is Map)
        {
          'configId': item['configId'],
          'name': item['name'],
          'config': item['config'],
        },
  ];
}

// The release sequence belongs to the signed region/environment decision,
// not the app build or an individual returned configuration ID.
String deliveryVersion(Map<String, Object?>? decision, String? scope) {
  final sequence = decision?['sequence'];
  if (scope == null ||
      decision?['scope'] != scope ||
      sequence is! int ||
      sequence < 1) {
    return '—';
  }
  return 'v$sequence';
}

class _DeliveryInfo extends StatelessWidget {
  const _DeliveryInfo(this.gate);
  final TaskConversationGate gate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    String t(String zh, String en) => _t(context, zh, en);
    final region = switch (gate.region) {
      'cn' => t('国内', 'China'),
      'us' => t('海外', 'Overseas'),
      _ => '—',
    };
    Widget field(String title, String value) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 3),
          Text(value, style: theme.textTheme.titleSmall),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              field(t('服务地区', 'Service region'), region),
              field(t('配置环境', 'Config env.'), _stage(context, gate.stage)),
              field(
                t('配置版本', 'Config version'),
                deliveryVersion(gate.diagnostic, gate.scope),
              ),
            ],
          ),
          if (gate.diagnostic != null)
            Text(
              gate.diagnostic!['source'] == 'local'
                  ? t('本地预置', 'Bundled')
                  : t('在线下发', 'Online'),
              style: theme.textTheme.labelSmall,
            ),
        ],
      ),
    );
  }
}

class _Parameters extends StatefulWidget {
  const _Parameters(this.gate);
  final TaskConversationGate gate;
  @override
  State<_Parameters> createState() => _ParametersState();
}

class _ParametersState extends State<_Parameters> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  int _index = 0;
  String _term = '';
  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gate = widget.gate;
    String t(String zh, String en) => _t(context, zh, en);
    return ListenableBuilder(
      listenable: gate,
      builder: (c, _) {
        final current = gate.runtime.client.current;
        final data = gate.diagnostic;
        final record = visibleConfigurations(data);
        final lines = const JsonEncoder.withIndent(
          '  ',
        ).convert(record).split('\n');
        final matches = [
          for (int i = 0; i < lines.length; i++)
            if (_term.isNotEmpty && lines[i].toLowerCase().contains(_term)) i,
        ];
        final position = matches.isEmpty ? 0 : _index % matches.length;
        final focused = matches.isEmpty ? -1 : matches[position];
        final extent = MediaQuery.textScalerOf(c).scale(14) * 1.7;
        void jump(int dest) {
          setState(() => _index = dest);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!_scroll.hasClients) return;
            final y = _indexWhereMatch(lines, _term, dest) * extent;
            _scroll.animateTo(
              y.clamp(0.0, _scroll.position.maxScrollExtent).toDouble(),
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
            );
          });
        }

        void find() {
          _term = _query.text.trim().toLowerCase();
          jump(0);
        }

        Future<void> showIds() => showDialog<void>(
          context: c,
          builder: (ctx) => AlertDialog(
            title: Text(t('项目和模块', 'Identifiers')),
            content: SelectableText(
              '${t("项目", "Project")}  ${current.json["productId"]}\n${t("模块", "Module")}  $taskConversationKey\n${t("配置", "Config")}  ${record.map((e) => e['configId']).join(', ')}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t('完成', 'Done')),
              ),
            ],
          ),
        );
        void notice(String text) {
          ScaffoldMessenger.of(c)
            ..clearSnackBars()
            ..showSnackBar(SnackBar(content: Text(text)));
        }

        final hint = !gate.authenticated
            ? t('请先登录', 'Sign in first')
            : gate.failed
            ? t('刷新失败，未切换环境', 'Fetch failed. Environment unchanged.')
            : gate.loading
            ? t('拉取中…', 'Refreshing…')
            : data == null
            ? t('暂无命中数据', 'No decision')
            : record.isNotEmpty
            ? t('命中 ${record.length} 项', '${record.length} matched')
            : t('未命中', 'No match');
        return Scaffold(
          appBar: AppBar(title: Text(t('在线参数配置', 'Online parameters'))),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _DeliveryInfo(gate),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          hint,
                          style: Theme.of(c).textTheme.titleSmall,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: !gate.authenticated || gate.loading
                            ? null
                            : () async {
                                await gate.refresh();
                                if (c.mounted && !gate.failed) {
                                  notice(t('已更新', 'Updated'));
                                }
                              },
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text(t('重新拉取', 'Refresh')),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _query,
                          onSubmitted: (_) => find(),
                          decoration: InputDecoration(
                            hintText: t('查找字段或值', 'Search keys or values'),
                            isDense: true,
                            border: const OutlineInputBorder(),
                            suffixText: _term.isEmpty
                                ? null
                                : '${matches.isEmpty ? 0 : position + 1}/${matches.length}',
                          ),
                        ),
                      ),
                      TextButton(onPressed: find, child: Text(t('查找', 'Find'))),
                      IconButton(
                        tooltip: t('上一个', 'Previous'),
                        onPressed: matches.isEmpty
                            ? null
                            : () => jump(position - 1),
                        icon: const Icon(Icons.arrow_upward_rounded),
                      ),
                      IconButton(
                        tooltip: t('下一个', 'Next'),
                        onPressed: matches.isEmpty
                            ? null
                            : () => jump(position + 1),
                        icon: const Icon(Icons.arrow_downward_rounded),
                      ),
                    ],
                  ),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      TextButton(
                        onPressed: showIds,
                        child: Text(t('项目和模块 ID', 'IDs')),
                      ),
                      TextButton(
                        onPressed: gate.loading || data == null
                            ? null
                            : () async {
                                final confirmed = await showDialog<bool>(
                                  context: c,
                                  builder: (ctx) => AlertDialog(
                                    title: Text(
                                      t('清除配置缓存？', 'Clear cached decision?'),
                                    ),
                                    content: Text(
                                      t(
                                        '仅清除当前配置判定。重新拉取前暂停任务对话，不影响账号和文档。',
                                        'Chat pauses until the next refresh. Accounts and files are preserved.',
                                      ),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, false),
                                        child: Text(t('取消', 'Cancel')),
                                      ),
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, true),
                                        child: Text(t('清除', 'Clear')),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed == true && c.mounted) {
                                  gate.clearDecision();
                                }
                              },
                        child: Text(t('清除缓存', 'Clear cache')),
                      ),
                      TextButton(
                        onPressed: data == null
                            ? null
                            : () async {
                                try {
                                  await const MethodChannel(
                                    'io.openmuse/config_export',
                                  ).invokeMethod<void>(
                                    'share',
                                    diagnosticExport(data),
                                  );
                                } on PlatformException {
                                  if (c.mounted) {
                                    notice(t('文件分享失败', 'Unable to share file'));
                                  }
                                }
                              },
                        child: Text(t('文件分享', 'Share file')),
                      ),
                    ],
                  ),
                  Expanded(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Theme.of(c).colorScheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: LayoutBuilder(
                          builder: (ctx, size) => SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(
                              width: lines.fold<double>(
                                size.maxWidth,
                                (max, s) => max > s.length * extent
                                    ? max
                                    : s.length * extent,
                              ),
                              child: ListView.builder(
                                controller: _scroll,
                                itemExtent: extent,
                                itemCount: lines.length,
                                itemBuilder: (context, i) => ColoredBox(
                                  color: focused == i
                                      ? Theme.of(
                                          c,
                                        ).colorScheme.secondaryContainer
                                      : Colors.transparent,
                                  child: Text(
                                    lines[i],
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontFamily: 'monospace',
                                      fontWeight: matches.contains(i)
                                          ? FontWeight.bold
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static int _indexWhereMatch(List<String> lines, String term, int dest) {
    final found = [
      for (int i = 0; i < lines.length; i++)
        if (term.isNotEmpty && lines[i].toLowerCase().contains(term)) i,
    ];
    return found.isEmpty ? 0 : found[dest % found.length];
  }
}
