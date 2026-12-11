import 'dart:io';

/// An OS-selected route. This never contains proxy credentials or a fallback
/// that the operating system did not explicitly select.
final class ServiceProxyRoute {
  const ServiceProxyRoute.direct() : _pac = 'DIRECT';
  const ServiceProxyRoute.unavailable() : _pac = null;

  factory ServiceProxyRoute.http(String host, int port) {
    final address = InternetAddress.tryParse(host);
    if (host.isEmpty ||
        host.length > 253 ||
        (address == null && !RegExp(r'^[a-zA-Z0-9_.-]+$').hasMatch(host)) ||
        port < 1 ||
        port > 65535) {
      throw const FormatException('Invalid system proxy route');
    }
    final authority = address?.type == InternetAddressType.IPv6
        ? '[$host]'
        : host;
    return ServiceProxyRoute._('PROXY $authority:$port');
  }

  const ServiceProxyRoute._(this._pac);
  final String? _pac;

  static String resolve(List<ServiceProxyRoute> routes) {
    if (routes.isEmpty || routes.any((route) => route._pac == null)) {
      throw const SocketException('System proxy unavailable');
    }
    return routes.map((route) => route._pac!).join('; ');
  }
}

/// URI origin identity shared by HTTP and its WebSocket transport.
String serviceNetworkOrigin(Uri uri) {
  final scheme = switch (uri.scheme) {
    'wss' => 'https',
    'ws' => 'http',
    final value => value,
  };
  return Uri(
    scheme: scheme,
    host: uri.host,
    port: uri.hasPort && uri.port != 0 ? uri.port : null,
  ).origin;
}
