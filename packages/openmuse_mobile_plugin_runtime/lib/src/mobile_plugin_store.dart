import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as signatures;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

import 'mobile_widget_catalog.dart';

enum MobilePluginDownloadPolicy { development, bundledOnly, signedWebOnly }

/// Retained signed bytes, never a caller's assertion that verification passed.
final class MobileCatalogProof {
  const MobileCatalogProof(this.payload, this.signature);
  final String payload, signature;
  Map<String, Object?> toJson() => {'payload': payload, 'signature': signature};
  static MobileCatalogProof? fromJson(Object? value) =>
      value is Map && value['payload'] is String && value['signature'] is String
      ? MobileCatalogProof(
          value['payload'] as String,
          value['signature'] as String,
        )
      : null;
}

/// A market entry points to a complete, immutable JSON artifact.
@immutable
final class MobileMarketEntry {
  const MobileMarketEntry({
    required this.id,
    required this.name,
    required this.version,
    required this.description,
    required this.author,
    required this.platforms,
    required this.bundle,
    required this.sha256,
    this.source,
    this.categories = const [],
    this.media = const [],
    this.runtime,
    this.permissions,
    this.catalogProof,
  });

  final String id;
  final String name;
  final String version;
  final String description;
  final String author;
  final List<String> platforms;
  final String bundle;
  final String sha256;
  final String? source;
  final List<String> categories;
  final List<MobileMarketMedia> media;

  /// Signed catalog hint for presenting an artifact before installation.
  final String? runtime;
  final List<String>? permissions;
  final MobileCatalogProof? catalogProof;

  MobileMarketEntry withCatalogProof(MobileCatalogProof proof) =>
      MobileMarketEntry(
        id: id,
        name: name,
        version: version,
        description: description,
        author: author,
        platforms: platforms,
        bundle: bundle,
        sha256: sha256,
        source: source,
        categories: categories,
        media: media,
        runtime: runtime,
        permissions: permissions,
        catalogProof: proof,
      );

  factory MobileMarketEntry.fromJson(Map<String, Object?> json) =>
      MobileMarketEntry(
        id: json['id'] as String,
        name: json['name'] as String,
        version: json['version'] as String,
        description: json['description'] as String,
        author: json['author'] as String,
        platforms: (json['platforms'] as List).cast<String>(),
        bundle: json['bundle'] as String,
        sha256: json['sha256'] as String,
        source: json['source'] as String?,
        categories: (json['categories'] as List? ?? const []).cast<String>(),
        runtime: switch (json['runtime']) {
          null => null,
          'webview' => 'webview',
          'quickjs' => 'quickjs',
          _ => throw const FormatException('invalid Mobile market runtime'),
        },
        permissions: json.containsKey('permissions')
            ? (json['permissions'] as List).cast<String>()
            : null,
        media: [
          for (final item in json['media'] as List? ?? const [])
            MobileMarketMedia.fromJson(Map<String, Object?>.from(item as Map)),
        ],
      );
}

@immutable
final class MobileMarketMedia {
  const MobileMarketMedia({required this.type, required this.uri, this.poster});
  final String type;
  final String uri;
  final String? poster;

  factory MobileMarketMedia.fromJson(Map<String, Object?> json) {
    final type = json['type'];
    final uri = json['uri'];
    if (!const {'image', 'gif', 'video'}.contains(type) ||
        uri is! String ||
        uri.isEmpty ||
        (json['poster'] != null && json['poster'] is! String)) {
      throw const FormatException('invalid market media');
    }
    return MobileMarketMedia(
      type: type as String,
      uri: uri,
      poster: json['poster'] as String?,
    );
  }
}

@immutable
final class MobilePluginBundle {
  const MobilePluginBundle({
    required this.id,
    required this.version,
    required this.js,
    required this.manifest,
    this.html,
    this.card,
    this.preview = const [],
  });
  final String id;
  final String version;
  final String js;
  final OpenMusePluginManifestV2 manifest;
  final String? html;
  final OpenMuseWorkbenchCard? card;
  final List<Map<String, Object?>> preview;
  bool get isWebView => html != null;

