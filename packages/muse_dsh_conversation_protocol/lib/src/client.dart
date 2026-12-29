import 'network_policy.dart';
import 'turn_inputs.dart';
import 'connection_trace.dart';
import 'dart:async';
import 'dart:convert';
import 'native_http.dart';

import 'models.dart';
import 'native_ui.dart';

final class DshNativeGatewayException implements Exception {
  const DshNativeGatewayException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

final class DshNativeGatewayClient {
  DshNativeGatewayClient({
    required this.origin,
    required this.bootstrapPath,
    this.allowInsecureLoopback = false,
    this.allowInsecurePrivateNetworkForTesting = false,
    this.requestTimeout = const Duration(seconds: 20),
    Map<String, String> headers = const {},
    Object? client,
    this.pathPrefix = '',
    ConnectionTrace? trace,
  }) : trace = trace ?? ConnectionTrace(),
       headers = Map.unmodifiable(headers),
       _client = DshNativeHttp(client);

  final ConnectionTrace trace;
  final Uri origin;
  final String bootstrapPath;
  final bool allowInsecureLoopback;
  final bool allowInsecurePrivateNetworkForTesting;
  final Duration requestTimeout;
  final Map<String, String> headers;
  final DshNativeHttp _client;
  final String pathPrefix;
  Uri _url(String path) => origin.resolve('$pathPrefix$path');
  bool _bootstrapped = false;
  int _sessionGeneration = 0;
  Future<void>? _recovery;

  Future<DshGatewayHello>? _initialization;

  Future<DshGatewayHello> initialize() =>
      _initialization ??= _initialize().catchError((Object error) {
        _initialization = null;
        throw error;
      });

  Future<DshGatewayHello> _initialize() async {
    _validateOrigin();
    await _bootstrap();
    final value = await _jsonRequest('GET', '/openmuse-native/v1/hello');
    return DshGatewayHello.fromJson(value);
  }

  Future<List<DshNativeSessionSummary>>? _sessionsRequest;

  Future<List<DshNativeSessionSummary>> listSessions() => _sessionsRequest ??=
      _listSessions().whenComplete(() => _sessionsRequest = null);

  Future<List<DshNativeSessionSummary>> _listSessions() async {
    final value = await _jsonRequest('GET', '/openmuse-native/v1/sessions');
    final items = value['items'];
    if (items is! List) throw const FormatException('sessions.items missing');
    return items
        .whereType<Map>()
        .map(
          (item) =>
              DshNativeSessionSummary.fromJson(item.cast<String, Object?>()),
        )
        .toList(growable: false);
  }

  Future<List<DshNativeWorkspaceSummary>> listWorkspaces() async {
    final value = await _jsonRequest('GET', '/openmuse-native/v1/workspaces');
    final items = value['items'];
    if (items is! List) throw const FormatException('workspaces.items missing');
    return items
        .whereType<Map>()
        .map(
          (item) =>
              DshNativeWorkspaceSummary.fromJson(item.cast<String, Object?>()),
        )
        .toList(growable: false);
  }

  Future<DshNativeCreatedSession> createSession({
    required String workspaceId,
    String agentPreset = 'standard',
  }) async => DshNativeCreatedSession.fromJson(
    await _jsonRequest(
      'POST',
      '/openmuse-native/v1/session/create',
      body: {'workspaceId': workspaceId, 'agentPreset': agentPreset},
    ),
  );

  Future<DshNativeNegotiation> negotiate(
    DshNativeCapabilities capabilities,
  ) async => DshNativeNegotiation.fromJson(
    await _jsonRequest(
      'POST',
      '/openmuse-native/v1/negotiate',
      body: capabilities.toJson(),
    ),
  );

