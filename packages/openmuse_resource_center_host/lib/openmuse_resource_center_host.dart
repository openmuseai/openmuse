library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:mime/mime.dart';
import 'package:path_provider/path_provider.dart';
import 'package:muse_resource_center_io/muse_resource_center_io.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_resource_center/openmuse_resource_center.dart';

export 'src/directory_capability.dart';
export 'package:muse_resource_center_io/muse_resource_center_io.dart';
export 'package:openmuse_resource_center/openmuse_resource_center.dart';

/// One instance per account and application process. A signed-out instance has
/// an isolated local scope; signing in never silently migrates its documents.
final class NativeResourceCenter {
  NativeResourceCenter._(
    this.root,
    this.hub,
    this.documents,
    this.snapshots,
    this.registry,
  );
  final Directory root;
  final ResourceCenterHub hub;
  final LocalResourceProvider documents, snapshots;
  final OpenMusePluginRegistry registry;
  late final ResourceCenterController controller;
  late final ResourceExecutionCoordinator execution;
  late final ResourceRpcService rpc;
  Timer? _janitor;
  late final ResourceConversationDraft draft;
  ResourceHttpTransport? _transport;
  ResourceRpcClient? _remote;
  ResourceOriginBridge? _bridge;
  final _remoteSources = <RemoteResourceProvider>[];
  final _sharesByPeer = <String, Map<String, ResourceRecord>>{};
  String? _peerRef;
  final _mounts = <String, FileTreeResourceProvider>{};
  final _pluginSources = <String, List<ResourceProvider>>{};
  void _syncPluginSources() {
    if (_closed) return;
    final active = registry.descriptors
        .where((d) => registry.stateOf(d.id) == OpenMusePluginState.active)
        .map((d) => d.id)
        .toSet();
    for (final id
        in _pluginSources.keys.where((id) => !active.contains(id)).toList()) {
      for (final p in _pluginSources.remove(id)!) {
        hub.unregister(p.source.key);
      }
    }
    for (final id in active) {
      final plugin = registry.plugin(id);
      if (plugin is! OpenMuseResourceSourceContributor ||
          _pluginSources.containsKey(id))
        continue;
      final sources = (plugin as OpenMuseResourceSourceContributor)
          .createResourceSources(
            ResourceSourceContext(
              scope: hub.scope,
              deviceRef: documents.source.deviceRef,
              deviceLabel: documents.source.deviceLabel,
              workspace: documents.source.workspace,
              workspaceLabel: documents.source.workspaceLabel,
              generation: () => hub.generation,
              state: FileResourceStateStore(
                File(
                  '${root.path}/plugin-source-${resourceDigest(utf8.encode(id))}.json',
                ),
              ),
            ),
          );
      for (final p in sources) {
        hub.register(p, visible: !p.source.internal);
      }
      _pluginSources[id] = sources;
    }
  }