  factory MobilePluginBundle.fromJson(Map<String, Object?> json) {
    if (json['format'] == 'openmuse-mobile-web/v1') {
      return _webFromJson(json);
    }
    if (json['format'] != 'openmuse-mobile-js/v1' ||
        json['uiProtocol'] != 'a2ui/v0.9' ||
        json['engine'] != 'quickjs' ||
        json['id'] is! String ||
        json['version'] is! String ||
        json['js'] is! String ||
        json['manifest'] is! Map) {
      throw const FormatException('unsupported Mobile plugin bundle');
    }
    final manifest = OpenMusePluginManifestV2.fromJson(json['manifest']);
    if (manifest.id != json['id'] ||
        manifest.version != json['version'] ||
        manifest.uiRuntime.kind != OpenMuseUiRuntimeKind.a2ui ||
        manifest.executionConnector.kind !=
            OpenMuseExecutionConnectorKind.quickjs ||
        manifest.artifacts.isEmpty ||
        manifest.artifacts.any(
          (artifact) =>
              artifact.kind != OpenMuseArtifactKind.jsBundle ||
              artifact.digest.value !=
                  sha256.convert(utf8.encode(json['js'] as String)).toString(),
        )) {
      throw const FormatException(
        'Mobile plugin manifest does not match JS artifact',
      );
    }
    return MobilePluginBundle(
      id: json['id'] as String,
      version: json['version'] as String,
      js: json['js'] as String,
      manifest: manifest,
    );
  }

  static MobilePluginBundle _webFromJson(Map<String, Object?> json) {
    if (json.keys.toSet().difference(const {
          'format',
          'uiProtocol',
          'id',
          'version',
          'html',
          'card',
          'preview',
          'manifest',
        }).isNotEmpty ||
        json['uiProtocol'] != 'a2ui/v0.9' ||
        json['id'] is! String ||
        json['version'] is! String ||
        json['html'] is! String ||
        json['card'] is! Map ||
        json['preview'] is! List ||
        json['manifest'] is! Map) {
      throw const FormatException('unsupported Mobile WebView bundle');
    }
    final html = json['html'] as String;
    if (html.length > 512 * 1024 ||
        !RegExp(r'<head>', caseSensitive: false).hasMatch(html) ||
        !RegExp(r'</html\s*>', caseSensitive: false).hasMatch(html)) {
      throw const FormatException('invalid Mobile WebView document');
    }
    final manifest = OpenMusePluginManifestV2.fromJson(json['manifest']);
    final digest = sha256.convert(utf8.encode(html)).toString();
    if (manifest.id != json['id'] ||
        manifest.version != json['version'] ||
        manifest.uiRuntime.kind != OpenMuseUiRuntimeKind.webView ||
        manifest.uiRuntime.entrypoint != 'index.html' ||
        manifest.executionConnector.kind !=
            OpenMuseExecutionConnectorKind.none ||
        manifest.requestedPermissions.isNotEmpty ||
        manifest.artifacts.isEmpty ||
        manifest.artifacts.any(
          (artifact) =>
              artifact.kind != OpenMuseArtifactKind.webBundle ||
              artifact.digest.value != digest,
        )) {
      throw const FormatException('Mobile WebView manifest mismatch');
    }
    final rawCard = Map<String, Object?>.from(json['card'] as Map);
    if (rawCard.keys.toSet().difference(const {
          'title',
          'summary',
          'columns',
          'height',
        }).isNotEmpty ||
        rawCard['title'] is! String ||
        (rawCard['title'] as String).trim().isEmpty ||
        rawCard['summary'] is! String ||
        !const [1, 2].contains(rawCard['columns']) ||
        !const ['small', 'medium', 'large'].contains(rawCard['height'])) {
      throw const FormatException('invalid Mobile workbench card');
    }
    final messages = (json['preview'] as List)
        .map((value) => Map<String, Object?>.from(value as Map))
        .toList(growable: false);
    final surface = MobileWidgetCatalog.surface();
    try {
      MobileWidgetCatalog.apply(surface, messages);
    } finally {
      surface.dispose();
    }
    return MobilePluginBundle(
      id: json['id'] as String,
      version: json['version'] as String,
      js: '',
      html: html,
      card: OpenMuseWorkbenchCard(
        title: rawCard['title'] as String,
        summary: rawCard['summary'] as String,
        columns: rawCard['columns'] as int,
        height: OpenMuseWidgetHeight.values.byName(rawCard['height'] as String),
      ),
      preview: messages,
      manifest: manifest,
    );
  }
}