  Stream<DshFollowFrame> follow(String sessionId) async* {
    final span = trace.start('dsh.follow_first_frame');
    try {
      final uri = _url(
        '/openmuse-native/v1/session/follow',
      ).replace(queryParameters: {'sessionId': sessionId});
      final response = await _sendWithRecovery(
        'GET',
        uri,
        headers: _headers(span),
        readOnly: true,
      );
      span.mark('headers', status: response.statusCode);
      if (response.statusCode != 200) {
        throw DshNativeGatewayException(
          await _failureMessage(response),
          statusCode: response.statusCode,
        );
      }
      String? eventName;
      final data = StringBuffer();
      await for (final line
          in response.stream
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .timeout(const Duration(seconds: 45))) {
        if (line.isEmpty) {
          if (data.isNotEmpty) {
            final decoded = jsonDecode(data.toString());
            if (eventName == 'error') {
              final value = jsonMap(decoded, 'SSE error');
              throw DshNativeGatewayException(
                value['detail'] as String? ?? 'DSH follow failed',
              );
            }
            final frame = DshFollowFrame.fromJson(
              jsonMap(decoded, 'SSE frame'),
            );
            span.end();
            yield frame;
          }
          eventName = null;
          data.clear();
          continue;
        }
        if (line.startsWith('event:')) {
          eventName = line.substring(6).trim();
        } else if (line.startsWith('data:')) {
          if (data.isNotEmpty) data.write('\n');
          data.write(line.substring(5).trimLeft());
        }
      }
    } finally {
      span.end(ok: false);
    }
  }

  /// Reads a bounded, durable journal page through the sequence advertised by
  /// [summary]. This is the recovery path for lost, buffered, or half-open SSE
  /// streams; callers can feed the returned snapshot into the same reducer as
  /// a follow snapshot.
  Future<DshSnapshotFrame> sessionPage(
    DshNativeSessionSummary summary, {
    int? beforeSeq,
  }) async {
    final throughSeq = summary.headSeq;
    final value = await _jsonRequest(
      'POST',
      '/openmuse-native/v1/session/page',
      body: {
        'sessionId': summary.sessionId,
        'throughSeq': throughSeq,
        if (beforeSeq != null) 'beforeSeq': beforeSeq,
      },
    );
    return DshFollowFrame.fromJson({
          'type': 'snapshot',
          'header': {'id': summary.sessionId},
          'cursor': throughSeq,
          'records': value['records'],
          'hasMore': value['hasMore'] == true,
          'projections': summary.projections,
        })
        as DshSnapshotFrame;
  }

