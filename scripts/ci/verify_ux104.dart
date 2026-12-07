import 'dart:convert';
import 'dart:io';

/// Local UX contract verification. This does not validate live identity
/// providers, SMS delivery, physical devices, final packages, or store approval.
Future<void> main() async {
  final root = Directory.current.absolute.path;
  final git = await Process.run('git', ['branch', '--show-current']);
  final branch = git.stdout.toString().trim();
  if (git.exitCode != 0 ||
      branch.isEmpty ||
      ['main', 'master', 'trunk'].contains(branch)) {
    stderr.writeln('UX104 verification requires a development branch.');
    exitCode = 2;
    return;
  }
  final head = (await Process.run('git', [
    'rev-parse',
    'HEAD',
  ])).stdout.toString().trim();
  final flutter = _flutter();
  final evidence = Directory(
    '$root/.muse/requirements/625e25145ffa70981c50ab54e665016b/evidence',
  )..createSync(recursive: true);
  final checks = <Map<String, Object?>>[];
  final commands = <(String, String, List<String>)>[
    ('auth-analyze', 'plugins/auth-gotrue', ['analyze', '--no-pub', 'lib']),
    ('auth-tests', 'plugins/auth-gotrue', ['test', '--no-pub']),
    (
      'sdk-analyze',
      'packages/openmuse_plugin_sdk',
      ['analyze', '--no-pub', 'lib/src/authentication.dart'],
    ),
    ('sdk-tests', 'packages/openmuse_plugin_sdk', ['test', '--no-pub']),
    (
      'runtime-analyze',
      'packages/openmuse_i18n',
      [
        'analyze',
        '--no-pub',
        'lib/src/client_runtime.dart',
        'lib/src/region_bootstrap.dart',
        'lib/src/service_connections_page.dart',
      ],
    ),
    ('runtime-tests', 'packages/openmuse_i18n', ['test', '--no-pub']),
    (
      'mobile-analyze',
      'app/openmuse_mobile',
      [
        'analyze',
        '--no-pub',
        'lib/workbuddy/workbuddy_composer.dart',
        'lib/workbuddy/workbuddy_model_picker.dart',
        'lib/workbuddy/workbuddy_workspace_picker.dart',
        'lib/workbuddy/workbuddy_shell.dart',
        'lib/workbuddy/workbuddy_controller.dart',
        'lib/mobile_plugins/mobile_my_page.dart',
        'integration_test/ux104_cn_login_live_test.dart',
        'test_driver/ux104_cn_login_driver.dart',
      ],
    ),
    (
      'mobile-tests',
      'app/openmuse_mobile',
      [
        'test',
        '--no-pub',
        'test/workbuddy_controller_test.dart',
        'test/ux104_views_test.dart',
        'test/workbuddy_shell_test.dart',
        'test/mobile_my_page_account_deletion_test.dart',
      ],
    ),
    (
      'host-consumer',
      'app/openmuse_host',
      ['analyze', '--no-pub', '--no-fatal-infos', 'lib/main.dart'],
    ),
    (
      'web-consumer',
      'app/openmuse_web',
      ['analyze', '--no-pub', 'lib/main.dart', 'lib/auth'],
    ),
    (
      'browser-auth-tests',
      'app/openmuse_web',
      [
        'test',
        '--no-pub',
        '--platform',
        'chrome',
        'test/browser_auth_test_web.dart',
      ],
    ),
  ];
  for (final (id, directory, args) in commands) {
    final timer = Stopwatch()..start();
    final result = await Process.run(
      flutter,
      args,
      workingDirectory: '$root/$directory',
    ).timeout(const Duration(minutes: 3));
    final log = '${result.stdout}\n${result.stderr}';
    await File('${evidence.path}/$id.log').writeAsString(log);
    checks.add({
      'id': id,
      'directory': directory,
      'command': [flutter, ...args],
      'exitCode': result.exitCode,
      'elapsedMs': timer.elapsedMilliseconds,
    });
    stdout.writeln('$id: exit ${result.exitCode}');
    if (result.exitCode != 0) {
      stderr.writeln(
        log.length > 12000 ? log.substring(log.length - 12000) : log,
      );
    }
  }
  final smsTimer = Stopwatch()..start();
  final sms = await Process.run(
    'npm',
    ['test'],
    workingDirectory: '$root/plugins/auth-gotrue/server/aliyun-sms-hook',
  ).timeout(const Duration(minutes: 1));
  await File(
    '${evidence.path}/sms-hook-tests.log',
  ).writeAsString('${sms.stdout}\n${sms.stderr}');
  checks.add({
    'id': 'sms-hook-tests',
    'command': ['npm', 'test'],
    'exitCode': sms.exitCode,
    'elapsedMs': smsTimer.elapsedMilliseconds,
  });
  stdout.writeln('sms-hook-tests: exit ${sms.exitCode}');
  final diff = await Process.run('git', ['diff', '--check']);
  checks.add({
    'id': 'diff-check',
    'command': ['git', 'diff', '--check'],
    'exitCode': diff.exitCode,
  });
  final passed = checks.every((check) => check['exitCode'] == 0);
  final record = {
    'schema': 'openmuse.ux104-local-validation/1',
    'at': DateTime.now().toUtc().toIso8601String(),
    'branch': branch,
    'baseHead': head,
    'scope':
        'Shared login, opt-in capabilities, PKCE/SMS contracts and cancellation, real Chrome popup boundaries, country UI, consent denial, composer, model groups, workspace projection, configuration UI and Host/Web static compatibility. Tests use fixtures; not live-service or device acceptance.',
    'checks': checks,
    'passed': passed,
    'notExecuted': [
      'WeChat/Google/Apple live callbacks',
      '+86 SMS delivery',
      'Physical-device UX acceptance',
      'Signed release package and store approval',
    ],
  };
  await File(
    '${evidence.path}/local-validation.json',
  ).writeAsString(const JsonEncoder.withIndent('  ').convert(record));
  stdout.writeln(
    'UX104 local scope: ${passed ? 'PASS' : 'FAIL'}; live-provider and release gates remain separate.',
  );
  if (!passed) exitCode = 1;
}

String _flutter() {
  final configured = Platform.environment['FLUTTER_ROOT'];
  if (configured != null && File('$configured/bin/flutter').existsSync()) {
    return '$configured/bin/flutter';
  }
  var directory = File(Platform.resolvedExecutable).parent;
  while (directory.parent.path != directory.path) {
    final executable = File('${directory.path}/bin/flutter');
    if (executable.existsSync()) return executable.path;
    directory = directory.parent;
  }
  throw StateError('Run with the Flutter SDK Dart or set FLUTTER_ROOT.');
}
