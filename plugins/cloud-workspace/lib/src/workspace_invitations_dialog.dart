import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'workspace_invitations_controller.dart';

Future<void> showWorkspaceInvitationsDialog(
  BuildContext context, {
  required OpenMuseAuthenticationController authentication,
  required AppFlowyCloudWorkspaceService service,
  Future<void> Function()? onJoined,
}) => showDialog<void>(
  context: context,
  builder: (_) => WorkspaceInvitationsDialog(
    authentication: authentication,
    service: service,
    onJoined: onJoined,
  ),
);

class WorkspaceInvitationsDialog extends StatefulWidget {
  const WorkspaceInvitationsDialog({
    super.key,
    required this.authentication,
    required this.service,
    this.onJoined,
  });
  final OpenMuseAuthenticationController authentication;
  final AppFlowyCloudWorkspaceService service;
  final Future<void> Function()? onJoined;
  @override
  State<WorkspaceInvitationsDialog> createState() =>
      _WorkspaceInvitationsDialogState();
}

class _WorkspaceInvitationsDialogState
    extends State<WorkspaceInvitationsDialog> {
  late final c = WorkspaceInvitationsController(
    authentication: widget.authentication,
    service: widget.service,
    onJoined: widget.onJoined,
  );
  @override
  void initState() {
    super.initState();
    unawaited(c.refresh());
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  String status(AppFlowyWorkspaceInvitation value) => switch (value.status) {
    AppFlowyWorkspaceInvitationStatus.pending =>
      c.unconfirmedIds.contains(value.id)
          ? stringsOf(context).format('cloud.result.unconfirmed')
          : stringsOf(context).format('cloud.pending'),
    AppFlowyWorkspaceInvitationStatus.accepted => stringsOf(
      context,
    ).format('cloud.accepted'),
    AppFlowyWorkspaceInvitationStatus.rejected => stringsOf(
      context,
    ).format('cloud.closed'),
    AppFlowyWorkspaceInvitationStatus.unsupported => stringsOf(
      context,
    ).format('cloud.unsupported.invitation.status'),
  };
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) => Dialog(
      key: const ValueKey('cloud-invitations.dialog'),
      insetPadding: const EdgeInsets.all(16),
      child: SizedBox(
        width: 600,
        height: math.max(
          0,
          math.min(560, MediaQuery.sizeOf(context).height - 32),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      stringsOf(context).format('cloud.workspace.invitations'),
                      style: Theme.of(context).textTheme.titleLarge,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('cloud-invitations.close'),
                    tooltip: stringsOf(context).format('mobile.close.94058aa6'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            if (c.busy)
              const LinearProgressIndicator(
                key: ValueKey('cloud-invitations.busy'),
                minHeight: 2,
              ),
            if (c.failure != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(switch (c.failure) {
                  'account_changed' => stringsOf(context).format(
                    'cloud.account.changed.close.and.reopen.this.dialog',
                  ),
                  'unconfirmed' => stringsOf(
                    context,
                  ).format('cloud.the.result.is.unconfirmed.refresh.to.check'),
                  'invitation_changed' => stringsOf(
                    context,
                  ).format('cloud.the.invitation.changed.refresh.to.check'),
                  _ => stringsOf(context).format(
                    'cloud.invitations.are.unavailable.refresh.to.retry',
                  ),
                }, key: const ValueKey('cloud-invitations.failure')),
              ),
            Expanded(
              child: c.invitations.isEmpty
                  ? Center(
                      child: Text(
                        c.busy
                            ? stringsOf(
                                context,
                              ).format('cloud.loading.invitations')
                            : c.retired
                            ? ''
                            : stringsOf(
                                context,
                              ).format('cloud.no.workspace.invitations'),
                        key: const ValueKey('cloud-invitations.empty'),
                      ),
                    )
                  : ListView.separated(
                      itemCount: c.invitations.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final value = c.invitations[index];
                        final inviter = value.inviterName ?? value.inviterEmail;
                        return Padding(
                          key: ValueKey('cloud-invitations.row.${value.id}'),
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                value.workspaceName ??
                                    stringsOf(
                                      context,
                                    ).format('cloud.untitled.workspace'),
                                style: Theme.of(context).textTheme.titleMedium,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                inviter == null
                                    ? stringsOf(context).format(
                                        'cloud.inviter.details.unavailable',
                                      )
                                    : '${stringsOf(context).format('cloud.invited.by')}: $inviter',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 12,
                                children: [
                                  Text(
                                    status(value),
                                    key: ValueKey(
                                      'cloud-invitations.status.${value.id}',
                                    ),
                                  ),
                                  if (value.status ==
                                      AppFlowyWorkspaceInvitationStatus.pending)
                                    TextButton(
                                      key: ValueKey(
                                        'cloud-invitations.accept.${value.id}',
                                      ),
                                      style: TextButton.styleFrom(
                                        minimumSize: const Size(80, 44),
                                      ),
                                      onPressed: c.canAccept(value)
                                          ? () => c.accept(value.id)
                                          : null,
                                      child: Text(
                                        stringsOf(
                                          context,
                                        ).format('cloud.accept.invitation'),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  key: const ValueKey('cloud-invitations.refresh'),
                  style: TextButton.styleFrom(minimumSize: const Size(80, 44)),
                  onPressed: c.busy || c.retired ? null : c.refresh,
                  icon: const Icon(Icons.refresh),
                  label: Text(
                    stringsOf(context).format('mobile.refresh.20ada9a3'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
