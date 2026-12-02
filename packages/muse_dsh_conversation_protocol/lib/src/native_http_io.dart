import 'dart:io';
import 'native_http_types.dart';

/// Native cookie jar remains per Desktop connection, never global.
final class DshNativeHttp {
  DshNativeHttp(Object? client)
    : _client = (client as HttpClient?) ?? HttpClient() {
    _client.idleTimeout = const Duration(minutes: 2);
  }
  final HttpClient _client;
  final Map<String, Cookie> _cookies = {};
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
    request.cookies.addAll(_cookies.values);
    if (body != null) request.add(body);
    final response = await request.close().timeout(timeout);
    for (final cookie in response.cookies) {
      _cookies[cookie.name] = cookie;
    }
    final values = <String, String>{};
    response.headers.forEach((k, v) => values[k] = v.join(','));
    return DshHttpResponse(response.statusCode, values, response);
  }

  void close() => _client.close(force: true);
}