  String? _mountFingerprint;
  Future<void> _mountTail = Future.value();
  String? _connectionKey;
  bool _closed = false;
  Future<void> _connectionTail = Future.value();
  static Future<NativeResourceCenter> open({
    required String scope,
    required String deviceRef,
    required String deviceLabel,
    required OpenMusePluginRegistry registry,
    bool seedWelcomeResources = false,
    AssetBundle? welcomeAssets,
    String welcomeRegion = 'us',
    String workspace = 'personal',
    String workspaceLabel = 'Documents',
    String documentsLabel = 'Documents',
    Directory? storageRoot,
    ResourceStateStore? historyStore,
    Future<bool> Function(ResourceRecord)? canOpenLegacy,
    Future<bool> Function(ResourceRecord, List<int>)? openLegacy,
  }) async {
    final support =
        storageRoot ??
        Directory(
          '${(await getApplicationSupportDirectory()).path}/resource-center',
        );
    final root = Directory(
      '${support.path}/${resourceDigest(utf8.encode(scope))}',
    );
    await root.create(recursive: true);
    final hub = ResourceCenterHub(
      scope: scope,
      store:
          historyStore ??
          FileResourceStateStore(File('${root.path}/history.json')),
    );
    final documents = await LocalResourceProvider.open(
      Directory('${root.path}/documents'),
      scope: scope,
      label: documentsLabel,
      deviceLabel: deviceLabel,
      deviceRef: deviceRef,
      workspace: workspace,
      workspaceLabel: workspaceLabel,
      mountLabel: documentsLabel,
      generation: () => hub.generation,
    );
    final snapshots = await LocalResourceProvider.open(
      Directory('${root.path}/conversation-versions'),
      scope: scope,
      label: 'Conversation versions',
      deviceLabel: deviceLabel,
      deviceRef: deviceRef,
      workspace: workspace,
      workspaceLabel: workspaceLabel,
      mount: 'conversation-versions',
      mountLabel: 'Conversation versions',
      editable: false,
      uniqueNames: false,
      internal: true,
      generation: () => hub.generation,
    );
    hub.register(documents);
    hub.register(snapshots, visible: false);
    await hub.load();
    final value = NativeResourceCenter._(
      root,
      hub,
      documents,
      snapshots,
      registry,
    );
    value.controller = ResourceCenterController(
      hub: hub,
      registry: registry,
      importFile: value._import,
      refreshSources: value.refreshRemote,
      settleSourceTransition: () => value._connectionTail,
      canOpenLegacy: canOpenLegacy,
      openLegacy: openLegacy,
    );
    value.draft = ResourceConversationDraft(value.controller);
    value.controller.materializeLinkedContent = (parent, name, content) async {
      if (content.bytes.length > LocalResourceProvider.maxBytes)
        throw const ResourceFailure('TRANSFER_TOO_LARGE');
      // Linked documents are immutable snapshots with source provenance. They
      // never become an editable copy of the originating plugin's private file.
      final key = resourceDigest(
        utf8.encode(
          '${parent.identity.key}:${parent.version.digest}:$name:${resourceDigest(content.bytes)}',
        ),
      );
      return snapshots.create(
        parentRef: 'root',
        name: checkedName(name),
        mediaType: content.mediaType,
        bytes: content.bytes,
        idempotencyKey: 'linked-$key',
        provenance: parent.reference(pin: true),
        access: hub.access('resource-link'),
      );
    };
    value.execution = ResourceExecutionCoordinator(
      hub: hub,
      projections: ResourceProjectionManager(
        Directory('${root.path}/execution-projections'),
      ),
      extractText: value._extract,
    );
    value.rpc = ResourceRpcService(
      hub,
      snapshots: snapshots,
      peerStore: FileResourceStateStore(
        File('${root.path}/shared-origins.json'),
      ),
      prepareExecution: value.execution.prepare,
    );
    value._janitor = Timer.periodic(
      const Duration(minutes: 1),
      (_) => unawaited(
        value.execution.projections.sweep().catchError((Object _) {}),
      ),
    );
    value._syncPluginSources();
    registry.addListener(value._syncPluginSources);
    await value.execution.projections.sweep();
    await value.rpc.restore();
    final shares = await FileResourceStateStore(
      File('${root.path}/source-shares.json'),
    ).read();
    if (shares['scope'] == scope && shares['peers'] is Map) {
      for (final e in (shares['peers'] as Map).entries) {
        try {
          final peer = checkedRef(e.key), records = <String, ResourceRecord>{};
          for (final entry in e.value as List) {
            final record = ResourceRecord.fromJson(entry);
            if (record.identity.scope == scope)
              records[record.identity.key] = record;
          }
          value._sharesByPeer[peer] = records;
        } on Object {
          /* Optional metadata never authorizes another account. */
        }
      }
    }
    if (seedWelcomeResources)
      await value.seedWelcome(region: welcomeRegion, assets: welcomeAssets);
    return value;
  }

  /// One durable seed per local account scope. Later edits and deletions win.
  Future<void> seedWelcome({String region = 'us', AssetBundle? assets}) async {
    // The account store has already opened. An optional starter or its
    // upgrade marker must never prevent the user from reaching their files.
    try {
      await _seedWelcome(region, assets ?? rootBundle);
    } on Object {
      // Leave the marker pending. Retry only the missing part next launch.
    }
  }

