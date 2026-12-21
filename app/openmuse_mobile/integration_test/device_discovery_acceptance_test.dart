import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:openmuse_mobile/main.dart' as mobile;
import 'package:path_provider/path_provider.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Guest desktop discovery and sign-in boundaries', (tester) async {
    final folder = await Directory(
      '${(await getApplicationDocumentsDirectory()).path}/OpenMuseDeviceCheck',
    ).create(recursive: true);
    Future<void> record(String v) => File(
      '${folder.path}/status.txt',
    ).writeAsString('$v\n', mode: FileMode.append);
    await record('begin');
    Future<void> settle([int count = 9]) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> shot(String name) async {
      await settle();
      final bytes = await binding.takeScreenshot(name);
      await File('${folder.path}/$name.png').writeAsBytes(bytes);
      await record(name);
    }

    Finder byKey(String key) => find.byKey(ValueKey(key));
    Future<bool> exists(String key) async {
      for (var i = 0; i < 60; i++) {
        if (byKey(key).hitTestable().evaluate().isNotEmpty) return true;
        await tester.pump(const Duration(milliseconds: 200));
      }
      await record('missing $key');
      return false;
    }

    Future<void> tap(String key) async {
      expect(await exists(key), isTrue, reason: key);
      await tester.tap(byKey(key).hitTestable().first);
      await settle(4);
    }

    try {
      await mobile.main();
      if (!await exists('auth.anonymous')) {
        await record('login screen unavailable');
        fail('Need signed-out QA app');
      }
      await shot('01-login');
      await tap('auth.service-country');
      await shot('02-country');
      await tester.tapAt(const Offset(100, 160));
      await settle();
      if (byKey('auth.start-phone').evaluate().isNotEmpty) {
        await tap('auth.start-phone');
        await shot('03-phone');
        await tap('auth.back-welcome');
      }
      await tap('auth.start-email');
      await shot('04-email');
      await tap('auth.back-welcome');
      await tap('auth.anonymous');
      expect(await exists('wb-menu'), isTrue);
      await shot('05-home');
      await tap('wb-menu');
      await shot('06-drawer');
      await tap('wb-drawer-device');
      await shot('07-devices');
      await tap('wb-show-pair-guide');
      await shot('08-guide');
      await tap('wb-retry-desktop');
      await shot('09-retry');
      await tap('wb-device-chooser-close');
      await tap('wb-device-workspace');
      await shot('10-settings');
      await tap('wb-pick-device');
      await shot('11-devices');
      await tap('wb-device-chooser-close');
      await record('complete');
    } catch (e) {
      await record('failed ${e.runtimeType}');
      rethrow;
    }
  });
}
