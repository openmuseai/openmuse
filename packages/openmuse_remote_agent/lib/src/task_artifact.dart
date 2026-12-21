part of '../openmuse_remote_agent.dart';

const _officeTypes = {
  'application/vnd.openxmlformats-officedocument.presentationml.presentation':
      'pptx',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document':
      'docx',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': 'xlsx',
  'application/pdf': 'pdf',
};
final _resourceId = RegExp(r'^[a-f0-9]{64}$');
const _maxFileBytes = 8 * 1024 * 1024;

/// Task history supplies the reference. A Markdown path is only a lookup hint.
final class TaskArtifact {
  const TaskArtifact._(
    this.task,
    this.workspace,
    this.ref,
    this.name,
    this.mediaType,
    this.revision,
  );
  final String task, workspace, ref, name, mediaType;
  final String? revision;

  static TaskArtifact? parse(String? task, String? workspace, Map params) {
    final ref = params['resourceRef'],
        type = params['mediaType'],
        version = params['revision'];
    final ext = _officeTypes[type];
    if (task == null ||
        !_resourceId.hasMatch(task) ||
        workspace == null ||
        ref is! String ||
        !_resourceId.hasMatch(ref) ||
        type is! String ||
        ext == null ||
        (version != null &&
            (version is! String || !_resourceId.hasMatch(version))))
      return null;
    final title = params['name'];
    final valid =
        title is String &&
        title.length <= 128 &&
        !RegExp(
          r'[/\\\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069:]',
        ).hasMatch(title) &&
        !title.startsWith('.') &&
        title.toLowerCase().endsWith('.$ext');
    return TaskArtifact._(
      task,
      workspace,
      ref,
      valid ? title : 'OpenMuse-${ref.substring(0, 12)}.$ext',
      type,
      version as String?,
    );
  }
}

typedef TaskFile = ({TaskArtifact artifact, Uint8List bytes, String digest});

extension TaskResources on RemoteAgentController {
  TaskArtifact? artifactAt(int seq) {
    for (final row in _records) {
      if (row['seq'] == seq &&
          row['method'] == 'artifact.ready' &&
          row['params'] is Map) {
        return TaskArtifact.parse(_task, _selected, row['params']);
      }
    }
    return null;
  }

  TaskArtifact? artifactNamed(String session, String hint) {
    if (session != _task) return null;
    final uri = Uri.tryParse(hint);
    if (uri == null ||
        uri.hasScheme ||
        uri.hasAuthority ||
        uri.hasQuery ||
        uri.hasFragment)
      return null;
    final segments = uri.pathSegments.where((s) => s != '.').toList();
    if (segments.length != 1 || uri.path.startsWith('/')) return null;
    final matches = <(String, String?), TaskArtifact>{};
    for (final row in _records) {
      if (row['method'] != 'artifact.ready' || row['params'] is! Map) continue;
      final file = TaskArtifact.parse(_task, _selected, row['params']);
      if (file != null && file.name == segments.single)
        matches[(file.ref, file.revision)] = file;
    }
    return matches.length == 1 ? matches.values.single : null;
  }

  Future<TaskFile> downloadArtifact(TaskArtifact file) async {
    final generation = _epoch;
    void check() {
      if (!mounted ||
          _task != file.task ||
          _selected != file.workspace ||
          generation != _epoch)
        throw const _Failure(410);
    }

    check();
    final response = await endpoint.open(
      _client,
      'GET',
      '/tasks/${file.task}/resources/${file.ref}/download',
    );
    final tag = response.headers['etag'];
    final size = response.contentLength;
    final type = response.headers['content-type']?.split(';').first;
    if (response.statusCode != 200 ||
        tag == null ||
        !RegExp(r'^"[a-f0-9]{64}"$').hasMatch(tag) ||
        (file.revision != null && tag != '"${file.revision}"') ||
        (type != file.mediaType && type != 'application/octet-stream') ||
        size == null ||
        size <= 0 ||
        size > _maxFileBytes) {
      await response.stream.listen(null).cancel();
      throw const _Failure(502);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 15),
    )) {
      check();
      if (bytes.length + chunk.length > size) throw const _Failure(413);
      bytes.add(chunk);
    }
    check();
    if (bytes.length != size) throw const _Failure(502);
    final content = bytes.takeBytes();
    final digest = resourceDigest(content);
    if (tag != '"$digest"') throw const _Failure(502);
    return (artifact: file, bytes: content, digest: digest);
  }
}
