import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'workspace_invite_code_join_controller.dart';

Future<void> showWorkspaceInviteCodeJoinDialog(
  BuildContext context, {
  required OpenMuseAuthenticationController authentication,
  required AppFlowyCloudWorkspaceService service,
  Future<void> Function()? onJoined,
}) => showDialog<void>(
  context: context,
  builder: (_) => WorkspaceInviteCodeJoinDialog(
    authentication: authentication,
    service: service,
    onJoined: onJoined,
  ),
);

class WorkspaceInviteCodeJoinDialog extends StatefulWidget {
  const WorkspaceInviteCodeJoinDialog({
    super.key,
    required this.authentication,
    required this.service,
    this.onJoined,
  });
  final OpenMuseAuthenticationController authentication;
  final AppFlowyCloudWorkspaceService service;
  final Future<void> Function()? onJoined;
  @override
  State<WorkspaceInviteCodeJoinDialog> createState() =>
      _WorkspaceInviteCodeJoinDialogState();
}

class _WorkspaceInviteCodeJoinDialogState
    extends State<WorkspaceInviteCodeJoinDialog> {
  final input = TextEditingController();
  late final c = WorkspaceInviteCodeJoinController(
    authentication: widget.authentication,
    service: widget.service,
    onJoined: widget.onJoined,
  );
  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
  }

  void _changed() {
    if (c.retired) input.clear();
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    c.dispose();
    input.dispose();
    super.dispose();
  }

  String role(AppFlowyWorkspaceRole role) => switch (role) {
    AppFlowyWorkspaceRole.owner => stringsOf(context).format('cloud.owner'),
    AppFlowyWorkspaceRole.member => stringsOf(context).format('cloud.member'),
    AppFlowyWorkspaceRole.guest => stringsOf(context).format('cloud.guest'),
  };
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final preview = c.preview;
      return Theme(
        data: Theme.of(context).copyWith(
          visualDensity: VisualDensity.standard,
          materialTapTargetSize: MaterialTapTargetSize.padded,
        ),
        child: Dialog(
          key: const ValueKey('cloud-code-join.dialog'),
          insetPadding: const EdgeInsets.all(16),
          child: SizedBox(
            width: 560,
            height: math.max(
              0,
              math.min(
                520,
                MediaQuery.sizeOf(context).height -
                    MediaQuery.viewInsetsOf(context).vertical -
                    32,
              ),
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
                          stringsOf(
                            context,
                          ).format('cloud.join.a.workspace.by.code'),
                          style: Theme.of(context).textTheme.titleLarge,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('cloud-code-join.close'),
                        tooltip: stringsOf(
                          context,
                        ).format('mobile.close.94058aa6'),
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                if (c.busy)
                  const LinearProgressIndicator(
                    key: ValueKey('cloud-code-join.busy'),
                  ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          key: const ValueKey('cloud-code-join.input'),
                          controller: input,
                          obscureText: true,
                          enableSuggestions: false,
                          autocorrect: false,
                          enabled: !c.retired && !c.busy,
                          maxLength: 16,
                          decoration: InputDecoration(
                            labelText: stringsOf(
                              context,
                            ).format('cloud.invitation.code'),
                          ),
                          onChanged: (_) => c.draftChanged(),
                          onSubmitted: c.retired || c.busy
                              ? null
                              : (s) => c.read(s),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            key: const ValueKey('cloud-code-join.preview'),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(88, 44),
                            ),
                            onPressed: c.retired || c.busy
                                ? null
                                : () => c.read(input.text),
                            child: Text(
                              stringsOf(
                                context,
                              ).format('cloud.preview.workspace'),
                            ),
                          ),
                        ),
                        if (c.failure != null)
                          Text(switch (c.failure) {
                            'account_changed' => stringsOf(
                              context,
                            ).format('cloud.account.changed.close.and.reopen'),
                            'unconfirmed' => stringsOf(context).format(
                              'cloud.joining.is.unconfirmed.review.the.workspace.before.trying.again',
                            ),
                            'catalog_unavailable' => stringsOf(context).format(
                              'cloud.membership.confirmed.close.and.refresh.the.directory',
                            ),
                            _ => stringsOf(context).format(
                              'cloud.code.unavailable.check.the.code.and.read.again',
                            ),
                          }, key: const ValueKey('cloud-code-join.failure')),
                        if (preview != null) ...[
                          Text(
                            preview.workspaceName,
                            key: const ValueKey('cloud-code-join.workspace'),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(
                            '${stringsOf(context).format('cloud.owner')}: ${preview.ownerName}',
                          ),
                          Text(
                            '${preview.memberCount} ${stringsOf(context).format('cloud.workspace.members')}',
                          ),
                          if (preview.isMember || c.joinedRole != null)
                            Text(
                              c.joinedRole == null
                                  ? stringsOf(context).format(
                                      'cloud.you.already.belong.to.this.workspace',
                                    )
                                  : '${stringsOf(context).format('cloud.joined.with.role')}: ${role(c.joinedRole!)}',
                              key: const ValueKey('cloud-code-join.joined'),
                            ),
                          if (!preview.isMember && c.joinedRole == null)
                            TextButton(
                              key: const ValueKey('cloud-code-join.accept'),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(88, 44),
                              ),
                              onPressed: c.canJoin(preview)
                                  ? () => c.join(preview)
                                  : null,
                              child: Text(
                                stringsOf(
                                  context,
                                ).format('cloud.join.workspace'),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
