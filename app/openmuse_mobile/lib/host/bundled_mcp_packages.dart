import 'package:flutter/services.dart';
import 'package:openmuse_mobile_plugin_market/openmuse_mobile_plugin_market.dart';

/// Installed application composition, independent of any remote catalog.
const _updatedSlides = bool.fromEnvironment('OPENMUSE_SLIDES_098');
const bundledMcpPackagePins = _updatedSlides
    ? {
        'io.openmuse/genoffice-pptx@0.9.8':
            '659506c88748c81acde16e0752c390402460dd444546fe9b095e327d8ba59373',
      }
    : {
        'io.openmuse/genoffice-pptx@0.9.7':
            '6ad77f3f678adc30782f58b4001ee277a79cd111d3b56d420a31459850ea75da',
      };
const bundledSlidesAsset = !_updatedSlides
    ? 'assets/bundled/slides-0.9.7.mcpb'
    : 'assets/bundled/slides-0.9.8.mcpb';
final bundledSlidesEntry = RemoteMcpEntry.fromRecord({
  'server': {
    'name': 'io.openmuse/genoffice-pptx',
    'title': 'Slides',
    'description': 'Presentations',
    'version': _updatedSlides ? '0.9.8' : '0.9.7',
    'packages': [
      {
        'registryType': 'mcpb',
        'identifier': 'asset:/$bundledSlidesAsset',
        'fileSha256': bundledMcpPackagePins.values.single,
      },
    ],
  },
});

/// Uses the existing digest verification, atomic extraction and MCP discovery.
/// No server is contacted or executed. A missing local cache can be repaired
/// from the installed app; unrelated and legacy installation files are retained.
Future<void> installBundledMcpPackages(
  RemoteMcpMarket market, {
  AssetBundle? assets,
}) async {
  final entry = bundledSlidesEntry;
  final policy = market.allowedPackages;
  if (policy != null &&
      policy['${entry.name}@${entry.version}'] != entry.packageSha256) {
    return; // An explicit internal candidate override owns this identity.
  }
  final current = await market.installedEntries();
  if (current.any(
        (item) =>
            item.name == entry.name &&
            item.version == entry.version &&
            item.packageSha256 == entry.packageSha256,
      ) &&
      market.hasOfflineUi(entry) &&
      await market.mcpAppDocument(entry) != null) {
    return;
  }
  final data = await (assets ?? rootBundle).load(bundledSlidesAsset);
  await market.install(
    entry,
    bundledArtifact: data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    ),
  );
}
