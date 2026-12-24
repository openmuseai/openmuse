import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_resource_center_host/openmuse_resource_center_host.dart';
import 'package:openmuse_cloud_workspace_plugin/openmuse_cloud_workspace_plugin.dart';
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';

part 'picker.dart';
part 'chips.dart';

String _label(BuildContext c, String zh, String en) =>
    Localizations.localeOf(c).languageCode == 'zh' ? zh : en;

class DraftInput {
  DraftInput(
    this.key,
    this.name,
    this.source, {
    this.thumbnail,
    this.duration,
    this.cached,
    this.valid,
  });
  final String key, name;
  final TurnSource source;
  final String? thumbnail, duration;
  final File? cached;
  final bool Function()? valid;
  Future<void> release() async {
    if (cached == null) return;
    for (final path in [cached!.path, ?thumbnail]) {
      if (!File(path).parent.path.endsWith('/om-inputs')) continue;
      try {
        await File(path).delete();
      } on FileSystemException {
        /* temporary cache may already be evicted */
      }
    }
  }

  static Future<DraftInput> resource(
    ResourceCenterController c,
    ResourceRecord initial,
  ) async {
    final id = initial.identity;
    final record = await c.describe(id);
    if (record.version != initial.version) throw const InputFailure('changed');
    final provider = c.hub.provider(id);
    bool valid() =>
        provider.available && c.hub.visibleProviders.contains(provider);
    if (!valid() || record.descriptor.sizeBytes == null) {
      throw const InputFailure('unavailable');
    }
    return DraftInput(
      id.key,
      record.name,
      TurnSource(
        record.name.split('.').last.toLowerCase(),
        record.descriptor.sizeBytes!,
        () async* {
          if (!valid()) throw const InputFailure('revoked');
          final content = await provider.read(
            id.resource,
            record.version,
            c.hub.access(
              'attachment-read',
              operations: {ResourceOperation.read},
            ),
          );
          if (!valid() || content.record.version != record.version) {
            throw const InputFailure('changed');
          }
          yield content.bytes;
        },
        digest: record.version.digest,
      ),
      valid: valid,
    );
  }
}

class AttachmentDraft extends ChangeNotifier {
  final _items = <String, DraftInput>{};
  List<DraftInput> get items => List.unmodifiable(_items.values);
  bool get isEmpty => _items.isEmpty;
  bool busy = false, closed = false;
  TurnBatch? pending;
  int? slot;
  double progress = 0;
  String? error;
  void add(Iterable<DraftInput> inputs) {
    for (final input in inputs) {
      if (closed ||
          busy ||
          _items.length >= 10 ||
          _items.containsKey(input.key)) {
        unawaited(input.release());
        continue;
      }
      _items[input.key] = input;
    }
    if (!closed) notifyListeners();
  }

  void remove(String key) {
    if (busy || pending?.unknown == true) return;
    final item = _items.remove(key);
    if (item != null) unawaited(item.release());
    error = null;
    slot = null;
    notifyListeners();
  }

  void finish({required bool sent, Object? failure}) {
    if (closed) return;
    if (sent) {
      for (final item in items) {
        unawaited(item.release());
      }
      _items.clear();
    }
    if (failure is InputFailure && failure.slot != null) slot = failure.slot;
    busy = false;
    progress = 0;
    if (pending?.unknown != true) pending = null;
    error = sent || failure == null
        ? null
        : failure is InputFailure
        ? failure.code
        : 'unavailable';
    notifyListeners();
  }

  TurnBatch freeze(bool Function() current) {
    if (busy || pending?.unknown == true) throw const InputFailure('unknown');
    final files = items;
    busy = true;
    slot = 0;
    error = null;
    notifyListeners();
    return pending = TurnBatch(
      files.map((f) => f.source).toList(),
      () =>
          !closed &&
          busy &&
          current() &&
          files.every((f) => f.valid?.call() ?? true),
      progress: (i, value) {
        if (!closed) {
          slot = i;
          progress = value;
          notifyListeners();
        }
      },
    );
  }

