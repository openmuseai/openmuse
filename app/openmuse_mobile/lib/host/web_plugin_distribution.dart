import 'dart:convert';
import 'dart:io';
import 'package:openmuse_mobile_plugin_runtime/openmuse_mobile_plugin_runtime.dart';

/// Deployment-owned public configuration. No signing key or credential is
/// embedded. Without an index/key the reviewed bundled composition remains.
final class MobileWebPluginDistribution {
  MobileWebPluginDistribution({
    required Directory directory,
    required bool Function() allowInstall,
    String indexUrl = const String.fromEnvironment(
      'OPENMUSE_WEB_PLUGIN_INDEX_URL',
    ),
    String publicKey = const String.fromEnvironment(
      'OPENMUSE_WEB_PLUGIN_PUBLIC_KEY',
    ),
  }) {
    if (indexUrl.isEmpty && publicKey.isEmpty) {
      source = const BundledMobileMarketSource(officialRelease: true);
      store = MobilePluginStore(
        directory,
        allowInstall: allowInstall,
        downloadPolicy: MobilePluginDownloadPolicy.signedWebOnly,
      );
      return;
    }
    final uri = Uri.tryParse(indexUrl);
    final key = base64Decode(publicKey);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        key.length != 32) {
      throw const FormatException('Invalid signed Web plugin distribution');
    }
    source = SignedHttpMobileMarketSource(
      indexUri: uri,
      publicKey: key,
      sequenceFile: File('${directory.path}/catalog-sequence'),
    );
    store = MobilePluginStore(
      directory,
      allowInstall: allowInstall,
      downloadPolicy: MobilePluginDownloadPolicy.signedWebOnly,
      trustedWebPublicKey: key,
    );
  }
  late final MobilePluginStore store;
  late final MobileMarketSource source;
}