  Future<Uint8List> _welcomeBytes(AssetBundle assets, String file) async {
    final data = await assets.load(
      'packages/openmuse_resource_center_host/assets/welcome/$file',
    );
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    if (file.endsWith('.musedoc')) {
      final doc = jsonDecode(utf8.decode(bytes));
      if (doc is! Map ||
          doc['profile'] != 'muse.smart-document/phase1' ||
          doc['docState'] is! String ||
          base64Decode(doc['docState'] as String).isEmpty) {
        throw const FormatException('Invalid welcome guide');
      }
    } else if (bytes.length < 4 || data.getUint32(0) != 0x504b0304) {
      throw const FormatException('Invalid welcome presentation');
    }
    return bytes;
  }

  Future<void> _seedWelcome(String region, AssetBundle assets) async {
    final china = region == 'cn';
    final marker = File('${root.path}/welcome-v1.json');
    if (await marker.exists()) {
      await _upgradeWelcomeGuide(china: china, assets: assets);
      return;
    }
    var complete = true;
    for (final sample in [
      (
        'OpenMuse Introduction.pptx',
        'OpenMuse-Introduction.pptx',
        'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      ),
      (
        _guideName(china),
        _guideAsset(china),
        'application/vnd.openmuse.smart-document+json',
      ),
    ]) {
      final done = File('${root.path}/welcome-v1-${sample.$2}.done');
      try {
        if (await done.exists()) continue;
        // If a different starter failed, don't recreate an item the user
        // has since deleted or renamed.
        if (!(await _rootResources()).any((r) => r.name == sample.$1)) {
          final bytes = await _welcomeBytes(assets, sample.$2);
          final record = await documents.create(
            parentRef: 'root',
            name: sample.$1,
            mediaType: sample.$3,
            bytes: bytes,
            idempotencyKey: 'welcome-v1-${sample.$2}',
            access: hub.access('welcome-seed'),
          );
          await hub.recordOpened(record, 'welcome');
        }
        await done.writeAsString('1', flush: true);
      } on Object {
        complete = false;
      }
    }
    if (!complete) return;
    await marker.writeAsString('{"version":1}', flush: true);
    await _upgradeWelcomeGuide(china: china, assets: assets);
  }

  static String _guideName(bool china) => china
      ? 'OpenMuse 智能文档使用指南.musedoc'
      : 'OpenMuse Smart Document Guide.musedoc';
  static String _guideAsset(bool china) => china
      ? 'OpenMuse-User-Guide.v1.0.4.zh-CN.musedoc'
      : 'OpenMuse-User-Guide.v1.0.4.en.musedoc';

  Future<List<ResourceRecord>> _rootResources() async {
    final result = <ResourceRecord>[];
    String? cursor;
    do {
      final page = await documents.list(
        'root',
        hub.access('welcome-seed'),
        cursor: cursor,
        limit: 200,
      );
      result.addAll(
        page.entries.map((e) => e.resource).whereType<ResourceRecord>(),
      );
      cursor = page.nextCursor;
    } while (cursor != null);
    return result;
  }

  Future<void> _upgradeWelcomeGuide({
    required bool china,
    required AssetBundle assets,
  }) async {
    final edition = china
        ? '1.0.4-cn-smart-document'
        : '1.0.4-en-smart-document';
    final revision = china ? 'documents-4' : 'reader';
    final marker = File('${root.path}/welcome-guide-$edition-$revision.json');
    final seeded =
        (china &&
            await File(
              '${root.path}/welcome-guide-$edition-reader.json',
            ).exists()) ||
        await File('${root.path}/welcome-guide-$edition.json').exists();
    if (await marker.exists()) return;
    final resources = await _rootResources();
    final name = _guideName(china);
    // Only upgrade the exact starter bytes. Never replace a user's edits,
    // including edits committed between listing and the versioned write.
    final current = resources.where((r) => r.name == name).firstOrNull;
    const previous = {
      'en': {
        '449147e25ebfe65ec9b685b4b920b6d1f127fc79b5c92918e71da8bcfdfa0931',
        '327bf9df6dbb8d6c90559ea728e78a22ee20d3786b7ab6ee0b38e8da703f2c07',
      },
      'cn': {
        // A distinct bundled objectId isolates the old editor's local checkpoint.
        '7f2df1fd35fe9eabb5d33c5f0abba13933eba4bdfd3a02db5716d6ffaea1239a',
        '582ac4a13f20c6661bd65cc38a8eb159f3385a2346bff06803771ab083345ee4',
        '3cd640daeb070b495619371cab060c3d1df03e05d61271fa587bcb6399e9f32d',
        'd0da7a1834dfaca482b445bafd4a9323a3d10152465b9e5c405e363f753f87fa',
      },
    };
    if (current != null &&
        previous[china ? 'cn' : 'en']!.contains(current.version.digest)) {
      final bytes = await _welcomeBytes(assets, _guideAsset(china));
      final access = hub.access('welcome-seed');
      try {
        final updated = await documents.commit(
          current.identity.resource,
          current.version,
          bytes,
          'welcome-upgrade-$edition-$revision',
          access,
        );
        await hub.recordOpened(updated, 'welcome');
      } on ResourceFailure catch (failure) {
        if (failure.code != 'REVISION_CONFLICT') rethrow;
      }
    } else if (china && current != null && seeded) {
      // Opening a guide can checkpoint it. Preserve every non-pristine copy,
      // including personal edits, and offer the new edition once alongside it.
      const updatedName = 'OpenMuse 1.0.4 文档使用指南.musedoc';
      if (!resources.any((r) => r.name == updatedName)) {
        final access = hub.access('welcome-seed');
        final content = await documents.read(
          current.identity.resource,
          current.version,
          access,
        );
        const oldGuideIds = {
          '72ad25b4-2204-45f9-bc66-7687c3823fec',
          'a49aeb55-574f-4b2f-b109-3263a220c24f',
          '3c366ce3-5a0a-4f8e-9b61-09a22c38ea02',
        };
        final old = jsonDecode(utf8.decode(content.bytes));
        if (old is Map && oldGuideIds.contains(old['objectId'])) {
          final guide = await documents.create(
            parentRef: 'root',
            name: updatedName,
            mediaType: 'application/vnd.openmuse.smart-document+json',
            bytes: await _welcomeBytes(assets, _guideAsset(true)),
            idempotencyKey: 'welcome-copy-$edition-$revision',
            access: access,
          );
          await hub.recordOpened(guide, 'welcome');
        }
      }
    }
    final hasPreviousGuide = resources.any(
      (r) => const {
        'OpenMuse User Guide.sydoc',
        'OpenMuse User Guide — 2026-11.sydoc',
        'OpenMuse 国内版使用指南.sydoc',
        'OpenMuse Smart Document Guide.musedoc',
        'OpenMuse 智能文档使用指南.musedoc',
      }.contains(r.name),
    );
    // A missing or renamed guide expresses user intent. Never resurrect it.
    if (!seeded && current == null && hasPreviousGuide) {
      final bytes = await _welcomeBytes(assets, _guideAsset(china));
      final record = await documents.create(
        parentRef: 'root',
        name: name,
        mediaType: 'application/vnd.openmuse.smart-document+json',
        bytes: bytes,
        idempotencyKey: 'welcome-guide-$edition',
        access: hub.access('welcome-seed'),
      );
      await hub.recordOpened(record, 'welcome');
    }
    // Old-format resources, their edits and history are never rewritten.
    await marker.writeAsString('{"edition":"$edition"}', flush: true);
  }

  Future<String?> _extract(ResourceContent content) async {
    for (final d in registry.descriptors) {
      if (registry.stateOf(d.id) != OpenMusePluginState.active) continue;
      final p = registry.plugin(d.id);
      if (p is OpenMuseResourceContextContributor) {
        final text = await (p as OpenMuseResourceContextContributor)
            .resourceConversationText(content);
        if (text != null) return text;
      }
    }
    return null;
  }

  Future<ResourceImport?> _import() async {
    final result = await FilePicker.platform.pickFiles(
      withData: true,
      allowMultiple: false,
    );
    if (result == null) return null;
    final f = result.files.single;
    if (f.size > LocalResourceProvider.maxBytes)
      throw const ResourceFailure('TRANSFER_TOO_LARGE');
    final bytes =
        f.bytes ?? (f.path == null ? null : await File(f.path!).readAsBytes());
    if (bytes == null) throw const ResourceFailure('SOURCE_UNAVAILABLE');
    return ResourceImport(
      name: f.name,
      bytes: bytes,
      mediaType:
          lookupMimeType(f.name, headerBytes: bytes.take(64).toList()) ??
          'application/octet-stream',
    );
  }

  /// Only a Host-authenticated pairing is passed here. No plugin controls the
  /// endpoint, cookie or permission to use the existing private-LAN pairing.
  Future<void> connect({
    required String key,
    required String peerRef,
    required Uri endpoint,
    required Map<String, String> Function() headers,
    bool allowPrivateNetwork = false,
  }) {
    final next = _connectionTail.catchError((Object _) {}).then((_) async {
      if (_closed) return;
      if (_connectionKey == key) return;
      await _disconnect();
      if (_closed) return;
      final t = ResourceHttpTransport(
        endpoint,
        headers: headers,
        allowInsecureTesting: allowPrivateNetwork,
      );
      _transport = t;
      _remote = ResourceRpcClient(t.call);
      _connectionKey = key;
      _peerRef = checkedRef(peerRef);
      _bridge = ResourceOriginBridge(client: _remote!, localHub: hub)..start();
      try {
        await refreshRemote();
        for (final r in (_sharesByPeer[_peerRef] ?? {}).values) {
          await _bridge!.share(
            r,
            retain: false,
            idempotencyKey: opaqueResourceId('reconnect'),
          );
        }
      } on Object {
        // Do not cache an unsuccessful connection as an established one.
        // The next lifecycle/pairing event must retry even with the same key.
        await _disconnect();
        rethrow;
      }
    });
    _connectionTail = next;
    return next;
  }

  Future<void> mountDirectories(
    Map<String, String> paths, {
    String workspace = 'openmuse.local.default',
    String workspaceLabel = 'Workspace',
  }) {
    final fingerprint = jsonEncode(paths);
    final next = _mountTail.catchError((Object _) {}).then((_) async {
      if (_closed || fingerprint == _mountFingerprint) return;
      for (final path
          in _mounts.keys.where((p) => !paths.containsKey(p)).toList()) {
        final p = _mounts.remove(path)!;
        p.available = false;
        hub.unregister(p.source.key);
      }
      var complete = true;
      for (final e in paths.entries) {
        if (_mounts.containsKey(e.key)) continue;
        final FileTreeResourceProvider provider;
        try {
          provider = await FileTreeResourceProvider.open(
            root: Directory(e.key),
            index: FileResourceStateStore(
              File(
                '${root.path}/mount-${resourceDigest(utf8.encode(e.key))}.json',
              ),
            ),
            scope: hub.scope,
            workspace: workspace,
            deviceRef: documents.source.deviceRef,
            deviceLabel: documents.source.deviceLabel,
            workspaceLabel: workspaceLabel,
            mountLabel: e.value,
            generation: () => hub.generation,
          );
        } on FileSystemException {
          // A saved mount may be disconnected, removed or inaccessible. It
          // must not prevent personal resources or other mounts from opening.
          // Keep this catalog retryable when the directory becomes available.
          complete = false;
          continue;
        }
        if (_closed) return;
        _mounts[e.key] = provider;
        hub.register(provider);
      }
      _mountFingerprint = complete ? fingerprint : null;
    });
    _mountTail = next;
    return next;
  }

  /// Resolve only an already mounted file through the opaque resource index.
  /// The provider retains read-only access and verifies path/symlink boundaries.
  Future<ResourceReference?> referenceForMountedFile(File file) async {
    await _mountTail;
    final canonical = await file.resolveSymbolicLinks();
    final providers = _mounts.values.toList()
      ..sort((a, b) => b.root.path.length.compareTo(a.root.path.length));
    for (final provider in providers) {
      final prefix = '${provider.root.path}${Platform.pathSeparator}';
      if (!canonical.startsWith(prefix)) continue;
      final parts = canonical
          .substring(prefix.length)
          .split(Platform.pathSeparator);
      var parent = 'root';
      for (var i = 0; i < parts.length; i++) {
        String? cursor;
        ResourceDirectoryEntry? found;
        do {
          final page = await provider.list(
            parent,
            hub.access('workspace-open'),
            cursor: cursor,
            limit: 200,
          );
          found = page.entries
              .where((entry) => entry.name == parts[i])
              .firstOrNull;
          cursor = page.nextCursor;
        } while (found == null && cursor != null);
        if (found == null) return null;
        if (i == parts.length - 1) {
          final identity = found.deferredIdentity;
          return identity == null
              ? null
              : ResourceReference(identity: identity);
        }
        parent = found.nodeRef;
      }
    }
    return null;
  }

  Future<void> refreshRemote() async {
    if (_remote == null) return;
    final providers = await _remote!.catalog(
      expectedScope: hub.scope,
      generation: () => hub.generation,
    );
    for (final p in _remoteSources) {
      hub.unregister(p.source.key);
      p.available = false;
    }
    _remoteSources
      ..clear()
      ..addAll(providers);
    for (final p in providers) {
      hub.register(p, visible: !p.source.internal);
    }
  }

  Future<String> preparePrompt(
    String text, {
    required String key,
    String? expectedPeer,
  }) async {
    await _connectionTail;
    if (_closed ||
        (expectedPeer != null && (_remote == null || _peerRef != expectedPeer)))
      throw const ResourceFailure('SOURCE_UNAVAILABLE');
    if (draft.isEmpty) return text;
    final refs = <ResourceReference>[];
    for (final item in draft.items) {
      var ref = item.reference;
      final p = hub.provider(ref.identity);
      if (_remote != null && p.source.local) {
        final bridge = _bridge;
        if (bridge == null) throw const ResourceFailure('SOURCE_UNAVAILABLE');
        final peer = _peerRef;
        if (peer == null) throw const ResourceFailure('DENIED');
        _sharesByPeer.putIfAbsent(peer, () => {})[item.record.identity.key] =
            item.record;
        await FileResourceStateStore(
          File('${root.path}/source-shares.json'),
        ).write({
          'scope': hub.scope,
          'peers': {
            for (final e in _sharesByPeer.entries)
              e.key: e.value.values.map((r) => r.toJson()).toList(),
          },
        });
        ref = await bridge.share(
          item.record,
          retain: draft.keepVersions,
          idempotencyKey: '$key-${refs.length}',
        );
        // A card may pin V1 while the source metadata already advertises V2.
        if (ref.version != item.reference.version)
          throw const ResourceFailure('VERSION_MISMATCH');
      } else if (draft.keepVersions && _remote == null) {
        ref = await hub.retain(
          ref,
          snapshots,
          hub.access('conversation-retain'),
          name: item.record.name,
          idempotencyKey: '$key-${refs.length}',
        );
      } else if (draft.keepVersions && _remote != null) {
        // Local PC resources are retained by the execution Host, never uploaded
        // to a phone and returned as a different identity.
        final response = await _remote!.call('retain', {
          'reference': ref.toJson(),
          'key': '$key-${refs.length}',
        });
        ref = ResourceReference.fromJson(response['reference']);
      }
      refs.add(ref);
    }
    final result = _remote == null
        ? await execution.prepare(refs, key)
        : await _remote!.call('prepare', {
            'references': refs.map((r) => r.toJson()).toList(),
            'key': key,
          });
    final prompt = [
      text,
      result['content'] as String,
    ].where((s) => s.isNotEmpty).join('\n\n');
    if (utf8.encode(jsonEncode({'text': prompt})).length > 56 * 1024)
      throw const ResourceFailure('CONTEXT_TOO_LARGE');
    return prompt;
  }

  Future<void> disconnect() {
    final next = _connectionTail
        .catchError((Object _) {})
        .then((_) => _disconnect());
    _connectionTail = next;
    return next;
  }

  Future<void> _disconnect() async {
    _connectionKey = null;
    _peerRef = null;
    final bridge = _bridge;
    _bridge = null;
    _remote = null;
    final transport = _transport;
    _transport = null;
    // Closing the HTTP client also interrupts any in-flight foreground poll.
    transport?.close();
    await bridge?.stop();
    for (final p in _remoteSources) {
      p.available = false;
    }
    hub.changed();
  }

  Future<void>? _closing;
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    registry.removeListener(_syncPluginSources);
    controller.editorLifetime.invalidate();
    _janitor?.cancel();
    await _mountTail.catchError((Object _) {});
    await _connectionTail.catchError((Object _) {});
    await _disconnect();
    draft.dispose();
    controller.dispose();
    await rpc.close();
    await execution.close();
    await documents.close();
    await snapshots.close();
    await hub.dispose();
  }
}