  @override
  void dispose() {
    closed = true;
    for (final item in items) {
      unawaited(item.release());
    }
    super.dispose();
  }
}

// Confirm purpose before invoking a platform picker. The OS grants access
// only to the selected items. A dismissal never grants future access.
Future<bool> _requestInputAccess(BuildContext c, int action) async {
  final (title, reason, allow) = switch (action) {
    0 => (
      _label(c, '允许使用相机？', 'Allow camera access?'),
      _label(c, '拍摄一张照片并添加到当前草稿。', 'Take a photo for this draft.'),
      _label(c, '打开相机', 'Open camera'),
    ),
    1 => (
      _label(c, '允许访问相册？', 'Allow photo access?'),
      _label(
        c,
        '只读取你在系统相册中选中的照片和视频，用于预览和添加附件。',
        'Only the photos and videos you select in the system picker will be read for preview and attachment.',
      ),
      _label(c, '选择照片或视频', 'Choose media'),
    ),
    _ => (
      _label(c, '允许读取文件？', 'Allow file access?'),
      _label(
        c,
        '浏览已授权的文件列表。访问本机存储时，请在系统文件选择器中授权要添加的文件。',
        'Browse available files. Grant access to individual device files in the system picker.',
      ),
      _label(c, '选择文件', 'Choose files'),
    ),
  };
  return await showDialog<bool>(
        context: c,
        builder: (d) => AlertDialog(
          title: Text(title),
          content: Text(
            reason +
                _label(
                  c,
                  '确认发送前不会上传附件。',
                  ' Attachments are not uploaded until you confirm sending.',
                ),
          ),
          actions: [
            TextButton(
              key: const ValueKey('attachment-access-deny'),
              onPressed: () => Navigator.pop(d, false),
              child: Text(_label(c, '暂不允许', 'Not now')),
            ),
            FilledButton(
              key: const ValueKey('attachment-access-allow'),
              onPressed: () => Navigator.pop(d, true),
              child: Text(allow),
            ),
          ],
        ),
      ) ??
      false;
}

Future<DraftInput> _pickedInput(
  Map<dynamic, dynamic> row, {
  bool document = false,
}) async {
  final file = File(row['path'] as String);
  final name = row['name'] as String? ?? file.uri.pathSegments.last;
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file ||
      stat.size <= 0 ||
      stat.size > 64 << 20) {
    throw const InputFailure('size');
  }
  final extension = name.split('.').last.toLowerCase();
  final photo = const {
    'jpg',
    'jpeg',
    'png',
    'gif',
    'webp',
    'heic',
  }.contains(extension);
  return DraftInput(
    '${document ? 'file' : 'media'}:${row['id'] ?? file.path}',
    name,
    TurnSource(extension, stat.size, () async* {
      Future<void> validate() async {
        final now = await file.stat();
        if (now.modified != stat.modified || now.size != stat.size) {
          throw const InputFailure('changed');
        }
      }

      await validate();
      yield* file.openRead();
      await validate();
    }),
    cached: file,
    thumbnail: photo ? file.path : row['thumbnail'] as String?,
    duration: row['duration'] as String?,
  );
}

