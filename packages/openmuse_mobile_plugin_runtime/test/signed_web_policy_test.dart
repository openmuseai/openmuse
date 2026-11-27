import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile_plugin_runtime/openmuse_mobile_plugin_runtime.dart';

void main() {
  test(
    'signed Web only: installs and restores proof, rejects QuickJS and legacy hashes',
    () async {
      final dir = await Directory.systemTemp.createTemp('signed-web-policy-');
      addTearDown(() => dir.delete(recursive: true));
      final keyPair = await Ed25519().newKeyPair();
      final key = await keyPair.extractPublicKey();
      final all =
          (jsonDecode(await File('assets/market.json').readAsString()) as List)
              .cast<Map>();
      final web = MobileMarketEntry.fromJson(
        Map<String, Object?>.from(
          all.singleWhere((e) => e['bundle'] == 'task-board.json'),
        ),
      );
      final bytes = await File('assets/${web.bundle}').readAsBytes();
      final js = MobileMarketEntry.fromJson(
        Map<String, Object?>.from(
          all.firstWhere((e) => e['runtime'] == 'quickjs'),
        ),
      );
      final old = MobilePluginStore(dir);
      await old.install(web, bytes);
      final store = MobilePluginStore(
        dir,
        downloadPolicy: MobilePluginDownloadPolicy.signedWebOnly,
        trustedWebPublicKey: key.bytes,
      );
      await store.restore();
      expect(store.installedBundles, isEmpty);
      expect(store.quarantinedPluginIds, contains(web.id));
      await expectLater(store.install(web, bytes), throwsFormatException);
      await expectLater(
        store.install(js, await File('assets/${js.bundle}').readAsBytes()),
        throwsStateError,
      );
      final payload = utf8.encode(
        jsonEncode({
          'schema': 'openmuse-mobile-market/v1',
          'sequence': 2,
          'expiresAt': DateTime.now()
              .toUtc()
              .add(const Duration(days: 1))
              .toIso8601String(),
          'plugins': [
            {
              'id': web.id,
              'version': web.version,
              'sha256': web.sha256,
              'runtime': 'webview',
            },
          ],
        }),
      );
      final sig = await Ed25519().sign(payload, keyPair: keyPair);
      final trusted = web.withCatalogProof(
        MobileCatalogProof(base64Encode(payload), base64Encode(sig.bytes)),
      );
      final oversizedPayload = utf8.encode(
        jsonEncode({
          ...jsonDecode(utf8.decode(payload)) as Map,
          'padding': List.filled(800 * 1024, 'x').join(),
        }),
      );
      final oversizedSignature = await Ed25519().sign(
        oversizedPayload,
        keyPair: keyPair,
      );
      await expectLater(
        store.install(
          web.withCatalogProof(
            MobileCatalogProof(
              base64Encode(oversizedPayload),
              base64Encode(oversizedSignature.bytes),
            ),
          ),
          bytes,
        ),
        throwsFormatException,
      );
      expect(store.installedBundles, isEmpty);
      await store.install(trusted, bytes);
      expect(store.isEnabled(web.id), isTrue);
      final restored = MobilePluginStore(
        dir,
        downloadPolicy: MobilePluginDownloadPolicy.signedWebOnly,
        trustedWebPublicKey: key.bytes,
      );
      await restored.restore();
      expect(restored.isEnabled(web.id), isTrue);
      final wrongKey = MobilePluginStore(
        dir,
        downloadPolicy: MobilePluginDownloadPolicy.signedWebOnly,
        trustedWebPublicKey: List.filled(32, 0),
      );
      await wrongKey.restore();
      expect(wrongKey.installedBundles, isEmpty);
      // A label cannot turn executable QuickJS into an allowed Web artifact.
      final spoof = MobileMarketEntry(
        id: js.id,
        name: js.name,
        version: js.version,
        description: js.description,
        author: js.author,
        platforms: js.platforms,
        bundle: js.bundle,
        sha256: js.sha256,
        runtime: 'webview',
        catalogProof: trusted.catalogProof,
      );
      await expectLater(
        store.install(spoof, await File('assets/${js.bundle}').readAsBytes()),
        throwsStateError,
      );
    },
  );
  test(
    'an interrupted commit keeps current version and an immutable version cannot be overwritten',
    () async {
      final dir = await Directory.systemTemp.createTemp('web-atomic-');
      addTearDown(() => dir.delete(recursive: true));
      final all =
          (jsonDecode(await File('assets/market.json').readAsString()) as List)
              .cast<Map>();
      final entry = MobileMarketEntry.fromJson(
        Map<String, Object?>.from(
          all.singleWhere((e) => e['bundle'] == 'task-board.json'),
        ),
      );
      final bytes = await File('assets/${entry.bundle}').readAsBytes();
      final store = MobilePluginStore(dir);
      await store.install(entry, bytes);
      final data = Map<String, Object?>.from(
        jsonDecode(utf8.decode(bytes)) as Map,
      );
      data['version'] = '0.3.0';
      final manifest = data['manifest'] as Map;
      manifest['version'] = '0.3.0';
      final next = utf8.encode(jsonEncode(data));
      final newEntry = MobileMarketEntry(
        id: entry.id,
        name: entry.name,
        version: '0.3.0',
        description: entry.description,
        author: entry.author,
        platforms: entry.platforms,
        bundle: entry.bundle,
        sha256: sha256.convert(next).toString(),
        runtime: 'webview',
      );
      final state = File('${dir.path}/state.json');
      final previous = await state.readAsBytes();
      await Directory('${state.path}.tmp').create();
      await expectLater(
        store.install(newEntry, next),
        throwsA(isA<FileSystemException>()),
      );
      expect(store.installed(entry.id)!.version, entry.version);
      expect(await state.readAsBytes(), previous);
      await Directory('${state.path}.tmp').delete();
      await store.install(newEntry, next);
      expect(store.installed(entry.id)!.version, '0.3.0');
      await store.rollback(entry.id);
      expect(store.installed(entry.id)!.version, entry.version);
      final mutated = utf8.encode(
        utf8.decode(bytes).replaceFirst('本地交互演示', '本地安全演示'),
      );
      final changed = MobileMarketEntry(
        id: entry.id,
        name: entry.name,
        version: entry.version,
        description: entry.description,
        author: entry.author,
        platforms: entry.platforms,
        bundle: entry.bundle,
        sha256: sha256.convert(mutated).toString(),
      );
      await expectLater(store.install(changed, mutated), throwsFormatException);
    },
  );
}
