import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_driver/flutter_driver.dart';
import 'package:integration_test/common.dart';

Future<void> main() async {
  final output = Directory(
    Platform.environment['OPENMUSE_PDF_EVIDENCE'] ??
        '../../target/pdf-edit/ios/evidence',
  );
  await output.create(recursive: true);
  final driver = await FlutterDriver.connect();
  final response = Response.fromJson(
    await driver.requestData(null, timeout: const Duration(minutes: 15)),
  );
  final report = Map<String, dynamic>.from(response.data ?? {});
  final screenshots = (report.remove('screenshots') as List?) ?? [];
  final inventory = <Map<String, Object>>[];
  for (final raw in screenshots) {
    final shot = raw as Map;
    final name = shot['screenshotName'] as String;
    if (!RegExp(r'^[a-z0-9-]+$').hasMatch(name)) {
      throw StateError('Invalid screenshot name');
    }
    final bytes = (shot['bytes'] as List).cast<int>();
    await File('${output.path}/$name.png').writeAsBytes(bytes, flush: true);
    inventory.add({'name': name, 'sha256': sha256.convert(bytes).toString()});
  }
  await File('${output.path}/result.json').writeAsString(
    const JsonEncoder.withIndent('  ').convert({
      'profile': 'openmuse-pdf-edit-driver-e2e/1',
      'passed': response.allTestsPassed,
      'failures': response.failureDetails?.map((e) => e.toString()).toList(),
      'report': report,
      'screenshots': inventory,
    }),
    flush: true,
  );
  await driver.close();
  if (!response.allTestsPassed) {
    stderr.writeln(response.formattedFailureDetails);
    exit(1);
  }
  stdout.writeln('Actual OpenMuse device editable PDF suite passed.');
}
