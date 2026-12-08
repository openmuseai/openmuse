import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MaxLengthEnforcement;
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'page_rename_controller.dart';

Future<AppFlowyWorkspacePage?> showPageRenameDialog(
  BuildContext context,
  PageRenameController controller,
) => showDialog<AppFlowyWorkspacePage>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _PageRenameDialog(controller),
);

class _PageRenameDialog extends StatefulWidget {
  const _PageRenameDialog(this.controller);
  final PageRenameController controller;
  @override
  State<_PageRenameDialog> createState() => _PageRenameDialogState();
}

class _PageRenameDialogState extends State<_PageRenameDialog> {
  PageRenameController get c => widget.controller;
  late final input = TextEditingController(text: c.name)
    ..selection = TextSelection(baseOffset: 0, extentOffset: c.name.length);
  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    unawaited(c.load());
  }

  void _changed() {
    if (input.text != c.name)
      input.value = TextEditingValue(
        text: c.name,
        selection: c.target != null && c.pending == null
            ? TextSelection(baseOffset: 0, extentOffset: c.name.length)
            : TextSelection.collapsed(offset: c.name.length),
      );
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    input.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    final page = await c.submit();
    if (mounted && c.active && page != null) {
      final before = c.pending;
      if (before != null) c.finishConfirmed(before);
      Navigator.pop(context, page);
    }
  }

  String error(String code) => switch (code) {
    'readonly' => stringsOf(
      context,
    ).format('cloud.your.workspace.role.cannot.rename.documents'),
    'changed' => stringsOf(
      context,
    ).format('cloud.the.page.or.source.changed.refresh.and.review.it'),
    'name' => stringsOf(
      context,
    ).format('cloud.shorten.the.name.or.remove.line.breaks'),
    'review' => stringsOf(
      context,
    ).format('cloud.review.the.previous.rename.first'),
    _ => stringsOf(
      context,
    ).format('cloud.the.current.name.is.unavailable.retry.to.refresh'),
  };
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      final p = c.pending;
      return Theme(
        data: Theme.of(context).copyWith(
          visualDensity: VisualDensity.standard,
          materialTapTargetSize: MaterialTapTargetSize.padded,
        ),
        child: PopScope(
          canPop: !c.busy || c.retired,
          child: AlertDialog(
            key: const ValueKey('cloud-rename.dialog'),
            title: Text(stringsOf(context).format('cloud.rename.document')),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: c.retired
                    ? Text(
                        stringsOf(context).format(
                          'cloud.account.or.source.changed.close.and.reopen',
                        ),
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (c.busy)
                            const LinearProgressIndicator(
                              key: ValueKey('cloud-rename.busy'),
                            ),
                          if (c.failure.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Text(error(c.failure)),
                            ),
                          if (p == null)
                            TextField(
                              key: const ValueKey('cloud-rename.name'),
                              controller: input,
                              enabled: !c.busy && c.target != null,
                              maxLength: 512,
                              maxLengthEnforcement: MaxLengthEnforcement.none,
                              buildCounter:
                                  (
                                    context, {
                                    required currentLength,
                                    required isFocused,
                                    maxLength,
                                  }) {
                                    final count = input.text.runes.length;
                                    return Text(
                                      '$count/512',
                                      key: const ValueKey(
                                        'cloud-rename.name-counter',
                                      ),
                                      style: count > 512
                                          ? TextStyle(
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.error,
                                            )
                                          : null,
                                    );
                                  },
                              textInputAction: TextInputAction.done,
                              decoration: InputDecoration(
                                labelText: stringsOf(
                                  context,
                                ).format('cloud.document.name'),
                              ),
                              onChanged: c.setName,
                              onSubmitted: (_) {
                                if (c.canSubmit) unawaited(submit());
                              },
                            )
                          else ...[
                            Text(
                              stringsOf(context).format('cloud.submitted.name'),
                            ),
                            Text(
                              p.name,
                              key: const ValueKey('cloud-rename.submitted'),
                            ),
                            const SizedBox(height: 12),
                            if (p.observed != null) ...[
                              Text(
                                stringsOf(
                                  context,
                                ).format('cloud.current.catalog.name'),
                              ),
                              Text(
                                p.observed!.name,
                                key: const ValueKey('cloud-rename.observed'),
                              ),
                              const SizedBox(height: 12),
                            ],
                            Text(
                              p.busy
                                  ? stringsOf(context).format(
                                      'cloud.renaming.and.checking.the.catalog',
                                    )
                                  : p.status == AppFlowyPageRenameStatus.ready
                                  ? stringsOf(context).format(
                                      'cloud.the.name.is.confirmed.in.the.original.catalog',
                                    )
                                  : stringsOf(context).format(
                                      'cloud.the.requested.name.is.not.confirmed.check.the.result.the',
                                    ),
                              key: const ValueKey('cloud-rename.outcome'),
                            ),
                          ],
                        ],
                      ),
              ),
            ),
            actions: [
              if (!c.retired && p == null)
                TextButton(
                  key: const ValueKey('cloud-rename.refresh'),
                  onPressed: c.busy ? null : c.load,
                  child: Text(
                    stringsOf(context).format('cloud.refresh.current.name'),
                  ),
                ),
              if (!c.retired &&
                  p?.status == AppFlowyPageRenameStatus.unconfirmed) ...[
                TextButton(
                  key: const ValueKey('cloud-rename.review-finish'),
                  onPressed: c.busy ? null : () => c.finishReview(p!),
                  child: Text(
                    stringsOf(
                      context,
                    ).format('cloud.i.reviewed.the.result.finish.handling'),
                  ),
                ),
                FilledButton(
                  key: const ValueKey('cloud-rename.check'),
                  onPressed: c.busy ? null : () => c.check(p!),
                  child: Text(stringsOf(context).format('cloud.check.result')),
                ),
              ],
              TextButton(
                key: const ValueKey('cloud-rename.close'),
                onPressed: c.busy && !c.retired
                    ? null
                    : () {
                        if (p != null && !c.retired) c.finishConfirmed(p);
                        Navigator.pop(
                          context,
                          p?.status == AppFlowyPageRenameStatus.ready
                              ? p?.observed
                              : null,
                        );
                      },
                child: Text(
                  (p == null
                      ? stringsOf(context).format('mobile.cancel.cda6010b')
                      : stringsOf(context).format('mobile.close.94058aa6')),
                ),
              ),
              if (!c.retired && p == null)
                FilledButton(
                  key: const ValueKey('cloud-rename.submit'),
                  onPressed: c.canSubmit ? submit : null,
                  child: Text(stringsOf(context).format('cloud.save.name')),
                ),
            ],
          ),
        ),
      );
    },
  );
}
