import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_file_viewer_flutter/openmuse_file_viewer_flutter.dart';

void main() {
  testWidgets(
    'code definition starts at the target with enlarged system text',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.28)),
            child: Scaffold(
              body: OpenMuseCodeBody(
                contents: List.generate(
                  180,
                  (i) => '// line ${i + 1}',
                ).join('\n'),
                language: 'dart',
                initialLine: 101,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byKey(const ValueKey('file-viewer-code-lines'));
      final target = find.byKey(const ValueKey('file-viewer-code-line-101'));
      expect(target, findsOneWidget);
      expect(
        tester.getTopLeft(target).dy,
        closeTo(tester.getTopLeft(list).dy, .01),
      );
      expect(
        find.byKey(const ValueKey('file-viewer-code-line-80')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('owner-supplied line opens visibly in the read-only viewer', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 220,
            child: OpenMuseTextBody(
              contents: List.generate(
                120,
                (i) => 'source line ${i + 1}',
              ).join('\n'),
              initialLine: 100,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('source line 100'), findsOneWidget);
    expect(find.text('source line 1'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
