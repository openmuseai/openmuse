import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';

/// A previously read document projection, never a current Cloud grant.
final class CloudDocumentProjectionKey {
  CloudDocumentProjectionKey({
    required this.account,
    required Uri origin,
    required String workspace,
    required String document,
  }) : origin = origin.origin,
       workspace = workspace.toLowerCase(),
       document = document.toLowerCase() {
    if (account.isEmpty ||
        account == 'signed-out-local' ||
        !{'http', 'https'}.contains(origin.scheme) ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        origin.hasQuery ||
        origin.hasFragment ||
        !{'', '/'}.contains(origin.path) ||
        !_uuid.hasMatch(workspace) ||
        !_uuid.hasMatch(document)) {
      throw ArgumentError('Invalid document projection boundary');
    }
  }

  static final _uuid = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );
  final String account, origin, workspace, document;
  Map<String, String> toJson() => {
    'account': account,
    'origin': origin,
    'workspace': workspace,
    'document': document,
    'mount': 'pages',
  };
  String get storageKey =>
      sha256.convert(utf8.encode(jsonEncode(toJson()))).toString();

  bool matches(Object? value) =>
      value is Map &&
      value.length == toJson().length &&
      toJson().entries.every((entry) => value[entry.key] == entry.value);
}

final class CloudDocumentReadProjection {
  CloudDocumentReadProjection({
    required this.name,
    required List<String> ancestors,
    required List<int> seed,
  }) : ancestors = List.unmodifiable(ancestors),
       seed = List.unmodifiable(seed) {
    if (name.isEmpty ||
        name.length > 1024 ||
        seed.isEmpty ||
        seed.length > 8 * 1024 * 1024 ||
        seed.any((byte) => byte < 0 || byte > 255) ||
        ancestors.length > 128 ||
        ancestors.any((id) => !CloudDocumentProjectionKey._uuid.hasMatch(id))) {
      throw ArgumentError('Invalid document read projection');
    }
  }
  final String name;
  final List<String> ancestors;
  final List<int> seed;
  bool get readOnly => true;
}

/// A ticket starts before a live read. Its generation only fences local
/// recovery records; it never grants Cloud access or permits an offline write.
final class CloudDocumentReadTicket {
  const CloudDocumentReadTicket._(this.epoch, this.generation);
  final int epoch;
  final String? generation;
}

/// Storage is supplied by composition. No token or transport enters this cache.
/// A separately stored generation fences prior reads across cache owners and
/// process restarts. Revocation retires that generation before old seed cleanup.
final class CloudDocumentReadProjectionCache {
  CloudDocumentReadProjectionCache({
    required this.read,
    required this.write,
    required this.remove,
  });
  final Future<Map<String, dynamic>?> Function(String key) read;
  final Future<void> Function(String key, Map<String, dynamic> value) write;
  final Future<void> Function(String key) remove;
  static const profile = 'muse.cloud.document-read-projection/2';
  static const generationProfile = 'muse.cloud.document-read-generation/1';
  final _epochs = <String, int>{};
  final _blocked = <String>{};
  final _tails = <String, Future<void>>{};
  int currentEpoch(CloudDocumentProjectionKey key) =>
      _epochs[key.storageKey] ?? 0;
  String _generationKey(CloudDocumentProjectionKey key) =>
      '${key.storageKey}-generation';
  String _seedKey(CloudDocumentProjectionKey key, String generation) =>
      '${key.storageKey}-$generation';

  Future<String?> _generation(CloudDocumentProjectionKey key) async {
    final value = await read(_generationKey(key));
    if (value == null) return null;
    if (value.length != 3 ||
        value['profile'] != generationProfile ||
        !key.matches(value['key'])) {
      throw StateError('Unsupported recovery generation');
    }
    if (value['revoked'] == true) return null;
    final generation = value['generation'];
    if (generation is! String ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(generation)) {
      throw StateError('Invalid recovery generation');
    }
    return generation;
  }

