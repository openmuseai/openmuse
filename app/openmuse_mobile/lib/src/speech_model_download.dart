import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// A single pinned model file. The installer verifies the final size and SHA-256
/// before publishing any of the staged files.
class SpeechModelDownload {
  SpeechModelDownload(this._http, this._isCancelled);

  final HttpClient _http;
  final bool Function() _isCancelled;
  static const _partSize = 512 * 1024;
  static const _parallel = 3;
  static const _timeout = Duration(seconds: 30);

  Stream<List<int>> read(Uri uri, int size, {required bool ranges}) async* {
    final probe = ranges && size > _partSize;
    final first = await _retry(
      () => _open(uri, probe ? 'bytes=0-${_partSize - 1}' : null),
    );
    // Some origins ignore Range. Accept one complete stream only at offset 0.
    if (first.statusCode == HttpStatus.ok) {
      yield* first.timeout(_timeout);
      return;
    }
    if (!probe) {
      await first.listen(null).cancel();
      throw HttpException('HTTP ${first.statusCode}');
    }
    yield await _part(uri, 0, _partSize, size, first: first);

    // Emit in file order. Only validated chunks count towards progress. Bound
    // pending data even when the first request in a batch is slower than others.
    for (var offset = _partSize; offset < size;) {
      final batch = <Future<Uint8List>>[];
      for (var n = 0; n < _parallel && offset < size; n++) {
        final end = min(size, offset + _partSize);
        batch.add(_part(uri, offset, end, size));
        offset = end;
      }
      for (final bytes in await Future.wait(batch, eagerError: true)) {
        yield bytes;
      }
    }
  }

  Future<HttpClientResponse> _open(Uri uri, String? range) async {
    if (_isCancelled()) throw const HttpException('Download cancelled');
    final request = await _http
        .getUrl(uri)
        .timeout(const Duration(seconds: 25));
    if (range != null) {
      request.headers.set(HttpHeaders.rangeHeader, range);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    }
    return request.close().timeout(
      _timeout,
      onTimeout: () {
        request.abort();
        throw TimeoutException('Model response timeout');
      },
    );
  }

  Future<Uint8List> _part(
    Uri uri,
    int start,
    int end,
    int size, {
    HttpClientResponse? first,
  }) async {
    final span = '$start-${end - 1}';
    return _retry(() async {
      final response = first ?? await _open(uri, 'bytes=$span');
      first = null;
      final status = response.statusCode;
      if (status != HttpStatus.partialContent) {
        await response.listen(null).cancel();
        if (status == 408 || status == 502 || status == 503 || status == 504) {
          throw HttpException('HTTP $status');
        }
        throw FormatException('Unexpected range status $status');
      }
      if (response.headers.value(HttpHeaders.contentRangeHeader) !=
          'bytes $span/$size') {
        await response.listen(null).cancel();
        throw const FormatException('Unexpected model range');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(_timeout)) {
        if (bytes.length + chunk.length > end - start) {
          throw const FormatException('Oversized model range');
        }
        bytes.add(chunk);
      }
      if (bytes.length != end - start) {
        throw const HttpException('Incomplete model range');
      }
      return bytes.takeBytes();
    });
  }

  Future<T> _retry<T>(Future<T> Function() fetch) async {
    for (var attempt = 0; ; attempt++) {
      if (_isCancelled()) throw const HttpException('Download cancelled');
      try {
        return await fetch();
      } on Object catch (e) {
        if (_isCancelled() ||
            attempt >= 2 ||
            !(e is SocketException ||
                e is HttpException ||
                e is TimeoutException)) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 300 << attempt));
      }
    }
  }
}
