import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/services.dart';
import 'bridge.dart';

/// A static frontend/semantic bridge inside the Desktop process, not another
/// DSH Host or per-tenant Agent. It cannot proxy arbitrary URLs or RPCs.
final class DshFrontendLoopback {
  DshFrontendLoopback._(this.bridge, this._server, this._token);
  final RemoteAgentFrontendBridge bridge;
  final HttpServer _server;
  final String _token;
  final _streams = <HttpResponse, _EventSink>{};
  bool _closed = false;
  String get _cookie => 'openmuse_cloud_${_server.port}';
  Uri get origin =>
      Uri(scheme: 'http', host: _server.address.address, port: _server.port);
  Uri get launchUrl =>
      origin.replace(path: '/', queryParameters: {'token': _token});
  static const _files = {
    'index.html': 'text/html',
    'entry.js': 'text/javascript',
    'entry.css': 'text/css',
    'bootstrap.js': 'text/javascript',
    'provenance.json': 'application/json',
  };
  static Future<DshFrontendLoopback> start(
    RemoteAgentFrontendBridge bridge,
  ) async {
    final token = List.generate(
      32,
      (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final carrier = DshFrontendLoopback._(bridge, server, token);
    try {
      bridge.addListener(carrier._changed);
      server.listen((request) => unawaited(carrier._handle(request)));
      return carrier;
    } on Object {
      await server.close(force: true);
      rethrow;
    }
  }

  void _changed() {
    if (_closed) return;
    final packet = 'data: ${jsonEncode(bridge.snapshot)}\n\n';
    for (final sink in _streams.values.toList()) sink.push(packet);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.set('cache-control', 'no-store');
    response.headers.set('x-content-type-options', 'nosniff');
    response.headers.set('referrer-policy', 'no-referrer');
    response.headers.set(
      'content-security-policy',
      "default-src 'none'; script-src 'self' 'unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'none'",
    );
    try {
      final from = request.headers.value('origin');
      if (request.headers.value('host') != origin.authority ||
          (from != null && from != origin.toString()) ||
          _closed) {
        response.statusCode = 403;
        return;
      }
      final exchange =
          request.method == 'GET' &&
          request.uri.path == '/' &&
          request.uri.queryParameters['token'] == _token;
      if (exchange) {
        response.cookies.add(
          Cookie(_cookie, _token)
            ..httpOnly = true
            ..sameSite = SameSite.strict
            ..path = '/',
        );
        response.statusCode = HttpStatus.seeOther;
        response.headers.set(HttpHeaders.locationHeader, '/');
        return;
      } else if (!request.cookies.any(
        (c) => c.name == _cookie && c.value == _token,
      )) {
        response.statusCode = 401;
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/snapshot') {
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode(bridge.snapshot));
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/events') {
        if (_streams.length >= 4) {
          response.statusCode = 429;
          return;
        }
        // HttpResponse otherwise chooses a text encoding when first written.
        // EventSource requires UTF-8; make the wire contract explicit for WebKit.
        response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        response.bufferOutput = false;
        final sink = _EventSink(response, () => _streams.remove(response));
        _streams[response] = sink;
        sink.push('data: ${jsonEncode(bridge.snapshot)}\n\n');
        unawaited(
          response.done
              .catchError((Object _) {})
              .whenComplete(() => _streams.remove(response)),
        );
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/bridge') {
        if (from != origin.toString() ||
            request.headers.contentType?.mimeType != 'application/json') {
          response.statusCode = 403;
          return;
        }
        final bytes = <int>[];
        await for (final chunk in request) {
          bytes.addAll(chunk);
          if (bytes.length > 256 * 1024) {
            response.statusCode = 413;
            return;
          }
        }
        final body = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        final method = body['method'];
        final input = body['input'];
        if (method is! String || input is! Map<String, dynamic>) {
          response.statusCode = 400;
          return;
        }
        final value = await bridge.request(method, input);
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'value': value,
            if (method != 'draft') 'snapshot': bridge.snapshot,
          }),
        );
        return;
      }
      if (request.method != 'GET') {
        response.statusCode = 405;
        return;
      }
      final file = request.uri.path == '/'
          ? 'index.html'
          : request.uri.path.substring(1);
      final type = _files[file];
      if (type == null) {
        response.statusCode = 404;
        return;
      }
      final bytes = await rootBundle.load(
        'packages/openmuse_remote_agent_frontend/assets/$file',
      );
      response.headers.set('content-type', type);
      response.add(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } on Object {
      try {
        response.statusCode = 400;
        response.write('{"error":"CLOUD_FRONTEND_REQUEST_FAILED"}');
      } on Object {
        /* The view may have disconnected after its headers. */
      }
    } finally {
      if (!_streams.containsKey(response)) {
        try {
          await response.close();
        } on Object {
          /* A closed carrier owns no work. */
        }
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    bridge.removeListener(_changed);
    for (final sink in _streams.values.toList()) sink.close();
    _streams.clear();
    await _server.close(force: true);
  }
}

// At most one snapshot in flight and one replacement: a suspended view cannot
// accumulate the complete journal once per event or keystroke.
final class _EventSink {
  _EventSink(this.response, this.onClosed);
  final HttpResponse response;
  final void Function() onClosed;
  String? _pending;
  bool _busy = false, _closed = false;
  void push(String packet) {
    if (_closed) return;
    _pending = packet;
    if (!_busy) unawaited(_drain());
  }

  Future<void> _drain() async {
    _busy = true;
    try {
      while (!_closed && _pending != null) {
        final packet = _pending!;
        _pending = null;
        response.write(packet);
        await response.flush();
      }
    } on Object {
      close();
    } finally {
      _busy = false;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _pending = null;
    onClosed();
    unawaited(response.close().catchError((Object _) {}));
  }
}