  Future<void> prompt({
    required String sessionId,
    required String requestId,
    required String text,
    String mode = 'queue',
    TurnBatch? inputs,
    bool Function()? authorized,
  }) async {
    Future<void> commit(String? batch) async {
      final value = await _jsonRequest(
        'POST',
        '/openmuse-native/v1/session/prompt',
        body: {
          'sessionId': sessionId,
          'requestId': requestId,
          if (batch != null) 'batchId': batch,
          'mode': mode,
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      );
      if (value['accepted'] != true) {
        throw const DshNativeGatewayException('DSH rejected the prompt');
      }
    }

    if (inputs == null) return commit(null);
    final generation = _sessionGeneration;
    await inputs.deliver(
      (method, path, data) async {
        final route =
            '/openmuse-native/v1/attachments$path?sessionId=${Uri.encodeQueryComponent(sessionId)}';
        if (data is! List<int>)
          return _jsonRequest(method, route, body: data as JsonMap?);
        final response = await _sendWithRecovery(
          'PUT',
          _url(route),
          readOnly: false,
          headers: {
            ..._headers(null),
            'Content-Type': 'application/octet-stream',
          },
          body: data,
        );
        final body = await response.stream
            .transform(utf8.decoder)
            .join()
            .timeout(requestTimeout);
        if (response.statusCode != 200 || body.length > 1024)
          throw const InputFailure('upload');
        return jsonDecode(body) as JsonMap;
      },
      () => generation == _sessionGeneration && authorized?.call() == true,
      commit,
    );
  }

  Future<void> cancel(String sessionId) async {
    final value = await _jsonRequest(
      'POST',
      '/openmuse-native/v1/session/cancel',
      body: {'sessionId': sessionId},
    );
    if (value['accepted'] != true) {
      throw const DshNativeGatewayException('DSH rejected cancellation');
    }
  }

  Future<DshNativeSessionOptions> sessionOptions(
    String sessionId,
  ) async => DshNativeSessionOptions.fromJson(
    await _jsonRequest(
      'GET',
      '/openmuse-native/v1/session/options?sessionId=${Uri.encodeQueryComponent(sessionId)}',
    ),
  );

  Future<DshNativeModelSelection> selectModel({
    required String sessionId,
    required String provider,
    required String model,
    String? reasoningEffort,
  }) async {
    final value = await _jsonRequest(
      'POST',
      '/openmuse-native/v1/session/model',
      body: {
        'sessionId': sessionId,
        'provider': provider,
        'model': model,
        if (reasoningEffort != null) 'reasoningEffort': reasoningEffort,
      },
    );
    return DshNativeModelSelection.fromJson(jsonMap(value['selected']));
  }

  Future<String> selectPermission({
    required String sessionId,
    required String preset,
  }) async {
    final value = await _jsonRequest(
      'POST',
      '/openmuse-native/v1/session/permission',
      body: {'sessionId': sessionId, 'preset': preset},
    );
    final selected = value['selected'];
    if (selected is! String || selected.isEmpty) {
      throw const FormatException('selected permission missing');
    }
    return selected;
  }

  Future<void> answerQuestion({
    required String sessionId,
    required List<JsonMap> answers,
  }) async {
    final value = await _jsonRequest(
      'POST',
      '/openmuse-native/v1/session/question/answer',
      body: {'sessionId': sessionId, 'answers': answers},
    );
    if (value['accepted'] != true) {
      throw const DshNativeGatewayException('DSH rejected the question answer');
    }
  }

  Future<DshNativeWorkspaceChanges> workspaceChanges({
    required String sessionId,
    required int seq,
  }) async => DshNativeWorkspaceChanges.fromJson(
    await _jsonRequest(
      'GET',
      '/openmuse-native/v1/session/changes?sessionId=${Uri.encodeQueryComponent(sessionId)}&seq=$seq',
    ),
  );

  Future<DshNativeArtifactPreview> workspaceChangePreview({
    required String sessionId,
    required int seq,
    required int index,
  }) async => DshNativeArtifactPreview.fromJson(
    await _jsonRequest(
      'GET',
      '/openmuse-native/v1/session/changes/preview?sessionId=${Uri.encodeQueryComponent(sessionId)}&seq=$seq&index=$index',
    ),
  );

  Future<void> openWorkspaceChangeOnDesktop({
    required String sessionId,
    required int seq,
    required int index,
  }) async {
    final value = await _jsonRequest(
      'POST',
      '/openmuse-native/v1/session/changes/open',
      body: {'sessionId': sessionId, 'seq': seq, 'index': index},
    );
    if (value['opened'] != true) {
      throw const DshNativeGatewayException('Desktop did not open the file');
    }
  }

  /// Asks Desktop to open a file declared by `deliverables/presented`.
  ///
  /// The server re-reads the event at [seq] and uses [index] in that event's
  /// original `files` array. [action] is `open` or `reveal`.
  Future<void> openPresentedFile({
    required String sessionId,
    required int seq,
    required int index,
    String action = 'open',
  }) async {
    final value = await _jsonRequest(
      'POST',
      '/openmuse-native/v1/session/presented/open',
      body: {
        'sessionId': sessionId,
        'seq': seq,
        'index': index,
        'action': action,
      },
    );
    if (value['opened'] != true) {
      throw const DshNativeGatewayException('Desktop did not open the file');
    }
  }

  void close() => _client.close();

  Future<void> _bootstrap() async {
    if (_bootstrapped || bootstrapPath.isEmpty) return;
    return trace.measure('dsh.bootstrap', (span) async {
      _validateOrigin();
      var target = origin.resolve(bootstrapPath);
      if (!_sameOrigin(target, origin) || target.userInfo.isNotEmpty) {
        throw const DshNativeGatewayException('Unsafe DSH bootstrap origin');
      }
      for (var redirect = 0; redirect < 4; redirect++) {
        final response = await _client.send(
          'GET',
          target,
          headers: _headers(span),
          timeout: requestTimeout,
        );
        await response.stream.drain<void>().timeout(requestTimeout);
        if (![301, 302, 303, 307, 308].contains(response.statusCode)) {
          if (response.statusCode >= 400) {
            throw DshNativeGatewayException(
              'DSH bootstrap failed (${response.statusCode})',
              statusCode: response.statusCode,
            );
          }
          _bootstrapped = true;
          return;
        }
        final location = response.headers['location'];
        if (location == null) {
          throw const DshNativeGatewayException(
            'DSH bootstrap redirect has no location',
          );
        }
        final next = target.resolve(location);
        if (!_sameOrigin(next, origin)) {
          throw const DshNativeGatewayException(
            'DSH bootstrap attempted a cross-origin redirect',
          );
        }
        target = next;
      }
      throw const DshNativeGatewayException('Too many DSH bootstrap redirects');
    });
  }

  Future<void> _renewSession() async {
    _bootstrapped = false;
    await _bootstrap();
    _sessionGeneration++;
  }

  // Recover only before consuming a successful body or yielding a stream.
  // Concurrent 401s share a bootstrap, including late replies from the old session.
  Future<DshHttpResponse> _sendWithRecovery(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    required bool readOnly,
    List<int>? body,
  }) async {
    Future<DshHttpResponse> send() => _client.send(
      method,
      uri,
      headers: headers,
      body: body,
      timeout: requestTimeout,
    );
    final generation = _sessionGeneration;
    final response = await send();
    if (response.statusCode != 401 || !readOnly || bootstrapPath.isEmpty) {
      return response;
    }
    await response.stream.drain<void>().timeout(requestTimeout);
    if (generation == _sessionGeneration) {
      await (_recovery ??= _renewSession().whenComplete(
        () => _recovery = null,
      ));
    }
    return send();
  }

