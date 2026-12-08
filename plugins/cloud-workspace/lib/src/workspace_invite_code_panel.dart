import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'workspace_access_controller.dart';
import 'workspace_invite_code_controller.dart';

class WorkspaceInviteCodePanel extends StatefulWidget {
  const WorkspaceInviteCodePanel({super.key, required this.access});
  final WorkspaceAccessController access;
  @override
  State<WorkspaceInviteCodePanel> createState() =>
      _WorkspaceInviteCodePanelState();
}

class _WorkspaceInviteCodePanelState extends State<WorkspaceInviteCodePanel> {
  late final c = WorkspaceInviteCodeController(widget.access);
  int? hours = 168;
  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  Future<bool> confirm(bool disable) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            disable
                ? stringsOf(context).format('cloud.disable.invitation.code')
                : stringsOf(context).format('cloud.reset.invitation.code'),
          ),
          content: Text(
            stringsOf(context).format(
              'cloud.the.previous.code.will.stop.working.existing.members.keep.their',
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey('cloud-code.confirm-cancel'),
              style: TextButton.styleFrom(minimumSize: const Size(64, 44)),
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(stringsOf(context).format('mobile.cancel.cda6010b')),
            ),
            TextButton(
              key: const ValueKey('cloud-code.confirm'),
              style: TextButton.styleFrom(minimumSize: const Size(64, 44)),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                disable
                    ? stringsOf(context).format('cloud.disable')
                    : stringsOf(context).format('cloud.reset'),
              ),
            ),
          ],
        ),
      ) ??
      false;
  Future<void> copy(AppFlowyWorkspaceInviteCode value) async {
    if (!c.canCopy(value)) return;
    await Clipboard.setData(ClipboardData(text: value.code!));
    if (mounted && c.canCopy(value))
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            stringsOf(context).format('cloud.invitation.code.copied'),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final value = c.observation;
      return ExpansionTile(
        key: const ValueKey('cloud-code.panel'),
        tilePadding: EdgeInsets.zero,
        title: Text(
          stringsOf(context).format('cloud.join.with.an.invitation.code'),
        ),
        subtitle: Text(
          stringsOf(
            context,
          ).format('cloud.people.with.the.code.can.join.this.workspace'),
        ),
        onExpansionChanged: (open) {
          if (open && value == null && !c.retired) c.refresh();
        },
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (c.busy)
                const LinearProgressIndicator(key: ValueKey('cloud-code.busy')),
              if (c.retired)
                Text(
                  stringsOf(
                    context,
                  ).format('cloud.this.session.ended.reopen.the.dialog'),
                  key: const ValueKey('cloud-code.retired'),
                ),
              if (c.failure != null || c.unknown)
                Text(
                  c.unknown
                      ? stringsOf(context).format(
                          'cloud.the.result.is.unconfirmed.read.the.current.code.before.any',
                        )
                      : stringsOf(context).format(
                          'cloud.the.invitation.code.is.unavailable.read.again.to.review',
                        ),
                  key: const ValueKey('cloud-code.failure'),
                ),
              Text(
                c.unknown && !c.fresh
                    ? stringsOf(
                        context,
                      ).format('cloud.current.code.state.is.unconfirmed')
                    : value == null
                    ? stringsOf(
                        context,
                      ).format('cloud.no.invitation.code.loaded')
                    : value.code == null
                    ? stringsOf(
                        context,
                      ).format('cloud.no.invitation.code.exists')
                    : stringsOf(context).format(
                        'cloud.code.read.its.validity.is.checked.when.joining',
                      ),
                key: const ValueKey('cloud-code.state'),
              ),
              if (c.notice != null)
                Text(
                  c.notice == 'disabled'
                      ? stringsOf(context).format(
                          'cloud.code.disabled.existing.members.were.kept',
                        )
                      : stringsOf(context).format(
                          'cloud.code.generated.the.previous.code.no.longer.works',
                        ),
                  key: const ValueKey('cloud-code.notice'),
                ),
              Text(
                stringsOf(
                  context,
                ).format('cloud.validity.for.the.next.generated.code'),
                key: const ValueKey('cloud-code.validity-label'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              DropdownButton<int>(
                key: const ValueKey('cloud-code.validity'),
                value: hours,
                hint: Text(stringsOf(context).format('cloud.no.expiry')),
                isExpanded: true,
                items: [
                  for (final item in <(int?, String)>[
                    (24, stringsOf(context).format('cloud.1.day')),
                    (168, stringsOf(context).format('cloud.7.days')),
                    (720, stringsOf(context).format('cloud.30.days')),
                    (null, stringsOf(context).format('cloud.no.expiry')),
                  ])
                    DropdownMenuItem<int>(value: item.$1, child: Text(item.$2)),
                ],
                onChanged: c.retired || c.busy
                    ? null
                    : (v) => setState(() => hours = v),
              ),
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    key: const ValueKey('cloud-code.refresh'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(64, 44),
                    ),
                    onPressed: c.retired || c.busy ? null : c.refresh,
                    child: Text(stringsOf(context).format('cloud.read')),
                  ),
                  TextButton(
                    key: const ValueKey('cloud-code.copy'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(64, 44),
                    ),
                    onPressed: value != null && c.canCopy(value)
                        ? () => copy(value)
                        : null,
                    child: Text(stringsOf(context).format('cloud.copy.code')),
                  ),
                  TextButton(
                    key: const ValueKey('cloud-code.generate'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(64, 44),
                    ),
                    onPressed: value != null && c.canWrite(value)
                        ? () async {
                            if (!c.canWrite(value)) return;
                            final requested = hours;
                            if (value.code == null || await confirm(false))
                              await c.generate(value, requested);
                          }
                        : null,
                    child: Text(
                      value?.code == null
                          ? stringsOf(context).format('cloud.generate')
                          : stringsOf(context).format('cloud.reset'),
                    ),
                  ),
                  if (value?.code != null)
                    TextButton(
                      key: const ValueKey('cloud-code.disable'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(64, 44),
                      ),
                      onPressed: value != null && c.canWrite(value)
                          ? () async {
                              if (!c.canWrite(value)) return;
                              if (await confirm(true)) await c.disable(value);
                            }
                          : null,
                      child: Text(stringsOf(context).format('cloud.disable')),
                    ),
                ],
              ),
              Text(
                stringsOf(context).format(
                  'cloud.disabling.a.code.keeps.existing.members.removing.a.member.does',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ],
      );
    },
  );
}
