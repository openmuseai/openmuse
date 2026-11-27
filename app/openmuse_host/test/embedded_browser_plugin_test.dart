import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse_embedded_browser/muse_embedded_browser.dart';
import 'package:openmuse_host/src/host/embedded_browser_plugin.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test.browser');
  final calls = <MethodCall>[];
  late OpenMuseEmbeddedBrowserPlugin plugin;
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if(call.method == 'configure') return <String,Object?>{};
          calls.add(call);
          if (call.method == 'create') {
            return {'taskId': 'task-1', 'owner': 'agent'};
          }
          if (call.method == 'screenshot') {
            return {'mimeType': 'image/png', 'data': 'aW1hZ2U='};
          }
          if (call.method == 'click') {
            throw PlatformException(code: 'USER_CONTROL');
          }
          return <String, Object?>{};
        });
    plugin = OpenMuseEmbeddedBrowserPlugin(
      browser: EmbeddedBrowser(channel: channel),
    );
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
  test(
    'catalog forbids Agent resume and binds caller outside arguments',
    () async {
      expect(
        plugin.contributedTools.any((t) => t['name'] == 'browser_resume'),
        isFalse,
      );
      final created = await plugin.callContributedTool(
        'session-A',
        'browser_create',
        {},
      );
      expect((created['structuredContent'] as Map)['taskId'], 'task-1');
      expect((calls.single.arguments as Map)['caller'], 'session-A');
      final denied = await plugin.callContributedTool(
        'session-A',
        'browser_status',
        {'taskId': 'task-1', 'caller': 'session-B'},
      );
      expect(denied['isError'], true);
      expect(calls.length, 1);
      await plugin.disposeToolCaller('session-A');
      expect(calls.last.method, 'disposeCaller');
      expect(plugin.tasks, isEmpty);
    },
  );
  test(
    'screenshots become MCP images and ownership errors remain errors',
    () async {
      final image = await plugin.callContributedTool(
        'session-A',
        'browser_screenshot',
        {'taskId': 'task-1'},
      );
      expect((image['content'] as List).single, {
        'type': 'image',
        'mimeType': 'image/png',
        'data': base64Encode('image'.codeUnits),
      });
      final denied = await plugin.callContributedTool(
        'session-A',
        'browser_click',
        {'taskId': 'task-1', 'ref': 'old'},
      );
      expect(denied['isError'], true);
      expect(jsonEncode(denied), contains('USER_CONTROL'));
    },
  );
  test('invalid and over-budget input never enters native runtime', () async {
    for (final args in [
      {'taskId': 1},
      {'taskId': 'task-1', 'url': 'x' * 8193},
    ]) {
      final result = await plugin.callContributedTool(
        'a',
        'browser_navigate',
        args,
      );
      expect(result['isError'], true);
    }
    expect(calls, isEmpty);
  });
}
