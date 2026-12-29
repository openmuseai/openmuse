import 'dart:async';
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'package:openmuse_mobile_core/openmuse_mobile_core.dart';

enum DocumentPermission { denied, readOnly, edit }

/// Scope mobile presentations to the current account's live cloud grant.
/// The server still has to authorize every read and write independently.
final class CloudDocumentAccess {
  CloudDocumentAccess(this.service, this.workspace, this.document);
  final AppFlowyCloudWorkspaceService service;
  final String workspace, document;

  Future<DocumentPermission> read() async {
    try {
      final role = await service.workspaceRole(workspace);
      if (role != AppFlowyWorkspaceRole.guest) return DocumentPermission.edit;
      // Guests may lose this page while retaining other shares.
      final tree = await service.sharedTree(workspace);
      return tree.nodes.containsKey(document)
          ? DocumentPermission.readOnly
          : DocumentPermission.denied;
    } on CloudServiceException catch (error) {
      if (error.code == CloudServiceErrorCode.unauthorized) {
        return DocumentPermission.denied;
      }
      rethrow;
    }
  }

  Stream<void> revoked(
    DocumentPermission initial, {
    Duration interval = const Duration(seconds: 5),
  }) {
    return Stream<void>.periodic(interval)
        .asyncMap((_) async {
          try {
            final current = await read();
            return current == DocumentPermission.denied ||
                (initial == DocumentPermission.edit &&
                    current != DocumentPermission.edit);
          } on CloudServiceException {
            // Preserve local work on transient network loss. Retry next tick.
            return false;
          }
        })
        .where((lost) => lost)
        .take(1)
        .map<void>((_) {});
  }
}
