import 'dart:io';
import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() async {
  await integrationDriver(onScreenshot: (String name, List<int> bytes, [Map<String, Object?>? args]) async {
    if (!RegExp(r'^[a-z0-9-]+$').hasMatch(name) || bytes.length < 8 || bytes[0] != 137 || bytes[1] != 80) return false;
    final output = Directory(Platform.environment['PDF_WEB_EVIDENCE'] ?? '../../target/pdf104/e2e/web');
    await output.create(recursive: true);
    await File('${output.path}/$name.png').writeAsBytes(bytes, flush: true);
    return true;
  });
}
