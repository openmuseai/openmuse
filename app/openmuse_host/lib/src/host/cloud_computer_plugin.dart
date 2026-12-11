import 'dart:async';

import 'package:flutter/material.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_remote_agent_frontend/openmuse_remote_agent_frontend.dart';

import 'desktop_icons.dart';

final class DesktopCloudComputerPlugin
    implements OpenMusePlugin, OpenMuseExplorerContributor {
  DesktopCloudComputerPlugin({
    required this.authentication,
    required this.cloudOrigin,
    this.networkGuard,
    this.carrierBuilder,
  });

  final OpenMuseAuthenticationController authentication;
  final Uri cloudOrigin;
  final VoidCallback? networkGuard;
  final DshFrontendCarrierBuilder? carrierBuilder;
  final _controller = ValueNotifier<RemoteAgentController?>(null);
  String? _subject;
  int _generation = 0;

  @override
  final descriptor = const OpenMusePluginDescriptor(
    id: 'com.openmuse.cloud-computer',
    name: 'Cloud Computer',
    version: '1.0.0',
    runtime: OpenMusePluginRuntime.builtIn,
    activationEvents: ['onStartup'],
    permissions: {
      'network.cloud',
      'workspace.catalog.read',
      'dsh.remote.attach',
    },
  );

  @override
  Future<void> activate(OpenMusePluginContext context) async {
    authentication.addListener(_syncAccount);
    _syncAccount();
  }

  void _syncAccount() {
    final snapshot = authentication.snapshot;
    final subject = snapshot.isAuthenticated
        ? snapshot.identity?.subject
        : null;
    if (subject == _subject) return;
    _subject = subject;
    final generation = ++_generation;
    _controller.value?.dispose();
    _controller.value = subject == null
        ? null
        : RemoteAgentController(
            endpoint: RemoteAgentEndpoint(cloudOrigin, ({
              bool forceRefresh = false,
            }) async {
              if (generation != _generation) return null;
              final token = await authentication.accessToken(
                forceRefresh: forceRefresh,
              );
              return generation == _generation ? token : null;
            }, networkGuard: networkGuard),
          );
  }

  @override
  Future<void> deactivate() async {
    authentication.removeListener(_syncAccount);
    _subject = null;
    _generation++;
    _controller.value?.dispose();
    _controller.value = null;
  }

  @override
  Widget buildExplorerSection(BuildContext context) {
    final route = OpenMuseWorkspaceRouting.maybeOf(context);
    final title = stringsOf(context).commonCloudComputer();
    return ListTile(
      key: const ValueKey('desktop-cloud-computer.open'),
      dense: true,
      leading: const DesktopIcon('cloud', size: 16),
      title: Text(title),
      onTap: route == null
          ? null
          : () => route.open(
              OpenMuseWorkspacePage(
                id: 'cloud-computer',
                title: title,
                builder: (context) => ValueListenableBuilder(
                  valueListenable: _controller,
                  builder: (context, controller, _) => controller == null
                      ? Center(
                          child: Text(
                            stringsOf(context).commonRemoteAgentSignIn(),
                          ),
                        )
                      : _CloudComputerPage(
                          key: ObjectKey(controller),
                          controller: controller,
                          carrierBuilder: carrierBuilder,
                        ),
                ),
              ),
            ),
    );
  }

  @override
  Widget buildEditor(BuildContext context, OpenMuseResource resource) =>
      throw UnsupportedError('Cloud Computer contributes a workspace page');

  @override
  Widget? buildPanel(BuildContext context, String panelId) => null;
}

final class _CloudComputerPage extends StatefulWidget {
  const _CloudComputerPage({
    super.key,
    required this.controller,
    this.carrierBuilder,
  });
  final RemoteAgentController controller;
  final DshFrontendCarrierBuilder? carrierBuilder;

  @override
  State<_CloudComputerPage> createState() => _CloudComputerPageState();
}

final class _CloudComputerPageState extends State<_CloudComputerPage> {
  RemoteAgentController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    scheduleMicrotask(() {
      if (mounted && controller.mounted) unawaited(controller.load());
    });
  }

  @override
  void dispose() {
    controller.revokePendingSend();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = stringsOf(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final workspace = controller.selectedWorkspace;
        final visibleTasks = controller.tasks
            .where((task) => task['workspaceId'] == workspace)
            .toList();
        final selectedTask = controller.selectedTask;
        final canNavigate = !controller.loading && !controller.sending;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Wrap(
                spacing: 12,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (controller.workspaces.isNotEmpty)
                    SizedBox(
                      width: 180,
                      child: DropdownButton<String>(
                        key: const ValueKey('desktop-cloud-computer.workspace'),
                        isExpanded: true,
                        hint: Text(strings.commonRemoteAgentWorkspace()),
                        value: workspace,
                        items: [
                          for (final item in controller.workspaces)
                            DropdownMenuItem(
                              value: item.id,
                              child: Text(
                                item.title,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: canNavigate
                            ? (id) {
                                if (id != null && id != workspace) {
                                  unawaited(
                                    controller.selectTask(null, workspace: id),
                                  );
                                }
                              }
                            : null,
                      ),
                    ),
                  if (visibleTasks.isNotEmpty)
                    SizedBox(
                      width: 190,
                      child: DropdownButton<String>(
                        key: const ValueKey('desktop-cloud-computer.tasks'),
                        isExpanded: true,
                        hint: Text(strings.commonCloudTasks()),
                        value:
                            visibleTasks.any(
                              (task) => task['id'] == selectedTask,
                            )
                            ? selectedTask
                            : null,
                        items: [
                          for (final task in visibleTasks)
                            DropdownMenuItem(
                              value: task['id'] as String,
                              child: Text(
                                task['title'] as String? ??
                                    strings.commonCloudTasks(),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: canNavigate
                            ? (id) {
                                if (id == null || id == selectedTask) return;
                                final task = visibleTasks.firstWhere(
                                  (task) => task['id'] == id,
                                );
                                unawaited(controller.selectTask(task));
                              }
                            : null,
                      ),
                    ),
                  if (workspace != null)
                    TextButton.icon(
                      key: const ValueKey('desktop-cloud-computer.new-task'),
                      icon: const Icon(Icons.add, size: 16),
                      label: Text(strings.commonCloudNewTask()),
                      onPressed: canNavigate
                          ? () => unawaited(
                              controller.selectTask(null, workspace: workspace),
                            )
                          : null,
                    ),
                  IconButton(
                    key: const ValueKey('desktop-cloud-computer.refresh'),
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).refreshIndicatorSemanticLabel,
                    onPressed: canNavigate ? controller.load : null,
                    icon: const DesktopIcon('refresh', size: 16),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child:
                  !controller.loading &&
                      controller.status == null &&
                      workspace == null
                  ? Center(child: Text(strings.commonRemoteAgentNoWorkspace()))
                  : RemoteAgentDshConversation(
                      controller: controller,
                      carrierBuilder: widget.carrierBuilder,
                      showComposer:
                          workspace != null && controller.status == null,
                    ),
            ),
          ],
        );
      },
    );
  }
}