Future<void> selectInputs(
  BuildContext context,
  AttachmentDraft draft,
  ResourceCenterController? resources,
  CloudWorkspacePluginController? shared,
) async {
  if (draft.busy || draft.pending?.unknown == true) return;
  FocusScope.of(context).unfocus();
  final action = await showModalBottomSheet<int>(
    context: context,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(25)),
    ),
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(17, 20, 17, 24),
        child: Row(
          children: [
            for (final (index, pair) in [
              (Icons.photo_camera_outlined, _label(c, '拍照', 'Camera')),
              (
                Icons.photo_library_outlined,
                _label(c, '照片 / 视频', 'Photos / video'),
              ),
              (Icons.attach_file, _label(c, '文件', 'Files')),
            ].indexed) ...[
              if (index > 0) const SizedBox(width: 9),
              Expanded(
                child: Material(
                  color: Theme.of(
                    c,
                  ).colorScheme.surfaceContainerHighest.withValues(alpha: .6),
                  borderRadius: BorderRadius.circular(16),
                  child: InkWell(
                    key: ValueKey('attachment-action-$index'),
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => Navigator.pop(c, index),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 91),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(pair.$1, size: 25),
                          const SizedBox(height: 7),
                          Text(
                            pair.$2,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
  if (action == null || !context.mounted || draft.closed) return;
  final remaining = 10 - draft.items.length;
  if (remaining <= 0) throw const InputFailure('size');
  if (!await _requestInputAccess(context, action) ||
      !context.mounted ||
      draft.closed ||
      draft.busy) {
    return;
  }
  if (action == 2) {
    final result = await showModalBottomSheet<List<DraftInput>>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (c) => FractionallySizedBox(
        heightFactor: .94,
        child: _FilePicker(resources, shared, draft.items),
      ),
    );
    if (result != null) draft.add(result);
    return;
  }
  const channel = MethodChannel('io.openmuse/turn_media');
  List<dynamic>? rows;
  try {
    rows = await channel.invokeListMethod<dynamic>(
      action == 0 ? 'camera' : 'media',
      remaining,
    );
  } on MissingPluginException {
    if (action != 1) rethrow;
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.media,
      allowMultiple: true,
      withData: false,
    );
    rows = picked?.files
        .where((f) => f.path != null)
        .map((f) => {'path': f.path, 'name': f.name})
        .toList();
  }
  for (final row in rows ?? []) {
    draft.add([await _pickedInput(row as Map)]);
  }
}

Future<bool> confirmInputs(
  BuildContext c,
  AttachmentDraft draft,
  String target,
) async {
  final n = draft.items.length;
  return await showDialog<bool>(
        context: c,
        builder: (d) => AlertDialog(
          title: Text(_label(c, '发送附件', 'Send attachments')),
          content: Text(
            _label(
              c,
              '将 $n 个附件传给「$target」，供本轮任务和所选模型处理。运行结束后清理临时文件。',
              'Transfer $n files to $target for this turn and the selected model. Temporary inputs are removed after the run.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text(_label(c, '取消', 'Cancel')),
            ),
            FilledButton(
              key: const ValueKey('approve-inputs'),
              onPressed: () => Navigator.pop(d, true),
              child: Text(_label(c, '发送', 'Send')),
            ),
          ],
        ),
      ) ??
      false;
}

String attachmentPrompt(BuildContext c, int n) =>
    _label(c, '请查看这 $n 个附件。', 'Please review these $n attachments.');
void showInputFailure(
  BuildContext c,
  AttachmentDraft draft, {
  bool selection = false,
}) {
  final slot = draft.slot;
  final prefix = slot != null && slot < draft.items.length
      ? '${draft.items[slot].name} · '
      : '';
  final reason = selection
      ? _label(
          c,
          '无法选择，请检查权限或重试',
          'Could not select. Check permissions and retry.',
        )
      : switch (draft.pending?.unknown == true ? 'unknown' : draft.error) {
          'unknown' => _label(
            c,
            '正在核对发送结果，再次点击只查询状态',
            'Delivery unconfirmed. Tap send to check status only.',
          ),
          'changed' => _label(
            c,
            '文件已更改，请重新选择',
            'File changed. Select it again.',
          ),
          'revoked' => _label(
            c,
            '权限或目标已变化，请重新确认',
            'Access or destination changed. Confirm again.',
          ),
          'size' => _label(c, '附件大小不符合要求', 'Unsupported attachment size'),
          'unsupported' => _label(
            c,
            '此目标暂不支持该附件',
            'Unsupported attachment or destination',
          ),
          _ => _label(
            c,
            '附件未发送，请检查连接与权限',
            'Not sent. Check your connection and access.',
          ),
        };
  ScaffoldMessenger.of(
    c,
  ).showSnackBar(SnackBar(content: Text(prefix + reason)));
}
