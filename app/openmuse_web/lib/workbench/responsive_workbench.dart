import 'package:flutter/material.dart';
import 'package:openmuse_workbench_layout/openmuse_workbench_layout.dart';

/// Projects the saved workspace into one pane on narrow screens. Resizing does
/// not rewrite the split layout or retire the other panes' live resources.
final class ResponsiveWebWorkbench extends StatelessWidget {
  const ResponsiveWebWorkbench({
    super.key,
    required this.controller,
    required this.paneBuilder,
    this.hiddenPaneIds = const {},
    this.overlayMenuBuilder,
    this.onSizeChanged,
  });

  final WorkbenchLayoutController controller;
  final WorkbenchPaneBuilder paneBuilder;
  final Set<String> hiddenPaneIds;
  final WorkbenchPaneMenuBuilder? overlayMenuBuilder;
  final ValueChanged<Size>? onSizeChanged;

  String _label(SurfaceBinding? binding) {
    final ref = binding?.surfaceRef;
    if (ref == 'host.workspaceExplorer') return '工作区';
    if (ref == 'plugin.panel:dsh.agent') return '助手';
    if (ref?.startsWith('host.editorGroup:') == true) return '文档';
    return '其他窗格';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final snapshot = controller.snapshot;
        final available = snapshot.paneIds.difference(hiddenPaneIds).toList();
        final compact = constraints.maxWidth < 700 && available.isNotEmpty;
        final focused = snapshot.focusedPaneId;
        final selected = available.contains(focused)
            ? focused
            : available.firstOrNull;
        final labels = <String, String>{};
        final occurrences = <String, int>{};
        for (final id in available) {
          final base = _label(snapshot.bindingFor(id));
          final count = occurrences.update(
            base,
            (n) => n + 1,
            ifAbsent: () => 1,
          );
          final repeated =
              available
                  .where((other) => _label(snapshot.bindingFor(other)) == base)
                  .length >
              1;
          labels[id] = repeated ? '$base $count' : base;
        }
        return Column(
          children: [
            if (compact)
              Material(
                key: const ValueKey('web.workbench.pane-selector'),
                child: SizedBox(
                  height: 52,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: selected,
                        isExpanded: true,
                        hint: const Text('切换窗格'),
                        items: [
                          for (final id in available)
                            DropdownMenuItem(
                              value: id,
                              child: Text(
                                labels[id]!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (id) {
                          if (id != null) controller.focus(id);
                        },
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              key: const ValueKey('web.workbench.canvas-slot'),
              child: WorkbenchCanvas(
                controller: controller,
                hiddenPaneIds: compact
                    ? {
                        ...snapshot.paneIds.where((id) => id != selected),
                        ...hiddenPaneIds,
                      }
                    : hiddenPaneIds,
                retainedInstanceRefs: compact
                    ? {
                        for (final binding in snapshot.bindings.values)
                          binding.instanceRef,
                      }
                    : const {},
                onSizeChanged: onSizeChanged,
                paneBuilder: paneBuilder,
                overlayMenuBuilder: overlayMenuBuilder,
              ),
            ),
          ],
        );
      },
    ),
  );
}
