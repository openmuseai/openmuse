import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_resource_center_host/openmuse_resource_center_host.dart';

/// Bind the resolver to the originating conversation. Never send an unmatched
/// cloud path to a paired Desktop, even while both devices are online.
class TaskFilePreview extends StatefulWidget {
  const TaskFilePreview({
    super.key,
    required this.agent,
    required this.resources,
    required this.onEdit,
    required this.onRetry,
  });
  final RemoteAgentController agent;
  final NativeResourceCenter? resources;
  final ValueChanged<String> onEdit, onRetry;
  @override
  State<TaskFilePreview> createState() => _TaskFilePreviewState();
}

class _TaskFilePreviewState extends State<TaskFilePreview> {
  bool _opening = false;

  Future<bool> _open(TaskArtifact? file) async {
    if (_opening) return false;
    _opening = true;
    final center = widget.resources;
    final agent = widget.agent;
    final generation = center?.hub.generation;
    bool current() =>
        mounted &&
        widget.agent == agent &&
        widget.resources == center &&
        center?.hub.generation == generation &&
        agent.mounted &&
        agent.selectedTask == file?.task &&
        agent.selectedWorkspace == file?.workspace &&
        ModalRoute.of(context)?.isCurrent != false;
    try {
      if (file == null || center == null) {
        throw const ResourceFailure('SOURCE_UNAVAILABLE');
      }
      final result = await agent.downloadArtifact(file);
      if (!current()) return false;
      final origin = ResourceReference(
        identity: ResourceIdentity(
          scope: center.hub.scope,
          source: 'cloud-agent',
          workspace: file.workspace,
          mount: file.task,
          resource: file.ref,
        ),
        version: ResourceVersion(
          revision: result.digest,
          digest: result.digest,
        ),
      );
      // A receipt may supply the original name after an earlier fallback.
      // Match the immutable snapshot fingerprint, including display metadata.
      final name = checkedName(file.name);
      final key = resourceDigest(
        utf8.encode(jsonEncode([origin.toJson(), name, file.mediaType])),
      );
      final snapshot = await center.snapshots.create(
        parentRef: 'root',
        name: name,
        mediaType: file.mediaType,
        bytes: result.bytes,
        provenance: origin,
        idempotencyKey: 'task-$key',
        access: center.hub.access('task-preview'),
      );
      if (!current() || !mounted) return false;
      return await openResourcePage(
        context,
        center.controller,
        snapshot.reference(pin: true),
        readOnly: true,
      );
    } on Object catch (error) {
      if (mounted && (file == null || current())) {
        showResourceError(context, error);
      }
      return false;
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) => ResourceLinkRouting(
    open: (_) => _open(null),
    tryLocate: (locator) => _open(
      locator.owner == 'dsh' &&
              locator.kind == 'path' &&
              locator.context['sessionId'] is String
          ? widget.agent.artifactNamed(
              locator.context['sessionId'] as String,
              locator.target,
            )
          : null,
    ),
    child: RemoteAgentConversation(
      controller: widget.agent,
      onEdit: widget.onEdit,
      onRetry: widget.onRetry,
      onOpenArtifact: (file) async {
        if (!await _open(file)) {
          throw const ResourceFailure('SOURCE_UNAVAILABLE');
        }
      },
    ),
  );
}
