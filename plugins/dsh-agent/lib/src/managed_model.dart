import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

const _platform = '/api/muse/model-platform/v1';
const _completion = '/v1/chat/completions';
const managedDshProvider = 'openmuse-managed';
const managedBrokerCredential = 'OPENMUSE_DSH_BROKER_CAPABILITY';

final class ManagedModelFailure implements Exception {
  const ManagedModelFailure(this.code);
  final String code;
}

final class ManagedQuote {
  const ManagedQuote({
    required this.id,
    required this.title,
    required this.priceVersion,
    required this.policyVersion,
    required this.budget,
    required this.notice,
    required this.contextWindow,
    required this.outputLimit,
  });
  final String id, title, policyVersion, budget;
  final Uri notice;
  final int priceVersion, contextWindow, outputLimit;
}

String displayManagedPoints(String micro) {
  final digits = micro.padLeft(7, '0');
  final whole = digits.substring(0, digits.length - 6);
  final fraction = digits
      .substring(digits.length - 6)
      .replaceFirst(RegExp(r'0+$'), '');
  return fraction.isEmpty ? whole : '$whole.$fraction';
}

final class ManagedModelAccount {
  ManagedModelAccount({
    required this.origin,
    required this.accessToken,
    required this.subject,
    bool allowInsecureLoopback = false,
    this.networkGuard,
  }) {
    if (!origin.hasAuthority ||
        origin.userInfo.isNotEmpty ||
        origin.hasQuery ||
        origin.hasFragment ||
        !{'', '/'}.contains(origin.path) ||
        (origin.scheme != 'https' &&
            !(allowInsecureLoopback &&
                origin.scheme == 'http' &&
                {'127.0.0.1', 'localhost', '::1'}.contains(origin.host)))) {
      throw ArgumentError('Invalid account service origin');
    }
  }

  final Uri origin;
  final VoidCallback? networkGuard;
  final Future<String?> Function() accessToken;
  final String? Function() subject;

  HttpClient openClient() {
    final client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = const Duration(seconds: 5);
    return client;
  }

