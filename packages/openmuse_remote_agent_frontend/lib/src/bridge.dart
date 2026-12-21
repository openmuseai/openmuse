import 'package:flutter/foundation.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';

/// Semantic carrier boundary. No token, lease capability, or runtime endpoint
/// is exposed to the embedded frontend.
final class RemoteAgentFrontendBridge extends ChangeNotifier {
  RemoteAgentFrontendBridge({
    required this.controller,
    required this.approve,
    required this.openResource,
    this.downloadResource,
    bool canCompose = true,
    this.language,
    this.appearance,
    this.unavailableLabel,
    this.resourceLabel,
    this.retryLabel,
  }) : _canCompose = canCompose {
    controller.addListener(_changed);
    controller.draft.addListener(_changed);
  }

  final RemoteAgentController controller;
  final Future<bool> Function(String recipient) approve;
  final Future<void> Function(String resource) openResource;
  final Future<void> Function(String resource)? downloadResource;
  bool _canCompose;
  bool get canCompose => _canCompose;
  set canCompose(bool value) {
    if (value == _canCompose) return;
    _canCompose = value;
    _changed();
  }

  final String Function()? language,
      appearance,
      unavailableLabel,
      resourceLabel,
      retryLabel;
  void refreshPresentation() => _changed();
  bool _disposed = false;
  bool _writingDraft = false;
  int _revision = 0;

  String get context => controller.viewContext;
  Map<String, Object?> get snapshot => {
    'revision': _revision,
    'context': context,
    'sessionId': 'cloud-view-${controller.viewGeneration}',
    'workspaceId': controller.selectedWorkspace ?? 'cloud-unavailable',
    'workspaceTitle':
        controller.workspaces
            .where((w) => w.id == controller.selectedWorkspace)
            .firstOrNull
            ?.title ??
        '',
    'title':
        controller.tasks
            .where((t) => t['id'] == controller.selectedTask)
            .firstOrNull?['title'] ??
        '',
    'loading': controller.loading,
    'running': controller.running,
    'canSend': canCompose && controller.canCompose,
    'draft': controller.draft.text,
    'language': language?.call() ?? 'en',
    'appearance': appearance?.call() ?? 'light',
    'unavailableLabel': unavailableLabel?.call() ?? '',
    'canDownload': downloadResource != null,
    'resourceLabel': resourceLabel?.call() ?? 'Cloud Computer',
    'retryLabel': retryLabel?.call() ?? '',
    'records': controller.loading
        ? const []
        : controller.transcriptEvents
              .map((row) {
                if (row['method'] != 'artifact.ready' || row['params'] is! Map)
                  return row;
                final file = TaskArtifact.parse(
                  controller.selectedTask,
                  controller.selectedWorkspace,
                  row['params'],
                );
                return {...row, 'fileName': file?.name};
              })
              .toList(growable: false),
  };

  void _changed() {
    if (_disposed) return;
    _revision++;
    if (!_writingDraft) notifyListeners();
  }

  Future<Object?> request(String method, Map<String, dynamic> input) async {
    if (_disposed || !controller.mounted) {
      throw StateError('CLOUD_SESSION_CHANGED');
    }
    if (method == 'draft') {
      final text = input['text'], scope = input['context'];
      if (text is! String || text.length > 60000 || scope is! String) {
        throw StateError('INVALID_CLOUD_DRAFT');
      }
      _writingDraft = true;
      try {
        if (!controller.saveViewDraft(scope, text)) {
          throw StateError('CLOUD_SESSION_CHANGED');
        }
      } finally {
        _writingDraft = false;
      }
      return null;
    }
    if (input['context'] != context) throw StateError('CLOUD_SESSION_CHANGED');
    switch (method) {
      case 'send':
        final text = input['text'];
        final requestId = input['requestId'];
        if (!canCompose ||
            (requestId != null &&
                (requestId is! String || requestId.length > 100)) ||
            text is! String ||
            text.trim().isEmpty ||
            text.length > 60000) {
          throw StateError('INVALID_CLOUD_INPUT');
        }
        return {
          'accepted': await controller.send(
            text,
            approve: approve,
            clientRequestId: requestId as String?,
          ),
        };
      case 'cancel':
        await controller.cancel();
        if (controller.status != null) throw StateError('CLOUD_CANCEL_FAILED');
        return null;
      case 'newTask':
        if (controller.loading || controller.sending)
          throw StateError('CLOUD_SESSION_UNAVAILABLE');
        await controller.selectTask(
          null,
          workspace: controller.selectedWorkspace,
        );
        return null;
      case 'downloadResource':
      case 'openResource':
        final resource = input['resource'];
        if (resource is! String ||
            !controller.transcriptEvents.any(
              (e) =>
                  e['method'] == 'artifact.ready' &&
                  (e['params'] as Map?)?['resourceRef'] == resource,
            ))
          throw StateError('CLOUD_RESOURCE_NOT_FOUND');
        if (method == 'downloadResource') {
          final save = downloadResource;
          if (save == null) throw StateError('UNSUPPORTED_CLOUD_CAPABILITY');
          await save(resource);
        } else {
          await openResource(resource);
        }
        return null;
      default:
        throw StateError('UNSUPPORTED_CLOUD_CAPABILITY');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    controller.removeListener(_changed);
    controller.draft.removeListener(_changed);
    super.dispose();
  }
}