/// Installation is a Host operation. Artifact bytes are checked before use.
final class MobilePluginStore extends ChangeNotifier {
  MobilePluginStore(
    this.directory, {
    this.allowInstall,
    bool? allowDownloadedPlugins,
    MobilePluginDownloadPolicy? downloadPolicy,
    List<int> trustedWebPublicKey = const [],
  }) : downloadPolicy =
           downloadPolicy ??
           (allowDownloadedPlugins == false
               ? MobilePluginDownloadPolicy.bundledOnly
               : MobilePluginDownloadPolicy.development),
       trustedWebPublicKey = List.unmodifiable(trustedWebPublicKey);
  final bool Function()? allowInstall;

  /// A release can supply all executable plugins in its application binary.
  /// Old downloaded artifacts remain on disk but are not restored or executed.
  final MobilePluginDownloadPolicy downloadPolicy;
  final List<int> trustedWebPublicKey;
  bool get allowDownloadedPlugins =>
      downloadPolicy != MobilePluginDownloadPolicy.bundledOnly;
  bool get allowsQuickJsDownloads =>
      downloadPolicy == MobilePluginDownloadPolicy.development;
  final Directory directory;
  final Map<String, MobilePluginBundle> _installed = {};
  final Map<String, String> _digests = {};
  final Set<String> _disabled = {};
  final _proofs = <String, MobileCatalogProof>{};
  final _retainedRecords = <String, Object?>{};
  final _previous = <String, Map<String, Object?>>{};

  final Set<String> _quarantined = {};

  /// Retained legacy identities, never loaded as executable bundles.
  Set<String> get quarantinedPluginIds => Set.unmodifiable(_quarantined);
  bool get hasUnreadableLegacyState => _hasUnreadableLegacyState;
  bool _hasUnreadableLegacyState = false;

  bool isInstalled(String id) => _installed.containsKey(id);
  bool isEnabled(String id) => isInstalled(id) && !_disabled.contains(id);
  MobilePluginBundle? installed(String id) => _installed[id];
  Iterable<MobilePluginBundle> get installedBundles => _installed.values;

