import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';

const productId = 'io.openmuse/pdf';
const productVersion = '0.1.33';

// Only consume the signed reader feature table. Executable server entries,
// editing commands and product archives are never loaded by the client.
Future<void> verifyReader(AssetBundle bundle) async {
  const root = 'packages/openmuse_pdf_component/assets/';
  Future<Uint8List> read(String name) async =>
      Uint8List.sublistView(await bundle.load('$root$name'));

  final catalog = await read('catalog.json');
  final signature = jsonDecode(
    utf8.decode(await read('catalog.signature.json')),
  );
  final key = SimplePublicKey(
    base64Decode('VMLmXsh31IFvuIxIzjYsxwSJa4wY8mBs1yKKuEKWAys='),
    type: KeyPairType.ed25519,
  );
  if (signature['algorithm'] != 'Ed25519' ||
      signature['keyId'] != 'pdf-dev-2026' ||
      !await Ed25519().verify(
        catalog,
        signature: Signature(
          base64Decode(signature['signature']),
          publicKey: key,
        ),
      )) {
    throw const FormatException('Invalid PDF product signature');
  }
  final manifest = jsonDecode(utf8.decode(catalog));
  if (manifest['profile'] != 'openmuse-signed-resources/1' ||
      manifest['productId'] != productId ||
      manifest['version'] != productVersion) {
    throw const FormatException('Unexpected PDF product');
  }
  final entry = (manifest['entries'] as List).singleWhere(
    (item) => item['path'] == 'product/features.json',
  );
  final bytes = await read('features.json');
  if (bytes.length != entry['bytes'] ||
      sha256.convert(bytes).toString() != entry['sha256']) {
    throw const FormatException('PDF feature digest mismatch');
  }
  final table = jsonDecode(utf8.decode(bytes));
  final enabled = {
    for (final item in table['features'] as List)
      if (item['defaultEnabled'] == true) item['id'],
  };
  if (table['profile'] != 'openmuse-pdf-features/1' ||
      !enabled.containsAll({'pdf.read', 'pdf.view'})) {
    throw const FormatException('PDF viewing unavailable');
  }
}
