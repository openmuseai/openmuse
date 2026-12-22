import 'dart:io';
import 'native_http_types.dart';

/// Native cookie jar remains per Desktop connection, never global.
final class DshNativeHttp {
  DshNativeHttp(Object? client)
    : _client = (client as HttpClient?) ?? HttpClient() {
    _client.idleTimeout = const Duration(minutes: 2);
  }
  final HttpClient _client;
  final _cookies = <String, ({int requestId, Cookie cookie})>{};
  int _nextRequestId = 0;

  Future<DshHttpResponse> send(
    String method,
    Uri url, {
    required Map<String, String> headers,
    List<int>? body,
    required Duration timeout,
  }) async {
    _client.connectionTimeout = timeout;
    final request = await _client.openUrl(method, url).timeout(timeout);
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    final requestId = _nextRequestId++;
    request.cookies.addAll(_cookies.values.map((entry) => entry.cookie));
    if (body != null) request.add(body);
    final response = await request.close().timeout(timeout);
    for (final cookie in response.cookies) {
      // A delayed response (including a 401 that clears a cookie) must not
      // overwrite a newer bootstrap. Other cookie names remain independent.
      final current = _cookies[cookie.name];
      if (current != null && current.requestId > requestId) continue;
      _cookies[cookie.name] = (requestId: requestId, cookie: cookie);
    }
    final values = <String, String>{};
    response.headers.forEach((k, v) => values[k] = v.join(','));
    return DshHttpResponse(response.statusCode, values, response);
  }

  void close() => _client.close(force: true);
}