  Future<CloudDocumentReadTicket> beginRead(CloudDocumentProjectionKey key) {
    final epoch = currentEpoch(key);
    return _serial(key.storageKey, () async {
      if (currentEpoch(key) != epoch)
        return CloudDocumentReadTicket._(epoch, null);
      try {
        var generation = await _generation(key);
        if (generation == null) {
          final random = Random.secure();
          generation = List.generate(
            16,
            (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
          ).join();
          await write(_generationKey(key), {
            'profile': generationProfile,
            'key': key.toJson(),
            'generation': generation,
          });
        }
        if (currentEpoch(key) == epoch &&
            await _generation(key) == generation) {
          return CloudDocumentReadTicket._(epoch, generation);
        }
      } on Object {
        // Optional recovery metadata cannot prevent an original successful live read.
      }
      return CloudDocumentReadTicket._(epoch, null);
    });
  }

  Future<T> _serial<T>(String key, Future<T> Function() action) {
    final operation = (_tails[key] ?? Future<void>.value()).then(
      (_) => action(),
    );
    final tail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _tails[key] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_tails[key], tail)) _tails.remove(key);
      }),
    );
    return operation;
  }

  Future<bool> remember(
    CloudDocumentProjectionKey key,
    CloudDocumentReadProjection projection, {
    required CloudDocumentReadTicket readEpoch,
    required bool Function() isCurrent,
  }) => _serial(key.storageKey, () async {
    if (!isCurrent() ||
        currentEpoch(key) != readEpoch.epoch ||
        readEpoch.generation == null ||
        await _generation(key) != readEpoch.generation)
      return false;
    final value = <String, dynamic>{
      'profile': profile,
      'key': key.toJson(),
      'generation': readEpoch.generation,
      'name': projection.name,
      'ancestors': projection.ancestors,
      'seed': base64Encode(projection.seed),
      'digest': sha256.convert(projection.seed).toString(),
      'readOnly': true,
    };
    await write(_seedKey(key, readEpoch.generation!), value);
    if (!isCurrent() ||
        currentEpoch(key) != readEpoch.epoch ||
        await _generation(key) != readEpoch.generation) {
      try {
        await remove(_seedKey(key, readEpoch.generation!));
      } on Object {
        /* retired bytes cannot be admitted */
      }
      return false;
    }
    _blocked.remove(key.storageKey);
    return true;
  });

  Future<void> invalidate(CloudDocumentProjectionKey key) {
    _epochs[key.storageKey] = currentEpoch(key) + 1;
    _blocked.add(key.storageKey);
    return _serial(key.storageKey, () async {
      String? generation;
      try {
        generation = await _generation(key);
      } on Object {
        /* still retire the shared marker */
      }
      try {
        // Removal needs no new snapshot staging allocation. An older writer can
        // replace seed bytes later, but cannot recreate this retired generation.
        await remove(_generationKey(key));
      } on Object catch (error, stack) {
        try {
          await write(_generationKey(key), {
            'profile': generationProfile,
            'key': key.toJson(),
            'revoked': true,
          });
        } on Object {
          Error.throwWithStackTrace(error, stack);
        }
      }
      try {
        if (generation != null) await remove(_seedKey(key, generation));
        await remove(key.storageKey);
      } on Object {
        // The independent generation barrier already makes old seed bytes unreadable.
      }
    });
  }

  Future<CloudDocumentReadProjection?> load(
    CloudDocumentProjectionKey key, {
    required bool Function() isCurrent,
  }) {
    final epoch = currentEpoch(key);
    return _serial(key.storageKey, () async {
      try {
        if (!isCurrent() || _blocked.contains(key.storageKey)) return null;
        final generation = await _generation(key);
        if (generation == null) return null;
        final value = await read(_seedKey(key, generation));
        if (!isCurrent() ||
            currentEpoch(key) != epoch ||
            await _generation(key) != generation ||
            _blocked.contains(key.storageKey) ||
            value == null ||
            value['profile'] != profile ||
            value['generation'] != generation ||
            !key.matches(value['key']) ||
            value['revoked'] == true ||
            value['readOnly'] != true ||
            value.keys.any(
              (key) => !{
                'profile',
                'generation',
                'key',
                'name',
                'ancestors',
                'seed',
                'digest',
                'readOnly',
              }.contains(key),
            ))
          return null;
        try {
          final encoded = value['seed'] as String;
          if (encoded.length > 4 * ((8 * 1024 * 1024 + 2) ~/ 3)) return null;
          final seed = base64Decode(encoded);
          if (sha256.convert(seed).toString() != value['digest']) return null;
          return CloudDocumentReadProjection(
            name: value['name'] as String,
            ancestors: (value['ancestors'] as List).cast<String>(),
            seed: seed,
          );
        } on Object {
          // Corrupt or unsupported cache data never supplies a resource seed.
          return null;
        }
      } on Object {
        return null;
      }
    });
  }
}
