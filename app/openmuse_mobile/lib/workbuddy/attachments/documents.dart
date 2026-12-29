part of 'attachments.dart';

Widget _pdfIcon(DraftInput _) => const Icon(
  Icons.picture_as_pdf_rounded,
  color: Color(0xfff4565c),
  size: 26,
);
Widget _wordIcon(DraftInput _) =>
    const Icon(Icons.description_rounded, color: Color(0xff3975db), size: 26);
Widget _fileIcon(DraftInput _) =>
    const Icon(Icons.insert_drive_file_outlined, size: 25);
Widget _details(DraftInput item) => Center(
  child: ListTile(
    leading: _fileIcon(item),
    title: Text(item.name),
    subtitle: Text(_size(item.source.length)),
  ),
);

class _Document extends StatelessWidget {
  const _Document(this.item, {this.pdf});
  final DraftInput item;
  final Object? pdf;
  @override
  Widget build(BuildContext c) => _ReadPreview(item, (bytes) {
    if (item.source.extension == 'pdf') {
      final reader = pdf;
      return reader is OpenMusePdfComponent
          ? reader.previewBytes(bytes, name: item.name)
          : _Unavailable();
    }
    return FutureBuilder<String>(
      future: compute(_wordText, bytes),
      builder: (context, result) {
        if (result.hasError) return _Unavailable();
        if (!result.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SelectableText(
            result.requireData,
            style: const TextStyle(fontSize: 16, height: 1.6),
          ),
        );
      },
    );
  });
}

// Read just the Word body. Never unpack paths, macros or external relationships.
String _wordText(Uint8List data) {
  final body = ZipDecoder().decodeBytes(data).findFile('word/document.xml');
  if (body == null || body.size <= 0 || body.size > 4 << 20) {
    throw const FormatException();
  }
  final xml = utf8.decode(body.content);
  if (xml.contains('<!DOCTYPE')) throw const FormatException();
  final doc = XmlDocument.parse(xml);
  final text = doc
      .findAllElements('w:p')
      .map((p) => p.findAllElements('w:t').map((n) => n.innerText).join())
      .join('\n')
      .trim();
  if (text.isEmpty) throw const FormatException();
  return text;
}
