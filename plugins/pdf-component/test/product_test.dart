import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_pdf_component/src/product.dart';

class _ChangedAsset extends CachingAssetBundle {
  _ChangedAsset(this.file);
  final String file;
  @override
  Future<ByteData> load(String key) async {
    final data = await rootBundle.load(key);
    if (!key.endsWith('/$file')) return data;
    final copy = Uint8List.fromList(Uint8List.sublistView(data));
    copy[0] ^= 1;
    return ByteData.sublistView(copy);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('bundled product authorizes reading', () => verifyReader(rootBundle));
  for (final file in [
    'catalog.json',
    'catalog.signature.json',
    'features.json',
  ]) {
    test('rejects a modified $file', () async {
      await expectLater(
        verifyReader(_ChangedAsset(file)),
        throwsFormatException,
      );
    });
  }
}
