import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_file_viewer_flutter/openmuse_file_viewer_flutter.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.macOS]) {
    testWidgets('$platform keeps both thumbs in the viewport and draggable', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: EdgeInsets.only(
                bottom: platform == TargetPlatform.android ? 16 : 0,
              ),
              viewPadding: EdgeInsets.only(
                bottom: platform == TargetPlatform.android ? 16 : 0,
              ),
              systemGestureInsets: EdgeInsets.only(
                bottom: platform == TargetPlatform.android ? 24 : 0,
              ),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: OpenMuseCodeBody(
              contents: List.generate(
                300,
                (i) => '// line $i ${'long source ' * 30}',
              ).join('\n'),
              language: 'dart',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Tree-sitter'), findsNothing);
      final vertical = find.byKey(
        const ValueKey('file-viewer-vertical-scrollbar'),
      );
      final horizontal = find.byKey(
        const ValueKey('file-viewer-horizontal-scrollbar'),
      );
      final v = tester.widget<Scrollbar>(vertical).controller!;
      final h = tester.widget<Scrollbar>(horizontal).controller!;
      final bounds = tester.getRect(vertical);
      expect(bounds.width, 800);
      expect(
        bounds.bottom,
        600,
        reason: 'code keeps the full viewport without a bottom blank strip',
      );
      expect(tester.getRect(horizontal), bounds);
      final kind = platform == TargetPlatform.android
          ? PointerDeviceKind.touch
          : PointerDeviceKind.mouse;
      final vg = await tester.startGesture(
        Offset(bounds.right - 3, bounds.top + 20),
        kind: kind,
      );
      await vg.moveBy(const Offset(0, 170));
      await vg.up();
      await tester.pumpAndSettle();
      expect(
        v.offset,
        greaterThan(0),
        reason: 'vertical thumb must remain reachable outside the wide source',
      );
      final hg = await tester.startGesture(
        Offset(
          bounds.left + 20,
          bounds.bottom - (platform == TargetPlatform.android ? 16 : 0) - 3,
        ),
        kind: kind,
      );
      await hg.moveBy(const Offset(170, 0));
      await hg.up();
      await tester.pumpAndSettle();
      expect(h.offset, greaterThan(0));
      if (platform == TargetPlatform.android) {
        h.jumpTo(0);
        await tester.pump();
        final previousVerticalOffset = v.offset;
        await tester.dragFrom(bounds.center, const Offset(-170, 0));
        await tester.pumpAndSettle();
        expect(
          h.offset,
          greaterThan(0),
          reason: 'a horizontal swipe in the code body pans long lines',
        );
        expect(v.offset, closeTo(previousVerticalOffset, 0.01));
      }
      expect(tester.takeException(), isNull);
    });
  }
}