  Future<void> restore() async {
    await directory.create(recursive: true);
    _installed.clear();
    _digests.clear();
    _disabled.clear();
    _proofs.clear();
    _retainedRecords.clear();
    _previous.clear();
    _quarantined.clear();
    _hasUnreadableLegacyState = false;
    if (!allowDownloadedPlugins) {
      await _inventoryLegacyPlugins();
      notifyListeners();
      return;
    }
    final state = File(path.join(directory.path, 'state.json'));
    if (!await state.exists()) {
      notifyListeners();
      return;
    }
    if (await state.length() > 1024 * 1024) {
      await _inventoryLegacyPlugins();
      notifyListeners();
      return;
    }
    Map decoded;
    try {
      decoded = jsonDecode(await state.readAsString()) as Map;
    } on Object {
      await _inventoryLegacyPlugins();
      notifyListeners();
      return;
    }
    if ((decoded['installed'] != null && decoded['installed'] is! Map) ||
        (decoded['disabled'] != null &&
            (decoded['disabled'] is! List ||
                (decoded['disabled'] as List).any((id) => id is! String)))) {
      await _inventoryLegacyPlugins();
      notifyListeners();
      return;
    }
    _disabled.addAll((decoded['disabled'] as List? ?? []).cast<String>());
    final records = Map<String, Object?>.from(
      decoded['installed'] as Map? ?? {},
    );
    _retainedRecords.addAll(records);
    if (decoded['previous'] case final Map previous) {
      for (final e in previous.entries) {
        if (e.key is String && e.value is Map) {
          _previous[e.key as String] = Map<String, Object?>.from(
            e.value as Map,
          );
        }
      }
    }
    for (final record in records.entries) {
      final recordValue = record.value;
      if (!_safeId(record.key) || recordValue is! Map) continue;
      final version = recordValue['version'];
      final digest = recordValue['sha256'];
      if (version is! String ||
          !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version) ||
          digest is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest))
        continue;
      final file = File(path.join(directory.path, record.key, '$version.json'));
      if (!await file.exists()) continue;
      try {
        final bytes = await file.readAsBytes();
        if (bytes.length > 1024 * 1024) continue;
        if (sha256.convert(bytes).toString() != digest) continue;
        final bundle = MobilePluginBundle.fromJson(
          Map<String, Object?>.from(jsonDecode(utf8.decode(bytes)) as Map),
        );
        if (bundle.id == record.key && bundle.version == version) {
          final proof = MobileCatalogProof.fromJson(
            recordValue['catalogProof'],
          );
          await _checkDownload(bundle, digest, proof, restoring: true);
          _installed[record.key] = bundle;
          _digests[record.key] = digest;
          if (proof != null) _proofs[record.key] = proof;
          _retainedRecords.remove(record.key);
        }
      } catch (_) {
        // A damaged artifact is unavailable rather than executable.
      }
    }
    _quarantined.addAll(_retainedRecords.keys.where(_safeId));
    notifyListeners();
  }

  Future<void> _checkDownload(
    MobilePluginBundle bundle,
    String digest,
    MobileCatalogProof? proof, {
    bool restoring = false,
  }) async {
    if (downloadPolicy == MobilePluginDownloadPolicy.development) return;
    if (downloadPolicy == MobilePluginDownloadPolicy.bundledOnly ||
        !bundle.isWebView) {
      throw StateError('Plugin runtime is not allowed by this release');
    }
    if (proof == null ||
        trustedWebPublicKey.length != 32 ||
        proof.payload.length > 2 * 1024 * 1024 ||
        proof.signature.length > 128) {
      throw const FormatException(
        'Web plugin requires a trusted signed catalog',
      );
    }
    final payload = base64Decode(proof.payload);
    final valid = await signatures.Ed25519().verify(
      payload,
      signature: signatures.Signature(
        base64Decode(proof.signature),
        publicKey: signatures.SimplePublicKey(
          trustedWebPublicKey,
          type: signatures.KeyPairType.ed25519,
        ),
      ),
    );
    if (!valid)
      throw const FormatException('Web plugin catalog signature invalid');
    final catalog = jsonDecode(utf8.decode(payload));
    if (catalog is! Map ||
        catalog['schema'] != 'openmuse-mobile-market/v1' ||
        catalog['plugins'] is! List ||
        catalog['sequence'] is! int ||
        (catalog['sequence'] as int) < 0 ||
        (!restoring &&
            !DateTime.parse(
              catalog['expiresAt'] as String,
            ).isAfter(DateTime.now().toUtc()))) {
      throw const FormatException('Web plugin catalog is invalid or expired');
    }
    final matches = (catalog['plugins'] as List).whereType<Map>().where(
      (e) =>
          e['id'] == bundle.id &&
          e['version'] == bundle.version &&
          e['sha256'] == digest &&
          e['runtime'] == 'webview',
    );
    if (matches.length != 1)
      throw const FormatException('Web plugin absent from signed catalog');
  }

  // Inventory metadata only: old formats and artifacts are not parsed, moved,
  // rewritten or removed. Directory entries cover orphaned installations too.
  Future<void> _inventoryLegacyPlugins() async {
    final state = File(path.join(directory.path, 'state.json'));
    try {
      if (await state.exists()) {
        if (await state.length() > 1024 * 1024) {
          throw const FormatException('Legacy plugin metadata exceeds budget');
        }
        final decoded = jsonDecode(await state.readAsString());
        if (decoded is Map && decoded['installed'] is Map) {
          for (final id in (decoded['installed'] as Map).keys) {
            if (id is String && _safeId(id)) _quarantined.add(id);
          }
        } else {
          _hasUnreadableLegacyState = true;
        }
      }
    } on Object {
      // A damaged/older record must not prevent application startup.
      _hasUnreadableLegacyState = true;
    }
    try {
      var inspected = 0;
      await for (final entry in directory.list(followLinks: false)) {
        if (++inspected > 1024) {
          _hasUnreadableLegacyState = true;
          break;
        }
        final id = path.basename(entry.path);
        if (entry is Directory && _safeId(id)) _quarantined.add(id);
      }
    } on FileSystemException {
      _hasUnreadableLegacyState = true;
    }
  }

  Future<void> install(MobileMarketEntry entry, List<int> bytes) async {
    if (!allowDownloadedPlugins) {
      throw StateError('This release uses bundled plugins');
    }
    if (allowInstall?.call() == false)
      throw StateError('Plugin installation is currently disabled');
    if (!_safeId(entry.id) ||
        !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(entry.version)) {
      throw const FormatException('invalid plugin identity');
    }
    if (bytes.length > 1024 * 1024 ||
        sha256.convert(bytes).toString() != entry.sha256) {
      throw const FormatException('plugin artifact digest mismatch');
    }
    final bundle = MobilePluginBundle.fromJson(
      Map<String, Object?>.from(jsonDecode(utf8.decode(bytes)) as Map),
    );
    await _checkDownload(bundle, entry.sha256, entry.catalogProof);
    if (bundle.id != entry.id || bundle.version != entry.version) {
      throw const FormatException('plugin bundle identity mismatch');
    }
    if (entry.runtime != null &&
        entry.runtime != (bundle.isWebView ? 'webview' : 'quickjs')) {
      throw const FormatException('plugin runtime differs from catalog');
    }
    if (entry.permissions != null &&
        entry.permissions!.toSet().length != entry.permissions!.length) {
      throw const FormatException('duplicate plugin permissions');
    }
    if (entry.permissions != null &&
        !setEquals(
          entry.permissions!.toSet(),
          bundle.manifest.requestedPermissions,
        )) {
      throw const FormatException('plugin permissions differ from catalog');
    }
    final localOs = Platform.isAndroid
        ? OpenMuseTargetOs.android
        : Platform.isIOS
        ? OpenMuseTargetOs.ios
        : null;
    if (localOs != null &&
        (!entry.platforms.contains(localOs.name) ||
            !bundle.manifest.compatibility.any(
              (decision) =>
                  decision.status == OpenMuseTargetStatus.supported &&
                  decision.target.os == localOs,
            ))) {
      throw const FormatException('plugin does not support this Mobile OS');
    }
    if (bundle.isWebView &&
        !bundle.manifest.compatibility.any(
          (decision) =>
              decision.status == OpenMuseTargetStatus.supported &&
              ((entry.platforms.contains('android') &&
                      decision.target.os == OpenMuseTargetOs.android) ||
                  (entry.platforms.contains('ios') &&
                      decision.target.os == OpenMuseTargetOs.ios)),
        )) {
      throw const FormatException('Mobile WebView target mismatch');
    }
    final destination = File(
      path.join(directory.path, entry.id, '${entry.version}.json'),
    );
    await destination.parent.create(recursive: true);
    final temporary = File('${destination.path}.tmp');
    if (await destination.exists() &&
        sha256.convert(await destination.readAsBytes()).toString() !=
            entry.sha256) {
      throw const FormatException('A plugin version is immutable');
    }
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(destination.path);
    final previous = _installed[entry.id];
    final previousDigest = _digests[entry.id];
    final previousProof = _proofs[entry.id];
    final wasDisabled = _disabled.contains(entry.id);
    final previousVersion = _previous[entry.id];
    if (previous != null && previous.version != bundle.version) {
      _previous[entry.id] = {
        'version': previous.version,
        'sha256': previousDigest,
        if (previousProof != null) 'catalogProof': previousProof.toJson(),
      };
    }
    _installed[entry.id] = bundle;
    _digests[entry.id] = entry.sha256;
    if (entry.catalogProof case final proof?) _proofs[entry.id] = proof;
    _disabled.remove(entry.id);
    try {
      await _save();
    } on Object {
      if (previous == null)
        _installed.remove(entry.id);
      else
        _installed[entry.id] = previous;
      if (previousDigest == null)
        _digests.remove(entry.id);
      else
        _digests[entry.id] = previousDigest;
      if (previousProof == null)
        _proofs.remove(entry.id);
      else
        _proofs[entry.id] = previousProof;
      if (previousVersion == null)
        _previous.remove(entry.id);
      else
        _previous[entry.id] = previousVersion;
      if (wasDisabled) _disabled.add(entry.id);
      rethrow;
    }
    _retainedRecords.remove(entry.id);
    _quarantined.remove(entry.id);
    notifyListeners();
  }

  Future<void> setEnabled(String id, bool enabled) async {
    if (!isInstalled(id)) throw StateError('plugin is not installed');
    if (enabled) {
      _disabled.remove(id);
    } else {
      _disabled.add(id);
    }
    await _save();
    notifyListeners();
  }

  /// Restore only a previously installed, still trusted artifact. The signed
  /// catalog sequence never moves backwards; this changes a local selection.
  Future<void> rollback(String id) async {
    final record = _previous[id];
    if (!_safeId(id) || record == null || !isInstalled(id)) {
      throw StateError('No previous plugin version');
    }
    final version = record['version'];
    final digest = record['sha256'];
    if (version is! String ||
        !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version) ||
        digest is! String) {
      throw const FormatException('Invalid previous plugin version');
    }
    final file = File(path.join(directory.path, id, '$version.json'));
    if (await file.length() > 1024 * 1024)
      throw const FormatException('Plugin budget exceeded');
    final bytes = await file.readAsBytes();
    if (sha256.convert(bytes).toString() != digest)
      throw const FormatException('Previous plugin digest mismatch');
    final bundle = MobilePluginBundle.fromJson(
      Map<String, Object?>.from(jsonDecode(utf8.decode(bytes)) as Map),
    );
    final proof = MobileCatalogProof.fromJson(record['catalogProof']);
    if (bundle.id != id || bundle.version != version)
      throw const FormatException('Previous plugin identity mismatch');
    await _checkDownload(bundle, digest, proof, restoring: true);
    final current = _installed[id]!, currentDigest = _digests[id];
    final currentProof = _proofs[id];
    _installed[id] = bundle;
    _digests[id] = digest;
    if (proof == null)
      _proofs.remove(id);
    else
      _proofs[id] = proof;
    _previous.remove(id);
    try {
      await _save();
    } on Object {
      _installed[id] = current;
      _digests[id] = currentDigest!;
      if (currentProof == null)
        _proofs.remove(id);
      else
        _proofs[id] = currentProof;
      _previous[id] = record;
      rethrow;
    }
    notifyListeners();
  }

  Future<void> uninstall(String id) async {
    final previous = _installed.remove(id);
    if (previous == null) return;
    final previousDigest = _digests.remove(id);
    final wasDisabled = _disabled.remove(id);
    try {
      await _save();
    } on Object {
      _installed[id] = previous;
      if (previousDigest != null) _digests[id] = previousDigest;
      if (wasDisabled) _disabled.add(id);
      rethrow;
    }
    notifyListeners();
    final folder = Directory(path.join(directory.path, id));
    if (await folder.exists()) await folder.delete(recursive: true);
  }

  Future<void> _save() async {
    final state = File(path.join(directory.path, 'state.json'));
    final temporary = File('${state.path}.tmp');
    final encoded = jsonEncode({
      'installed': {
        ..._retainedRecords,
        for (final e in _installed.entries)
          e.key: {
            'version': e.value.version,
            'sha256': _digests[e.key],
            if (_proofs[e.key] case final proof?)
              'catalogProof': proof.toJson(),
          },
      },
      'previous': _previous,
      'disabled': _disabled.toList()..sort(),
    });
    if (utf8.encode(encoded).length > 1024 * 1024) {
      throw const FormatException('Plugin state budget exceeded');
    }
    await temporary.writeAsString(encoded, flush: true);
    await temporary.rename(state.path);
  }

  static bool _safeId(String value) =>
      RegExp(r'^[a-z0-9]+(?:[.-][a-z0-9]+)+$').hasMatch(value);
}

/// Bundled launch catalog. A remote catalog must first pass signature checks;
/// it must never be passed directly to [MobilePluginStore.install].
Future<List<MobileMarketEntry>> loadBundledMobileMarket({
  String catalogAsset =
      'packages/openmuse_mobile_plugin_runtime/assets/store-market.json',
}) async {
  final raw = await rootBundle.loadString(catalogAsset);
  final entries = jsonDecode(raw) as List;
  return entries
      .map(
        (e) => MobileMarketEntry.fromJson(Map<String, Object?>.from(e as Map)),
      )
      .toList(growable: false);
}

Future<List<int>> loadBundledMobileArtifact(MobileMarketEntry entry) async {
  if (!RegExp(r'^[a-z0-9-]+\.json$').hasMatch(entry.bundle)) {
    throw const FormatException('invalid embedded artifact path');
  }
  final data = await rootBundle.load(
    'packages/openmuse_mobile_plugin_runtime/assets/${entry.bundle}',
  );
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}
