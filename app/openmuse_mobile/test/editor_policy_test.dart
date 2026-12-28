import 'package:openmuse_mobile/main.dart' show MobileEditorPolicy;
import 'package:openmuse_i18n/openmuse_i18n.dart' show mcpAppPresentation;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:openmuse_appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_smart_document/openmuse_smart_document.dart';

class _MemoryStore implements DocumentStore {
  Map<String, dynamic>? snapshot;
  @override
  Future<Map<String, dynamic>?> read() async => snapshot;
  @override
  Future<void> write(Map<String, dynamic> value) async {
    snapshot = value;
  }
}

Widget _app(SmartDocumentController c, {Locale locale = const Locale('zh')}) =>
    MaterialApp(
      locale: locale,
      localizationsDelegates: [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        AppFlowyEditorLocalizations.delegate,
      ],
      supportedLocales: AppFlowyEditorLocalizations.delegate.supportedLocales,
      home: Scaffold(
        body: SmartDocumentView(controller: c, title: '移动文档'),
      ),
    );
void main() {
  testWidgets(
    'switch document and slides tools together without closing the editor',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final c = (await tester.runAsync(
        () => SmartDocumentController.open(
          core: NativeDocumentCore(),
          store: _MemoryStore(),
          objectId: '041c01d0-831a-408a-b8fa-190d40dd9e74',
        ),
      ))!;
      final app = _app(c);
      Future<void> setEnabled(bool value) async {
        await tester.pumpWidget(MobileEditorPolicy(enabled: value, child: app));
        await tester.pumpAndSettle();
        final p = mcpAppPresentation(
          tester.element(find.byType(SmartDocumentView)),
        );
        final ext = p['openmuse'] as Map?;
        expect(
          ext?['settings']['features']['io.openmuse.genoffice-pptx.agent.enabled'],
          value ? isNull : isFalse,
        );
      }

      await setEnabled(false);
      expect(find.text('聊文档'), findsNothing);
      await setEnabled(true);
      await tester.tap(find.text('聊文档'));
      await tester.pumpAndSettle();
      final composer = find.byKey(
        const ValueKey('smart-document.mobile.agent-input'),
      );
      expect(composer, findsOneWidget);
      await setEnabled(false);
      expect(composer, findsNothing);
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.auto_awesome), findsNothing);
      expect(find.text('完成'), findsOneWidget);
      await setEnabled(true);
      expect(find.byIcon(Icons.auto_awesome), findsOneWidget);
      expect(find.text('完成'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(c.close);
    },
  );
}
