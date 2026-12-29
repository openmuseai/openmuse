import 'package:openmuse_workspace_paired/openmuse_workspace_paired.dart';

/// Prefer a user's regular Desktop, then a provisioned Linux cloud desktop.
/// Never automatically send a bearer token to a device-supplied third party.
List<AccountDevice> automaticDesktops(
  Iterable<AccountDevice> devices, {
  required Uri relay,
  String? connectedRef,
}) {
  bool managed(AccountDevice d) => d.capabilities.contains('desktop.cloud');
  final candidates = devices.where((d) {
    final origin = d.transportOrigin;
    return d.online &&
        d.supportsPairedDesktop &&
        (!managed(d) || d.platform == 'linux') &&
        origin != null &&
        origin.scheme == 'https' &&
        origin.userInfo.isEmpty &&
        !origin.hasQuery &&
        !origin.hasFragment &&
        (origin.path.isEmpty || origin.path == '/') &&
        origin.origin == relay.origin;
  }).toList();
  int priority(AccountDevice d) =>
      (managed(d) ? 2 : 0) + (connectedRef == d.deviceRef ? 0 : 1);
  candidates.sort((a, b) {
    final rank = priority(a).compareTo(priority(b));
    if (rank != 0) return rank;
    final age = b.lastSeenAt.compareTo(a.lastSeenAt);
    return age != 0 ? age : a.deviceRef.compareTo(b.deviceRef);
  });
  return candidates;
}