  Future<HttpClientResponse> _open(
    HttpClient client,
    String method,
    String path,
    String token, {
    Map<String, Object?>? body,
    String? key,
  }) async {
    networkGuard?.call();
    final request = await client.openUrl(
      method,
      origin.replace(path: '$_platform$path'),
    );
    request.followRedirects = false;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    if (key != null) request.headers.set('Idempotency-Key', key);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    } else if (method == 'POST') {
      request.contentLength = 0;
    }
    return request.close();
  }

  Future<String> tokenFor(String? account) async {
    if (account == null || account != subject())
      throw const ManagedModelFailure('SIGN_IN_REQUIRED');
    final token = await accessToken();
    if (token == null || token.isEmpty || account != subject()) {
      throw const ManagedModelFailure('SIGN_IN_REQUIRED');
    }
    return token;
  }

  Future<Map<String, dynamic>> _json(
    HttpClient client,
    String method,
    String path,
    String token, {
    Map<String, Object?>? body,
    String? key,
  }) async {
    final response = await _open(
      client,
      method,
      path,
      token,
      body: body,
      key: key,
    ).timeout(const Duration(seconds: 12));
    final bytes = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 12))) {
      bytes.addAll(chunk);
      if (bytes.length > 128 * 1024)
        throw const ManagedModelFailure('MODEL_SERVICE_UNAVAILABLE');
    }
    final data = jsonDecode(utf8.decode(bytes));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final code = data is Map ? data['code'] : null;
      throw ManagedModelFailure(
        code is String && RegExp(r'^[A-Z_]{3,64}$').hasMatch(code)
            ? code
            : 'MODEL_SERVICE_UNAVAILABLE',
      );
    }
    if (data is! Map<String, dynamic>)
      throw const ManagedModelFailure('MODEL_SERVICE_UNAVAILABLE');
    return data;
  }

  Future<ManagedQuote> quote() async {
    final token = await tokenFor(subject());
    final client = openClient();
    try {
      final bootstrap = await _json(client, 'GET', '/bootstrap', token);
      final alias = bootstrap['defaultModelId'];
      if (bootstrap['capability'] != 'pilot' || alias is! String) {
        throw const ManagedModelFailure('MODEL_DISABLED');
      }
      final models = await _json(client, 'GET', '/models', token);
      final model = (models['items'] as List)
          .cast<Map<String, dynamic>>()
          .where((item) => item['id'] == alias && item['status'] == 'available')
          .firstOrNull;
      if (model == null) throw const ManagedModelFailure('MODEL_DISABLED');
      final notice = Uri.parse(bootstrap['policy']['noticeUrl'] as String);
      final budget =
          (bootstrap['defaultDesktopMaxMicropoints'] ??
                  bootstrap['defaultRunMaxMicropoints'])
              as String;
      if (!RegExp(r'^[1-9][0-9]{0,15}$').hasMatch(budget) ||
          !{'https', 'http'}.contains(notice.scheme) ||
          !notice.hasAuthority ||
          notice.userInfo.isNotEmpty)
        throw const ManagedModelFailure('MODEL_SERVICE_UNAVAILABLE');
      return ManagedQuote(
        id: alias,
        title: model['displayName'] as String,
        priceVersion: model['priceVersion'] as int,
        policyVersion: bootstrap['policy']['version'] as String,
        budget: budget,
        notice: notice,
        contextWindow: model['limits']['maxContextTokens'] as int,
        outputLimit: model['limits']['maxOutputTokens'] as int,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<
    ({String available, String reserved, String plan, String membershipState})
  >
  enable(String account, ManagedQuote quote) async {
    final token = await tokenFor(account);
    final client = openClient();
    try {
      await _json(
        client,
        'POST',
        '/consents',
        token,
        body: {'policyVersion': quote.policyVersion},
        key: _uuid(),
      );
      final wallet = await _json(
        client,
        'POST',
        '/wallet/activate',
        token,
        key: _uuid(),
      );
      final membership = await _json(client, 'GET', '/membership', token);
      return (
        available: wallet['available'] as String,
        reserved: wallet['reserved'] as String,
        plan: membership['planCode'] as String,
        membershipState: membership['state'] as String,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<
    ({String available, String reserved, String plan, String membershipState})
  >
  wallet(String account) async {
    final token = await tokenFor(account);
    final client = openClient();
    try {
      final wallet = await _json(client, 'GET', '/wallet', token);
      final membership = await _json(client, 'GET', '/membership', token);
      return (
        available: wallet['available'] as String,
        reserved: wallet['reserved'] as String,
        plan: membership['planCode'] as String,
        membershipState: membership['state'] as String,
      );
    } finally {
      client.close(force: true);
    }
  }
}

final class ManagedModelBroker {
  ManagedModelBroker(
    this.account,
    this.quote,
    this.owner, {
    this.onSettled,
    this.onQuoteChanged,
  });
  final ManagedModelAccount account;
  final ManagedQuote quote;
  final String owner;
  final VoidCallback? onSettled;
  final VoidCallback? onQuoteChanged;
  final String _session = _uuid();
  final String capability = _randomHex(32);
  late final HttpClient _client = account.openClient();
  HttpServer? _server;
  Completer<void>? _active;
  bool _closed = false;

  Future<Uri> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_closed) {
      await server.close(force: true);
      throw const ManagedModelFailure('SIGN_IN_REQUIRED');
    }
    _server = server;
    server.listen((request) => unawaited(_handle(request)));
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
      path: '/v1',
    );
  }

  Future<void> close() async {
    _closed = true;
    _client.close(force: true);
    await _server?.close(force: true);
    await _active?.future;
  }

  // Keep the reservation response and cleanup alive if the stream is stopped.
  // Replay only idempotent control operations, never the inference itself.
  Future<Map<String, dynamic>> _control(
    String path,
    String token,
    String key, {
    Map<String, Object?>? body,
  }) async {
    for (var attempt = 0; ; attempt++) {
      if (body != null && (_closed || owner != account.subject())) {
        throw const ManagedModelFailure('SIGN_IN_REQUIRED');
      }
      final client = account.openClient();
      try {
        return await account._json(
          client,
          'POST',
          path,
          token,
          body: body,
          key: key,
        );
      } on Object catch (error) {
        if (attempt >= 2 ||
            (error is ManagedModelFailure &&
                error.code != 'MODEL_SERVICE_UNAVAILABLE') ||
            (body != null && (_closed || owner != account.subject())))
          rethrow;
      } finally {
        client.close(force: true);
      }
      await Future<void>.delayed(Duration(milliseconds: 150 << attempt));
    }
  }

  Future<void> _handle(HttpRequest request) async {
    var started = false;
    var forwardSuccess = false;
    var quoteChanged = false;
    String? run, accountToken;
    try {
      if (_closed ||
          request.method != 'POST' ||
          request.uri.path != _completion ||
          request.uri.hasQuery ||
          request.headers.value('origin') != null ||
          request.headers.value(HttpHeaders.authorizationHeader) !=
              'Bearer $capability') {
        request.response.statusCode = HttpStatus.forbidden;
        return;
      }
      if (_active != null) {
        request.response.statusCode = HttpStatus.tooManyRequests;
        return;
      }
      _active = Completer<void>();
      started = true;
      final bytes = <int>[];
      await for (final part in request.timeout(const Duration(seconds: 10))) {
        bytes.addAll(part);
        if (bytes.length > 128 * 1024) {
          request.response.statusCode = HttpStatus.requestEntityTooLarge;
          return;
        }
      }
      final payload = jsonDecode(utf8.decode(bytes));
      if (payload is! Map<String, dynamic> ||
          payload['model'] != quote.id ||
          payload['stream'] != true) {
        request.response.statusCode = HttpStatus.badRequest;
        return;
      }
      accountToken = await account.tokenFor(owner);
      final task = _uuid();
      if (_closed) throw const ManagedModelFailure('SIGN_IN_REQUIRED');
      final opened = await _control(
        '/desktop/runs',
        accountToken,
        task,
        body: {
          'conversationId': _session,
          'quote': {
            'clientTaskId': task,
            'policyVersion': quote.policyVersion,
            'modelId': quote.id,
            'priceVersion': quote.priceVersion,
            'maxMicropoints': quote.budget,
          },
        },
      );
      run = opened['run']['id'] as String;
      if (_closed || account.subject() != owner)
        throw const ManagedModelFailure('SIGN_IN_REQUIRED');
      final response = await account
          ._open(
            _client,
            'POST',
            '/desktop/inference$_completion',
            opened['grant']['token'] as String,
            body: payload,
          )
          .timeout(const Duration(seconds: 100));
      final isStream =
          response.statusCode == 200 &&
          response.headers.contentType?.mimeType == 'text/event-stream';
      request.response.statusCode = isStream
          ? 200
          : (response.statusCode == 200 ? 502 : response.statusCode);
      if (isStream) {
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        request.response.headers.set('Cache-Control', 'no-store');
        request.response.bufferOutput = false;
        await request.response.addStream(
          response.timeout(const Duration(seconds: 100)),
        );
        forwardSuccess = true;
      } else {
        final raw = await utf8.decoder
            .bind(response)
            .join()
            .timeout(const Duration(seconds: 5));
        final data = jsonDecode(raw);
        final code = data is Map ? data['code'] : null;
        quoteChanged = code == 'VERSION_CHANGED';
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'error': {
              'message':
                  code is String && RegExp(r'^[A-Z_]{3,64}$').hasMatch(code)
                  ? code
                  : 'MODEL_SERVICE_UNAVAILABLE',
            },
          }),
        );
      }
    } on Object catch (error) {
      quoteChanged =
          error is ManagedModelFailure && error.code == 'VERSION_CHANGED';
      try {
        request.response.statusCode = switch (error) {
          ManagedModelFailure(code: 'SIGN_IN_REQUIRED' || 'UNAUTHENTICATED') =>
            HttpStatus.unauthorized,
          ManagedModelFailure(
            code: 'INSUFFICIENT_POINTS' ||
                'INSUFFICIENT_CREDIT' ||
                'RUN_BUDGET_EXCEEDED',
          ) =>
            HttpStatus.paymentRequired,
          ManagedModelFailure(code: 'VERSION_CHANGED') => HttpStatus.conflict,
          _ => HttpStatus.badGateway,
        };
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'error': {
              'message': error is ManagedModelFailure
                  ? error.code
                  : 'MODEL_SERVICE_UNAVAILABLE',
            },
          }),
        );
      } on StateError {
        // Headers already sent by the stream. Closing signals partial output.
      }
    } finally {
      try {
        await request.response.close();
      } on Object {
        // A disconnected UI cannot keep the local broker busy.
      }
      if (started) {
        if (!forwardSuccess && run != null && accountToken != null) {
          try {
            await _control(
              '/runs/${Uri.encodeComponent(run)}/cancel',
              accountToken,
              _uuid(),
            );
          } on Object {
            // After bounded retries the platform expires unresolved reservations.
          }
        }
        _active!.complete();
        _active = null;
        if (!_closed) {
          if (quoteChanged) {
            onQuoteChanged?.call();
          } else {
            onSettled?.call();
          }
        }
      }
    }
  }
}

typedef VoidCallback = void Function();

String _randomHex(int count) {
  final random = Random.secure();
  return List.generate(
    count,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String _uuid() {
  final raw = _randomHex(16);
  return '${raw.substring(0, 8)}-${raw.substring(8, 12)}-4${raw.substring(13, 16)}-8${raw.substring(17, 20)}-${raw.substring(20)}';
}
