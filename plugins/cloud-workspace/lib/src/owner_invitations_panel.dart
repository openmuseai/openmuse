import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'owner_invitations_controller.dart';
import 'workspace_access_controller.dart';

class OwnerInvitationsPanel extends StatefulWidget {
  const OwnerInvitationsPanel({super.key, required this.access});
  final WorkspaceAccessController access;
  @override
  State<OwnerInvitationsPanel> createState() => _OwnerInvitationsPanelState();
}

class _OwnerInvitationsPanelState extends State<OwnerInvitationsPanel> {
  late final OwnerInvitationsController c;
  final _filter = TextEditingController();
  @override
  void initState() {
    super.initState();
    c = OwnerInvitationsController(widget.access);
    unawaited(c.refresh());
  }

  @override
  void dispose() {
    c.dispose();
    _filter.dispose();
    super.dispose();
  }

  String role(AppFlowyWorkspaceRole? r) => switch (r) {
    AppFlowyWorkspaceRole.owner => stringsOf(context).format('cloud.owner'),
    AppFlowyWorkspaceRole.member => stringsOf(context).format('cloud.member'),
    AppFlowyWorkspaceRole.guest => stringsOf(context).format('cloud.guest'),
    null => stringsOf(context).format('cloud.unsupported.role'),
  };
  String status(AppFlowyWorkspaceInvitationStatus s) => switch (s) {
    AppFlowyWorkspaceInvitationStatus.pending => stringsOf(
      context,
    ).format('cloud.pending'),
    AppFlowyWorkspaceInvitationStatus.accepted => stringsOf(
      context,
    ).format('cloud.accepted'),
    AppFlowyWorkspaceInvitationStatus.rejected => stringsOf(
      context,
    ).format('cloud.ended'),
    AppFlowyWorkspaceInvitationStatus.unsupported => stringsOf(
      context,
    ).format('cloud.unsupported.status'),
  };
  Widget entry(AppFlowyOwnerWorkspaceInvitation row) => Padding(
    key: ValueKey('cloud-sent.row.${row.id}'),
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: LayoutBuilder(
      builder: (context, box) {
        final info = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(row.email, maxLines: 2, overflow: TextOverflow.ellipsis),
            Text(
              '${status(row.status)} · ${role(row.role)}',
              key: ValueKey('cloud-sent.status.${row.id}'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Text(
              row.memberRoleId == null
                  ? stringsOf(context).format('cloud.not.currently.a.member')
                  : '${stringsOf(context).format('cloud.current.membership')}: ${role(row.memberRole)}',
              key: ValueKey('cloud-sent.member.${row.id}'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Text(
              MaterialLocalizations.of(
                context,
              ).formatShortDate(row.createdAt.toLocal()),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        );
        final action = row.status == AppFlowyWorkspaceInvitationStatus.pending
            ? TextButton(
                key: ValueKey('cloud-sent.cancel.${row.id}'),
                style: TextButton.styleFrom(minimumSize: const Size(88, 44)),
                onPressed: c.canCancel(row) ? () => c.cancel(row) : null,
                child: Text(
                  stringsOf(context).format('cloud.withdraw.invitation'),
                ),
              )
            : null;
        if (box.maxWidth < 440)
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              info,
              if (action != null)
                Align(alignment: Alignment.centerRight, child: action),
            ],
          );
        return Row(
          children: [
            Expanded(child: info),
            if (action != null) action,
          ],
        );
      },
    ),
  );
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      if (c.unsupported) return const SizedBox.shrink();
      if (c.retired)
        return Text(
          stringsOf(
            context,
          ).format('cloud.invitation.management.ended.reopen.the.dialog'),
          key: const ValueKey('cloud-sent.retired'),
        );
      return Column(
        key: const ValueKey('cloud-sent.panel'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(),
          Text(
            stringsOf(context).format('cloud.sent.invitations'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Text(
            stringsOf(context).format(
              'cloud.withdrawal.ends.a.pending.invitation.manage.existing.membership.through.workspace',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('cloud-sent.filter'),
            controller: _filter,
            enabled: !c.busy,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(
              labelText: stringsOf(
                context,
              ).format('cloud.filter.invitations.by.email'),
            ),
            onSubmitted: (_) => c.refresh(filter: _filter.text),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              key: const ValueKey('cloud-sent.refresh'),
              style: TextButton.styleFrom(minimumSize: const Size(88, 44)),
              onPressed: c.busy ? null : () => c.refresh(filter: _filter.text),
              child: Text(stringsOf(context).format('cloud.find.invitations')),
            ),
          ),
          if (c.busy)
            const LinearProgressIndicator(key: ValueKey('cloud-sent.busy')),
          if (c.failure != null)
            Text(switch (c.failure) {
              'invalid_filter' => stringsOf(
                context,
              ).format('cloud.enter.a.valid.email.or.clear.it.to.read.all'),
              'unconfirmed' => stringsOf(context).format(
                'cloud.withdrawal.is.unconfirmed.read.its.current.state.before.acting.again',
              ),
              _ => stringsOf(
                context,
              ).format('cloud.sent.invitations.are.unavailable.retry.the.read'),
            }, key: const ValueKey('cloud-sent.failure')),
          if (c.notice != null)
            Text(switch (c.notice) {
              'cancelled' || 'ended' => stringsOf(
                context,
              ).format('cloud.this.invitation.has.ended'),
              'accepted' => stringsOf(context).format(
                'cloud.this.invitation.was.accepted.membership.was.not.removed',
              ),
              'changed' => stringsOf(context).format(
                'cloud.the.invitation.changed.read.its.current.state.before.acting',
              ),
              _ => stringsOf(
                context,
              ).format('cloud.this.invitation.cannot.be.managed'),
            }, key: const ValueKey('cloud-sent.notice')),
          if (!c.busy && c.items.isEmpty && c.failure == null)
            Text(
              stringsOf(context).format('cloud.no.sent.invitations'),
              key: const ValueKey('cloud-sent.empty'),
            ),
          for (final row in c.items) entry(row),
          if (c.cursor != null)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const ValueKey('cloud-sent.more'),
                style: TextButton.styleFrom(minimumSize: const Size(88, 44)),
                onPressed: c.canLoadMore ? c.loadMore : null,
                child: Text(
                  stringsOf(context).format('cloud.more.invitations'),
                ),
              ),
            ),
          if (c.items.length >= 500 && c.cursor != null)
            Text(
              stringsOf(
                context,
              ).format('cloud.filter.by.email.to.find.older.invitations'),
            ),
        ],
      );
    },
  );
}
