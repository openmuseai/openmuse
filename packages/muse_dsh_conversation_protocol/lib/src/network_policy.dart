/// Strict numeric private transport addresses. This never enables HTTP itself.
bool isPrivateNativeTransportHost(String host) {
  final parts = host.split('.');
  if (parts.length == 4) {
    final bytes = parts.map(int.tryParse).toList();
    if (bytes.any((n) => n == null || n < 0 || n > 255) ||
        parts.any((p) => !RegExp(r'^[0-9]{1,3}$').hasMatch(p)))
      return false;
    return bytes[0] == 10 ||
        (bytes[0] == 192 && bytes[1] == 168) ||
        (bytes[0] == 172 && bytes[1]! >= 16 && bytes[1]! <= 31);
  }
  // A valid IPv6 ULA must start fc/fd; reject names, zones and malformed literals.
  final value = host.toLowerCase();
  if (!RegExp(r'^f[cd][0-9a-f]{2}:').hasMatch(value) ||
      !RegExp(r'^[0-9a-f:]+$').hasMatch(value))
    return false;
  final groups = value.split(':');
  if (groups.any((g) => g.length > 4)) return false;
  if (value.contains('::'))
    return value.indexOf('::') == value.lastIndexOf('::') &&
        groups.where((g) => g.isNotEmpty).length < 8;
  return groups.length == 8 && groups.every((g) => g.isNotEmpty);
}
