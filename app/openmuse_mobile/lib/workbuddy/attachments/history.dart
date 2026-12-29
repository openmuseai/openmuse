part of 'attachments.dart';

/// One immutable folder per accepted message. No external file names, user
/// identifiers or remote paths are used as path components.
class AttachmentHistory {
  AttachmentHistory(this._root, String environment, String account)
    : _account = _hash([environment, account]);

  final Future<Directory> Function() _root;
  final String _account;
  Future<Directory>? _directory;

  static String _hash(List<String> parts) =>
      sha256.convert(utf8.encode(jsonEncode(parts))).toString();

  static Future<Directory> privateRoot() async {
    const channel = MethodChannel('io.openmuse/turn_media');
    final path = await channel.invokeMethod<String>('historyDirectory');
    if (path == null || path.isEmpty) throw const InputFailure('unavailable');
    return Directory(path);
  }

  Future<Directory> _folder(String device, String session, String id) async {
    final root = await (_directory ??= _root());
    return Directory('${root.path}/$_account/${_hash([device, session, id])}');
  }

  Future<void> save(
    String device,
    String session,
    String id,
    List<DraftInput> items,
  ) async {
    final target = await _folder(device, session, id);
    if (await target.exists()) return;
    await target.parent.create(recursive: true);
    final staging = await target.parent.createTemp('.pending-');
    try {
      final rows = <Map<String, Object?>>[];
      for (final (i, item) in items.indexed) {
        final ext = item.source.extension;
        final ref = item.reference;
        final cover = item.thumbnail;
        final separateCover = cover != null && cover != item.cached?.path;
        if (ref == null) {
          final file = File('${staging.path}/$i.bin');
          await item.source.open().pipe(file.openWrite());
          if (await file.length() != item.source.length) {
            throw const InputFailure('changed');
          }
          if (separateCover) await File(cover).copy('${staging.path}/$i.jpg');
        }
        rows.add({
          'name': item.name,
          'ext': ext,
          'size': item.source.length,
          if (ref != null) 'reference': ref.toJson(),
          if (cover != null) 'thumb': separateCover ? 'cover' : 'self',
          if (item.duration != null) 'duration': item.duration,
        });
      }
      await File(
        '${staging.path}/manifest.json',
      ).writeAsString(jsonEncode(rows), flush: true);
      await staging.rename(target.path);
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }

  Future<List<DraftInput>> load(
    String device,
    String session,
    String id,
    ResourceCenterController? resources,
  ) async {
    try {
      final dir = await _folder(device, session, id);
      final manifest = File('${dir.path}/manifest.json');
      if (!await manifest.exists() || await manifest.length() > 256 * 1024) {
        return const [];
      }
      final rows = jsonDecode(await manifest.readAsString()) as List;
      if (rows.length > 10) return const [];
      final result = <DraftInput>[];
      for (final (i, row) in rows.indexed) {
        final size = row['size'] as int;
        final ext = row['ext'] as String;
        final name = row['name'] as String;
        final ref = row['reference'];
        if (ref != null) {
          final pinned = ResourceReference.fromJson(ref);
          result.add(
            DraftInput(
              '$id/$i',
              name,
              TurnSource(ext, size, () async* {
                if (resources == null || !pinned.pinned) {
                  throw const InputFailure('revoked');
                }
                final record = await resources.describe(pinned.identity);
                if (record.version != pinned.version) {
                  throw const InputFailure('changed');
                }
                final current = await DraftInput.resource(resources, record);
                yield* current.source.open();
              }),
              reference: pinned,
            ),
          );
          continue;
        }
        final file = File('${dir.path}/$i.bin');
        if (!await file.exists() || await file.length() != size) continue;
        result.add(
          DraftInput(
            '$id/$i',
            name,
            TurnSource(ext, size, () => file.openRead()),
            cached: file,
            duration: row['duration'] as String?,
            thumbnail: switch (row['thumb']) {
              'self' => file.path,
              'cover' => '${dir.path}/$i.jpg',
              _ => null,
            },
          ),
        );
      }
      return result;
    } on Object {
      // A missing or malformed local record must not hide the text message.
      return const [];
    }
  }
}
