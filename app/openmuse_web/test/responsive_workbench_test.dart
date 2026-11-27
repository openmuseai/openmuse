import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_web/workbench/responsive_workbench.dart';
import 'package:openmuse_workbench_layout/openmuse_workbench_layout.dart';

void main() {
  testWidgets(
    'narrow pane switching retains drafts and the saved split layout',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 420);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final layout = WorkbenchLayoutController(createDefaultWorkbenchLayout());
      final initial = layout.snapshot;
      final mounted = <String, int>{}, disposed = <String, int>{};
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResponsiveWebWorkbench(
              controller: layout,
              paneBuilder: (_, id, binding) => _Probe(id, mounted, disposed),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      await t.enterText(find.byType(TextField), 'Retained local draft');
      expect(mounted.values, everyElement(1));
      expect(mounted.length, 3);
      expect(t.takeException(), isNull);
      await t.tap(find.byType(DropdownButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('工作区').last);
      await t.pumpAndSettle();
      expect(layout.snapshot.focusedPaneId, 'workspace');
      expect(find.text('Retained local draft'), findsNothing);
      expect(disposed, isEmpty);
      await t.tap(find.byType(DropdownButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('助手').last);
      await t.pumpAndSettle();
      expect(find.text('Retained local draft'), findsOneWidget);
      final beforeResize = layout.snapshot.encode();
      t.view.physicalSize = const Size(1200, 800);
      await t.pumpAndSettle();
      expect(find.byType(DropdownButton<String>), findsNothing);
      expect(find.byType(TextField), findsNWidgets(3));
      expect(find.text('Retained local draft'), findsOneWidget);
      expect(layout.snapshot.encode(), beforeResize);
      expect(layout.snapshot.root, initial.root);
      expect(layout.snapshot.bindings, initial.bindings);
      expect(mounted.values, everyElement(1));
      expect(disposed, isEmpty);
      t.view.physicalSize = const Size(430, 900);
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Retained local draft'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      expect(disposed.length, 3);
      expect(disposed.values, everyElement(1));
      layout.dispose();
    },
  );
}

class _Probe extends StatefulWidget {
  const _Probe(this.id, this.mounted, this.disposed);
  final String id;
  final Map<String, int> mounted, disposed;
  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  final draft = TextEditingController();
  @override
  void initState() {
    super.initState();
    widget.mounted.update(widget.id, (n) => n + 1, ifAbsent: () => 1);
  }

  @override
  void dispose() {
    widget.disposed.update(widget.id, (n) => n + 1, ifAbsent: () => 1);
    draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(controller: draft);
}
