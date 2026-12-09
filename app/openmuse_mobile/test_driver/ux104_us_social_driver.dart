import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() async {
  final destination = Platform.environment['UX104_SOCIAL_RESULT'];
  if (destination == null) throw StateError('Set UX104_SOCIAL_RESULT.');
  await integrationDriver(
    timeout: const Duration(minutes: 17),
    responseDataCallback: (data) async {
      await File(destination).writeAsString(
        jsonEncode({
          'provider': data?['provider'],
          'phase': data?['phase'],
          'milestones': data?['milestones'],
          'realLoginVerified': data?['realLoginVerified'] == true,
        }),
        flush: true,
      );
    },
  );
}
