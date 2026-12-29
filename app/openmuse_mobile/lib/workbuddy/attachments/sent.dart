part of 'attachments.dart';

typedef _MessageKey = (String, String, String);

/// Keep hot copies bounded. Eviction here never deletes the durable archive.
class SentInputs extends ChangeNotifier {
  AttachmentHistory? history;
  final _turns = <_MessageKey, List<DraftInput>>{};
  final _writes = <_MessageKey, Future<void>>{};
  int _bytes = 0;

  Future<void> keep(
    String session,
    String id,
    List<DraftInput> items, {
    String device = '',
  }) async {
    final key = (device, session, id);
    if (_turns.containsKey(key)) return;
    _turns[key] = items;
    for (final item in items) {
      _bytes += item.source.length;
    }
    final archive = history;
    if (archive != null) {
      _writes[key] = archive.save(device, session, id, items).catchError((
        Object error,
      ) {
        // Upload was already accepted. Never turn a local I/O error into a retry.
        debugPrint('Attachment history unavailable: ${error.runtimeType}');
      });
    }
    while (_turns.length > 24 || _bytes > 128 << 20) {
      _releaseFirst();
    }
    notifyListeners();
    await _writes[key];
  }

  void _releaseFirst() {
    final key = _turns.keys.first;
    final writing = _writes.remove(key);
    for (final file in _turns.remove(key)!) {
      _bytes -= file.source.length;
      unawaited(
        writing == null ? file.release() : writing.then((_) => file.release()),
      );
    }
  }

  void clear() {
    while (_turns.isNotEmpty) {
      _releaseFirst();
    }
    history = null;
  }

  Widget wrap(
    Widget child,
    AttachmentViews views, {
    String device = '',
    ResourceCenterController? resources,
  }) {
    final archive = history;
    return DshUserMessageScope(
      decorate: (session, id, message) => ListenableBuilder(
        listenable: this,
        child: message,
        builder: (c, body) {
          final key = (device, session, id);
          final files = _turns[key];
          if (files != null) return _message(files, views, body!);
          if (archive == null || archive != history) return body!;
          return _RestoredMessage(
            key: ValueKey((archive, key, resources)),
            load: () => archive.load(device, session, id, resources),
            render: (files) => _message(files, views, body!),
          );
        },
      ),
      child: child,
    );
  }

  Widget _message(List<DraftInput> files, AttachmentViews views, Widget body) {
    if (files.isEmpty) return body;
    final regular = files.where((f) => !views.forFile(f).video).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (regular.isNotEmpty) _Rail(regular, views),
        for (final file in files.where((f) => views.forFile(f).video))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _VideoCard(file, views),
          ),
        const SizedBox(height: 8),
        body,
      ],
    );
  }
}

/// Resolve once per mounted message, not on every streaming update.
class _RestoredMessage extends StatefulWidget {
  const _RestoredMessage({
    required super.key,
    required this.load,
    required this.render,
  });
  final Future<List<DraftInput>> Function() load;
  final Widget Function(List<DraftInput>) render;
  @override
  State<_RestoredMessage> createState() => _RestoredMessageState();
}

class _RestoredMessageState extends State<_RestoredMessage> {
  late final files = widget.load();
  @override
  Widget build(BuildContext context) => FutureBuilder<List<DraftInput>>(
    future: files,
    builder: (_, snapshot) => widget.render(snapshot.data ?? const []),
  );
}
