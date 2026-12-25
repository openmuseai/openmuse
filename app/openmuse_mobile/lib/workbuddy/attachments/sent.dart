part of 'attachments.dart';

/// The shell owns the picked copies. Never put paths or bytes into wire events.
class SentInputs extends ChangeNotifier {
  final _turns = <(String, String), List<DraftInput>>{};
  int _bytes = 0;
  void keep(String session, String id, List<DraftInput> items) {
    final key = (session, id);
    if (_turns.containsKey(key)) return;
    _turns[key] = items;
    for (final item in items) {
      _bytes += item.source.length;
    }
    while (_turns.length > 24 || _bytes > (128 << 20)) {
      _releaseFirst();
    }
    notifyListeners();
  }

  void _releaseFirst() {
    for (final file in _turns.remove(_turns.keys.first)!) {
      _bytes -= file.source.length;
      unawaited(file.release());
    }
  }

  void clear() {
    while (_turns.isNotEmpty) {
      _releaseFirst();
    }
  }

  Widget wrap(Widget child, AttachmentViews views) => DshUserMessageScope(
    decorate: (session, id, message) => ListenableBuilder(
      listenable: this,
      child: message,
      builder: (c, body) {
        final files = _turns[(session, id)];
        if (files == null) return body!;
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
            body!,
          ],
        );
      },
    ),
    child: child,
  );
}
