import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_composer.dart';
import 'package:openmuse_mobile/workbuddy/workbuddy_model_picker.dart';

void main() {
  testWidgets(
    'composer animates focus, retains draft, collapses on an outside tap without discarding drafts',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final text = TextEditingController();
      final focus = FocusNode();
      addTearDown(() {
        text.dispose();
        focus.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: composer(text, focus),
            ),
          ),
        ),
      );
      final frame = find.byKey(const ValueKey('wb-composer-frame'));
      expect(tester.getSize(frame), const Size(366, 54));
      expect(
        find.byKey(const ValueKey('wb-model')).hitTestable(),
        findsNothing,
      );
      focus.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getSize(frame).height, greaterThan(54));
      expect(tester.getSize(frame).height, lessThan(89));
      await tester.pumpAndSettle();
      expect(tester.getSize(frame), const Size(366, 89));
      expect(
        find.byKey(const ValueKey('wb-model')).hitTestable(),
        findsOneWidget,
      );
      await tester.enterText(find.byKey(const ValueKey('wb-composer')), '保留草稿');
      final model = find.byKey(const ValueKey('wb-model'));
      expect(
        find.descendant(of: model, matching: find.byType(Icon)),
        findsNothing,
      );
      await tester.tap(model);
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      await tester.tapAt(const Offset(45, 100));
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isFalse);
      expect(tester.getSize(frame).height, 54);
      expect(text.text, '保留草稿');
      await tester.tap(find.byKey(const ValueKey('wb-composer')));
      await tester.pumpAndSettle();
      expect(text.text, '保留草稿');
      expect(tester.getSize(frame).height, 89);
      await tester.enterText(
        find.byKey(const ValueKey('wb-composer')),
        '第一行\n第二行',
      );
      await tester.tapAt(const Offset(35, 80));
      await tester.pumpAndSettle();
      expect(text.text, '第一行\n第二行');
      text.clear();
      await tester.pumpAndSettle();
      expect(tester.getSize(frame).height, 54);
      expect(
        find.byKey(const ValueKey('wb-model')).hitTestable(),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'attachments expand without focus; reduced motion and large text fit',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final text = TextEditingController();
      final focus = FocusNode();
      addTearDown(() {
        text.dispose();
        focus.dispose();
      });
      Widget app(bool attachments) => MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 568),
            disableAnimations: true,
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: composer(text, focus, attachments: attachments),
            ),
          ),
        ),
      );
      await tester.pumpWidget(app(false));
      await tester.pumpWidget(app(true));
      await tester.pump();
      expect(
        tester.getSize(find.byKey(const ValueKey('wb-composer-frame'))).height,
        133,
      );
      expect(focus.hasFocus, isFalse);
      expect(
        find.byKey(const ValueKey('wb-send')).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'model panel groups in original order and returns exact provider identity',
    (tester) async {
      const models = [
        DshNativeModelOption(
          provider: 'deepseek',
          providerName: 'DeepSeek',
          id: 'v4',
          name: 'DeepSeek-V4-Pro',
          efforts: [],
        ),
        DshNativeModelOption(
          provider: 'opencode-c',
          providerName: 'opencode-c',
          id: 'v4',
          name: 'deepseek-v4-pro',
          efforts: [],
        ),
        DshNativeModelOption(
          provider: 'opencode-c',
          providerName: 'opencode-c',
          id: 'flash',
          name: 'deepseek-flash',
          efforts: [],
        ),
      ];
      DshNativeModelOption? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                child: const Text('open'),
                onPressed: () async {
                  picked = await showDialog<DshNativeModelOption>(
                    context: context,
                    builder: (_) => const WorkBuddyModelPicker(
                      models: models,
                      provider: 'opencode-c',
                      model: 'v4',
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final first = tester
          .getTopLeft(find.byKey(const ValueKey('wb-model-provider-deepseek')))
          .dy;
      final second = tester
          .getTopLeft(
            find.byKey(const ValueKey('wb-model-provider-opencode-c')),
          )
          .dy;
      expect(first, lessThan(second));
      expect(find.byIcon(Icons.check), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('wb-model-search')),
        'OPENCODE-C',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('wb-model-deepseek-v4')), findsNothing);
      expect(
        find.byKey(const ValueKey('wb-model-opencode-c-flash')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('wb-model-search')),
        'absent',
      );
      await tester.pump();
      expect(find.byType(ListTile), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('wb-model-search')), '');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('wb-model-opencode-c-v4')));
      await tester.pumpAndSettle();
      expect(identical(picked, models[1]), isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}

WorkBuddyComposer composer(
  TextEditingController text,
  FocusNode focus, {
  bool attachments = false,
}) => WorkBuddyComposer(
  controller: text,
  focus: focus,
  voiceMode: false,
  holding: false,
  hasAttachments: attachments,
  running: false,
  enabled: true,
  modelLabel: 'deepseek-v4.1-flash · high',
  onSubmit: () {},
  onInputModeToggle: () {},
  onVoiceDown: () {},
  onVoiceUp: () {},
  onVoiceMove: (_) {},
  onModel: () {},
  onAttachment: () {},
  onCancel: () async {},
);