  Future<JsonMap> _jsonRequest(
    String method,
    String path, {
    JsonMap? body,
  }) async {
    return trace.measure('http.${ConnectionTrace.route(path)}', (span) async {
      final response = await _sendWithRecovery(
        method,
        _url(path),
        readOnly:
            method == 'GET' ||
            (method == 'POST' &&
                const {
                  '/openmuse-native/v1/session/page',
                  '/openmuse-native/v1/negotiate',
                }.contains(path)),
        headers: {
          ..._headers(span),
          if (body != null) 'Content-Type': 'application/json',
        },
        body: body == null ? null : utf8.encode(jsonEncode(body)),
      );
      span.mark('headers', status: response.statusCode);
      final bytes = await response.stream
          .fold<List<int>>(<int>[], (value, chunk) => value..addAll(chunk))
          .timeout(requestTimeout);
      span.mark('body', bytes: bytes.length);
      Object? decoded;
      try {
        decoded = bytes.isEmpty
            ? <String, Object?>{}
            : jsonDecode(utf8.decode(bytes));
      } on FormatException {
        // Proxies may return plain text instead of a JSON error.
        if (response.statusCode >= 200 && response.statusCode < 300) rethrow;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final value = decoded is Map ? decoded.cast<String, Object?>() : null;
        throw DshNativeGatewayException(
          value?['detail'] as String? ??
              value?['error'] as String? ??
              'DSH request failed (${response.statusCode})',
          statusCode: response.statusCode,
        );
      }
      final result = jsonMap(decoded, 'response');
      span.mark('decoded');
      return result;
    });
  }

  Map<String, String> _headers(ConnectionSpan? span) => {
    if (span != null) 'traceparent': span.traceparent,
    ...headers,
  };

  Future<String> _failureMessage(DshHttpResponse response) async {
    try {
      final decoded = jsonDecode(await utf8.decodeStream(response.stream));
      final value = jsonMap(decoded);
      return value['detail'] as String? ??
          value['error'] as String? ??
          'DSH follow failed';
    } on Object {
      return 'DSH follow failed (${response.statusCode})';
    }
  }

  void _validateOrigin() {
    final loopback = const {
      'localhost',
      '127.0.0.1',
      '::1',
      '10.0.2.2',
    }.contains(origin.host);
    final safe =
        origin.scheme == 'https' ||
        (origin.scheme == 'http' && allowInsecureLoopback && loopback) ||
        (origin.scheme == 'http' &&
            allowInsecurePrivateNetworkForTesting &&
            isPrivateNativeTransportHost(origin.host));
    if (!safe ||
        origin.userInfo.isNotEmpty ||
        (pathPrefix.isNotEmpty &&
            (!RegExp(r'^/[A-Za-z0-9_/-]+$').hasMatch(pathPrefix) ||
                pathPrefix.contains('..') ||
                pathPrefix.endsWith('/')))) {
      throw const DshNativeGatewayException('Unsafe DSH origin');
    }
  }

  bool _sameOrigin(Uri first, Uri second) =>
      first.scheme == second.scheme &&
      first.host == second.host &&
      first.port == second.port;
}
