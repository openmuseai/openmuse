import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() async {
  final destination = Platform.environment['UX104_SMS_RESULT'];
  if (destination == null) throw StateError('Set UX104_SMS_RESULT.');
  await integrationDriver(
    timeout: const Duration(minutes: 16),
    writeResponseOnFailure: true,
    responseDataCallback: (data) async {
      await File(destination).writeAsString(
        jsonEncode({
          'milestones': data?['milestones'],
          'realLoginVerified': data?['realLoginVerified'] == true,
        }),
        flush: true,
      );
    },
  );
}
