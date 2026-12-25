import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

typedef InputTransport =
    Future<Map<String, dynamic>> Function(
      String method,
      String path,
      Object? data,
    );

/// The source is deliberately lazy. Never open a byte stream before consent.
final class TurnSource {
  const TurnSource(this.extension, this.length, this.open, {this.digest});
  final String extension;
  final int length;
  final String? digest;
  final Stream<List<int>> Function() open;
}

final class InputFailure implements Exception {
  const InputFailure(this.code, [this.slot]);
  final String code;
  final int? slot;
  @override
  String toString() => 'Attachment: $code';
}

final class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// A single frozen draft, with one id for upload, admission and reconciliation.
final class TurnBatch {
  TurnBatch(List<TurnSource> files, this.current, {this.progress})
    : items = List.unmodifiable(files),
      id = List.generate(
        16,
        (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
  static final _random = Random.secure();
  final String id;
  final List<TurnSource> items;
  final bool Function() current;
  final void Function(int slot, double fraction)? progress;
  bool _started = false;
  bool unknown = false;
  InputTransport? _receipt;
  void _check(bool Function() authorized) {
    if (!current() || !authorized()) throw const InputFailure('revoked');
  }

  Future<bool> reconcile() async {
    final read = _receipt;
    if (read == null) return false;
    final state = (await read('GET', '/$id', null))['state'];
    if (state == 'accepted' || state == 'rejected') unknown = false;
    return state == 'accepted';
  }

  Future<void> deliver(
    InputTransport transport,
    bool Function() authorized,
    Future<void> Function(String id) commit,
  ) async {
    if (_started) throw const InputFailure('duplicate');
    _started = true;
    _check(authorized);
    final caps = await transport('GET', '/capabilities', null);
    if (caps['version'] != 1 || items.isEmpty || items.length > 10)
      throw const InputFailure('unsupported');
    if (caps['chunk'] is! int ||
        caps['maxFile'] is! int ||
        caps['maxTotal'] is! int ||
        caps['extensions'] is! List)
      throw const InputFailure('unsupported');
    final chunk = min(256 * 1024, caps['chunk'] as int);
    if (chunk < 1) throw const InputFailure('unsupported');
    var total = 0;
    for (final (i, item) in items.indexed) {
      total += item.length;
      if (!(caps['extensions'] as List).contains(item.extension))
        throw InputFailure('unsupported', i);
      if (item.length <= 0 ||
          item.length > min(64 << 20, caps['maxFile'] as int) ||
          total > min(128 << 20, caps['maxTotal'] as int))
        throw InputFailure('size', i);
    }
    _check(authorized);
    await transport('POST', '/$id', {
      'items': [
        for (final item in items) {'ext': item.extension, 'size': item.length},
      ],
    });
    try {
      final hashes = <String>[];
      for (final (i, item) in items.indexed) {
        _check(authorized);
        final sink = _DigestSink(), bytes = BytesBuilder(copy: true);
        final hash = sha256.startChunkedConversion(sink);
        int offset = 0;
        Future<void> flush() async {
          final data = bytes.takeBytes();
          if (data.isEmpty) return;
          if (offset + data.length > item.length)
            throw InputFailure('changed', i);
          for (int retry = 0; ; retry++) {
            _check(authorized);
            try {
              final ack = await transport(
                'PUT',
                '/$id/$i/$offset',
                data,
              ).timeout(const Duration(seconds: 15));
              if (ack['offset'] != offset + data.length)
                throw InputFailure('offset', i);
              break;
            } on TimeoutException {
              if (retry >= 2) rethrow;
              await Future<void>.delayed(Duration(milliseconds: 300 << retry));
            }
          }
          hash.add(data);
          offset += data.length;
          progress?.call(i, offset / item.length);
        }

        try {
          await for (final block in item.open().timeout(
            const Duration(seconds: 15),
          )) {
            for (int start = 0; start < block.length;) {
              final end = min(block.length, start + chunk - bytes.length);
              bytes.add(block.sublist(start, end));
              start = end;
              if (bytes.length == chunk) await flush();
            }
          }
          await flush();
          hash.close();
          final digest = sink.value.toString();
          if (offset != item.length ||
              item.digest != null && digest != item.digest)
            throw InputFailure('changed', i);
          hashes.add(digest);
        } on InputFailure catch (error) {
          throw InputFailure(error.code, error.slot ?? i);
        } catch (_) {
          throw InputFailure('unavailable', i);
        }
      }
      _check(authorized);
      final sealed = await transport('POST', '/$id/seal', {'hashes': hashes});
      if (sealed['state'] != 'ready') throw const InputFailure('incomplete');
      _check(authorized);
      _receipt = transport;
      unknown = true;
      try {
        await commit(id);
        unknown = false;
      } catch (_) {
        try {
          if (await reconcile()) return;
        } catch (_) {
          /* Keep unknown until a positive receipt. */
        }
        throw InputFailure(unknown ? 'unknown' : 'rejected');
      }
    } catch (_) {
      if (!unknown) {
        try {
          await transport('DELETE', '/$id', null);
        } catch (_) {
          /* The target also expires abandoned batches. */
        }
      }
      rethrow;
    }
  }
}
