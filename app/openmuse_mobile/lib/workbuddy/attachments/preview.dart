part of 'attachments.dart';

typedef AttachmentPreview = Widget Function(DraftInput input);

/// Override a single format (including its tap destination) without changing
/// the conversation, picker or the layout of other formats.
class AttachmentView {
  const AttachmentView(
    this.placeholder,
    this.preview, {
    this.media = false,
    this.video = false,
  });
  final AttachmentPreview placeholder, preview;
  final bool media, video;
}

class AttachmentViews {
  const AttachmentViews(this.registry, {this.overrides = const {}});
  final OpenMusePluginRegistry? registry;
  final Map<String, AttachmentView> overrides;

  AttachmentView forFile(DraftInput file) {
    final ext = file.source.extension.toLowerCase();
    return overrides[ext] ??
        switch (ext) {
          'jpg' ||
          'jpeg' ||
          'png' ||
          'gif' ||
          'heic' ||
          'webp' => AttachmentView(_photoTile, _photoPage, media: true),
          'mp4' || 'mov' || 'm4v' || 'webm' || 'mkv' || 'avi' => AttachmentView(
            _videoTile,
            _videoPage,
            media: true,
            video: true,
          ),
          'pdf' => AttachmentView(
            _pdfIcon,
            (input) =>
                _Document(input, pdf: registry?.plugin('io.openmuse/pdf')),
          ),
          'docx' => AttachmentView(_wordIcon, (input) => _Document(input)),
          _ => AttachmentView(_fileIcon, _details),
        };
  }

  void open(BuildContext c, DraftInput item) {
    final page = forFile(item).preview;
    Navigator.of(c).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          appBar: AppBar(
            title: Text(item.name, overflow: TextOverflow.ellipsis),
          ),
          body: SafeArea(
            child: item.valid?.call() == false ? _Unavailable() : page(item),
          ),
        ),
      ),
    );
  }
}

class _Unavailable extends StatelessWidget {
  @override
  Widget build(BuildContext context) =>
      Center(child: Text(_label(context, '暂时无法预览', 'Preview unavailable')));
}

Widget _thumbnail(DraftInput item, IconData fallback, {int width = 220}) {
  final path = item.thumbnail;
  final icon = Center(child: Icon(fallback));
  return path == null
      ? icon
      : Image.file(
          File(path),
          fit: BoxFit.cover,
          cacheWidth: width,
          errorBuilder: (_, _, _) => icon,
        );
}

Widget _photoTile(DraftInput item) => _thumbnail(item, Icons.image_outlined);

Widget _photoPage(DraftInput item) => _ReadPreview(
  item,
  (bytes) => SizedBox.expand(
    child: InteractiveViewer(
      maxScale: 5,
      child: Image.memory(
        bytes,
        fit: BoxFit.contain,
        cacheWidth: 2400,
        errorBuilder: (_, _, _) => _Unavailable(),
      ),
    ),
  ),
);

class _ReadPreview extends StatefulWidget {
  const _ReadPreview(this.input, this.render);
  final DraftInput input;
  final Widget Function(Uint8List) render;
  @override
  State<_ReadPreview> createState() => _ReadPreviewState();
}

class _ReadPreviewState extends State<_ReadPreview> {
  Future<Uint8List> _read() async {
    final source = widget.input.source;
    final data = BytesBuilder(copy: false);
    await for (final chunk in source.open()) {
      if (!mounted || data.length + chunk.length > source.length) {
        throw const InputFailure('changed');
      }
      data.add(chunk);
    }
    if (data.length != source.length || widget.input.valid?.call() == false) {
      throw const InputFailure('changed');
    }
    return data.takeBytes();
  }

  late final content = _read().then((bytes) => widget.render(bytes));
  @override
  Widget build(BuildContext c) => FutureBuilder<Widget>(
    future: content,
    builder: (_, snapshot) => snapshot.hasError
        ? _Unavailable()
        : snapshot.data ?? const Center(child: CircularProgressIndicator()),
  );
}
