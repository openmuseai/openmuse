import 'package:android_intent_plus/flag.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:platform/testing.dart';
import '../lib/src/android_application_return.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.fluttercommunity.plus/android_intent');
  const package = 'io.fixture.client.acceptance';
  // The Android namespace can differ from the installed application ID.
  const activity = 'io.fixture.host.EntryActivity';
  late List<MethodCall> calls;
  Map<String, Object?>? launcher;
  var failLaunch = false;

  void installedPackage(String value) => PackageInfo.setMockInitialValues(
    appName: 'Fixture client',
    packageName: value,
    version: '1.0.0',
    buildNumber: '1',
    buildSignature: '',
  );

  Future<void> returnToApplication() => TestNativePlatform(
    operatingSystem: 'android',
  ).run(AndroidApplicationReturn().call);

  setUp(() {
    calls = [];
    failLaunch = false;
    installedPackage(package);
    launcher = {
      'appName': 'Fixture client',
      'packageName': package,
      'activityName': activity,
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'getResolvedActivity') return launcher;
          if (call.method == 'launch') {
            final arguments = call.arguments as Map;
            if (arguments['package'] != package ||
                arguments['componentName'] != activity) {
              throw PlatformException(code: 'UNSCOPED_INTENT');
            }
            if (failLaunch) {
              throw PlatformException(code: 'ACTIVITY_NOT_FOUND');
            }
            return null;
          }
          throw MissingPluginException();
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'return pins the verified launcher rather than invoking a chooser',
    () async {
      await returnToApplication();
      expect(calls.map((call) => call.method), [
        'getResolvedActivity',
        'launch',
      ]);
      final query = calls.first.arguments as Map;
      final launch = calls.last.arguments as Map;
      expect(query['package'], package);
      expect(launch['package'], package);
      expect(launch['componentName'], activity);
      expect(
        launch['flags'],
        Flag.FLAG_ACTIVITY_CLEAR_TOP | Flag.FLAG_ACTIVITY_SINGLE_TOP,
      );
      expect(launch.containsKey('data'), isFalse);
      expect(launch.containsKey('arguments'), isFalse);
    },
  );

  test('missing launcher never launches an implicit intent', () async {
    launcher = null;
    await expectLater(returnToApplication(), throwsStateError);
    expect(calls.map((call) => call.method), ['getResolvedActivity']);
  });

  test('a resolved activity in another package is rejected', () async {
    launcher!['packageName'] = 'io.fixture.other';
    await expectLater(returnToApplication(), throwsStateError);
    expect(calls.map((call) => call.method), ['getResolvedActivity']);
  });

  test('a missing activity class never reaches launch', () async {
    launcher!['activityName'] = '';
    await expectLater(returnToApplication(), throwsStateError);
    expect(calls.map((call) => call.method), ['getResolvedActivity']);
  });

  test('missing application identity performs no platform operation', () async {
    installedPackage('');
    await expectLater(returnToApplication(), throwsStateError);
    expect(calls, isEmpty);
  });

  test(
    'a disabled launcher fails without retrying another application',
    () async {
      failLaunch = true;
      await expectLater(
        returnToApplication(),
        throwsA(isA<PlatformException>()),
      );
      expect(calls.map((call) => call.method), [
        'getResolvedActivity',
        'launch',
      ]);
    },
  );
}
