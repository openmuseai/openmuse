import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MaxLengthEnforcement;
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'document_creation_controller.dart';

Future<AppFlowyDocumentPage?> showDocumentCreationDialog(
  BuildContext context,
  DocumentCreationController controller, {
  bool allowOpen = true,
}) => showDialog<AppFlowyDocumentPage>(
  context: context,
  barrierDismissible: false,
  builder: (_) =>
      _DocumentCreationDialog(controller: controller, allowOpen: allowOpen),
);

class _DocumentCreationDialog extends StatefulWidget {
  const _DocumentCreationDialog({
    required this.controller,
    required this.allowOpen,
  });
  final DocumentCreationController controller;
  final bool allowOpen;
  @override
  State<_DocumentCreationDialog> createState() =>
      _DocumentCreationDialogState();
}

class _DocumentCreationDialogState extends State<_DocumentCreationDialog> {
  DocumentCreationController get c => widget.controller;
  late final input = TextEditingController(text: c.name);
  @override
  void initState() {
    super.initState();
    unawaited(c.load());
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    final page = await c.submit();
    if (mounted && c.active && page != null) Navigator.pop(context, page);
  }

  Future<void> finishReview(AppFlowyDocumentCreation before) async {
    await c.finishReview(before);
    if (mounted && c.pending == null) input.clear();
  }

  String failure(String code) => switch (code) {
    'readonly' => stringsOf(context).format(
      'cloud.your.current.role.cannot.create.documents.in.this.workspace',
    ),
    'changed' => stringsOf(
      context,
    ).format('cloud.the.location.or.source.changed.refresh.and.select.again'),
    'name' => stringsOf(
      context,
    ).format('cloud.shorten.the.name.or.remove.line.breaks.c8475eff'),
    'review' => stringsOf(
      context,
    ).format('cloud.check.the.previous.creation.result.first'),
    _ => stringsOf(
      context,
    ).format('cloud.locations.unavailable.retry.to.refresh'),
  };

  Widget pendingView(AppFlowyDocumentCreation p) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        p.name,
        key: const ValueKey('cloud-document.pending-name'),
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const SizedBox(height: 8),
      Text(
        [
          p.parent.breadcrumb,
          p.parent.name,
        ].where((s) => s.isNotEmpty).join(' / '),
      ),
      const SizedBox(height: 16),
      Text(
        p.busy
            ? stringsOf(
                context,
              ).format('cloud.creating.and.checking.the.document.location')
            : p.status == AppFlowyDocumentCreationStatus.ready
            ? stringsOf(
                context,
              ).format('cloud.the.document.is.in.the.catalog.and.can.be.opened')
            : p.page != null
            ? stringsOf(context).format(
                'cloud.the.document.exists.but.its.name.or.location.changed.please',
              )
            : p.serverReturnedId
            ? stringsOf(context).format(
                'cloud.creation.returned.successfully.check.the.catalog.to.confirm.the.result',
              )
            : stringsOf(context).format(
                'cloud.the.result.is.unconfirmed.your.name.and.location.are.retained',
              ),
        key: const ValueKey('cloud-document.outcome'),
      ),
    ],
  );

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
            key: const ValueKey('cloud-document.dialog'),
            title: Text(stringsOf(context).format('cloud.new.cloud.document')),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: c.retired
                    ? Text(
                        stringsOf(context).format(
                          'cloud.account.or.source.changed.close.and.reopen.the.workspace',
                        ),
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (c.busy)
                            const LinearProgressIndicator(
                              key: ValueKey('cloud-document.busy'),
                            ),
                          if (c.failure != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Text(failure(c.failure!)),
                            ),
                          if (p != null)
                            pendingView(p)
                          else ...[
                            TextField(
                              key: const ValueKey('cloud-document.name'),
                              controller: input,
                              enabled: !c.busy,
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
                                        'cloud-document.name-counter',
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
                            ),
                            const SizedBox(height: 12),
                            if (c.parents.isEmpty && !c.busy)
                              Text(
                                stringsOf(context).format(
                                  'cloud.no.creation.locations.available',
                                ),
                              )
                            else if (c.parents.isNotEmpty)
                              DropdownButtonFormField<String>(
                                key: const ValueKey('cloud-document.parent'),
                                initialValue: c.parentId,
                                isExpanded: true,
                                decoration: InputDecoration(
                                  labelText: stringsOf(
                                    context,
                                  ).format('cloud.location'),
                                ),
                                items: [
                                  for (final parent in c.parents)
                                    DropdownMenuItem(
                                      key: ValueKey(
                                        'cloud-document.parent.${parent.viewId}',
                                      ),
                                      value: parent.viewId,
                                      child: Text(
                                        [parent.breadcrumb, parent.name]
                                            .where((v) => v.isNotEmpty)
                                            .join(' / '),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                                onChanged: c.busy ? null : c.selectParent,
                              ),
                          ],
                        ],
                      ),
              ),
            ),
            actions: [
              if (!c.retired && p == null)
                TextButton(
                  key: const ValueKey('cloud-document.refresh'),
                  onPressed: c.busy ? null : c.load,
                  child: Text(
                    stringsOf(context).format('cloud.refresh.locations'),
                  ),
                ),
              if (!c.retired &&
                  p != null &&
                  (p.status == AppFlowyDocumentCreationStatus.unconfirmed ||
                      (!widget.allowOpen &&
                          p.status ==
                              AppFlowyDocumentCreationStatus.ready))) ...[
                TextButton(
                  key: const ValueKey('cloud-document.review-finish'),
                  onPressed: c.busy ? null : () => finishReview(p),
                  child: Text(
                    stringsOf(
                      context,
                    ).format('cloud.i.reviewed.the.result.finish.handling'),
                  ),
                ),
                FilledButton(
                  key: const ValueKey('cloud-document.check'),
                  onPressed: c.busy ? null : () => c.check(p),
                  child: Text(stringsOf(context).format('cloud.check.result')),
                ),
              ],
              if (!c.retired &&
                  widget.allowOpen &&
                  p?.status == AppFlowyDocumentCreationStatus.ready)
                FilledButton(
                  key: const ValueKey('cloud-document.open'),
                  onPressed: c.busy
                      ? null
                      : () {
                          final page = c.readyPage(p!);
                          if (page != null) Navigator.pop(context, page);
                        },
                  child: Text(stringsOf(context).format('cloud.open.document')),
                ),
              TextButton(
                key: const ValueKey('cloud-document.close'),
                onPressed: c.busy && !c.retired
                    ? null
                    : () => Navigator.pop(context),
                child: Text(
                  (p == null
                      ? stringsOf(context).format('mobile.cancel.cda6010b')
                      : stringsOf(context).format('mobile.close.94058aa6')),
                ),
              ),
              if (!c.retired && p == null)
                FilledButton(
                  key: const ValueKey('cloud-document.create'),
                  onPressed: c.canSubmit ? submit : null,
                  child: Text(
                    stringsOf(context).format('cloud.create.and.open'),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
