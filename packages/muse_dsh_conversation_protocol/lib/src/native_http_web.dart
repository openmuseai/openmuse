import 'package:http/http.dart' as http;
import 'package:http/browser_client.dart';
import 'native_http_types.dart';

/// Browser owns HttpOnly pairing cookies. Never copy them into Dart/JS state.
final class DshNativeHttp {
  DshNativeHttp(Object? client)
    : _client =
          (client as http.Client?) ?? (BrowserClient()..withCredentials = true);
  final http.Client _client;
  Future<DshHttpResponse> send(
    String method,
    Uri url, {
    required Map<String, String> headers,
    List<int>? body,
    required Duration timeout,
  }) async {
    final request = http.Request(method, url)
      ..followRedirects = false
      ..headers.addAll(headers);
    if (body != null) request.bodyBytes = body;
    final response = await _client.send(request).timeout(timeout);
    return DshHttpResponse(
      response.statusCode,
      response.headers,
      response.stream,
    );
  }

  void close() => _client.close();
}
