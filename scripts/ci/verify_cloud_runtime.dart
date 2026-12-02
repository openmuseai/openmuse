import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final root = File.fromUri(Platform.script).parent.parent.parent.path;
  final steps = <(String, List<String>, String)>[
    (
      'node',
      [
        '--test',
        'test/gateway-tasks.test.mjs',
        'test/provider.test.mjs',
        'test/task-store.test.mjs',
        'test/web-client.test.mjs',
      ],
      'app/openmuse_linux/headless',
    ),
    (
      'flutter',
      ['analyze', '--no-pub', 'lib/openmuse_remote_agent.dart'],
      'packages/openmuse_remote_agent',
    ),
    (
      'flutter',
      ['test', '--no-pub', 'test/idle_recovery_test.dart'],
      'packages/openmuse_remote_agent',
    ),
    (
      'flutter',
      ['analyze', '--no-pub', 'lib/src/theme.dart'],
      'packages/openmuse_host_shell',
    ),
    (
      'flutter',
      [
        'analyze',
        '--no-pub',
        'lib/main.dart',
        'lib/workbuddy/workbuddy_shell.dart',
      ],
      'app/openmuse_mobile',
    ),
    (
      'flutter',
      ['analyze', '--no-pub', 'lib/workbench/web_session_page.dart'],
      'app/openmuse_web',
    ),
    (
      'flutter',
      [
        'test',
        '--no-pub',
        'test/mobile_app_test.dart',
        'test/workbuddy_controller_test.dart',
        'test/workbuddy_shell_test.dart',
        'test/unified_agent_shell_test.dart',
      ],
      'app/openmuse_mobile',
    ),
    (
      'flutter',
      [
        'test',
        '--no-pub',
        'test/responsive_workbench_test.dart',
        'test/web_deployment_test.dart',
      ],
      'app/openmuse_web',
    ),
    (
      'flutter',
      ['test', '--no-pub'],
      'packages/muse_dsh_conversation_protocol',
    ),
    ('flutter', ['test', '--no-pub'], 'packages/muse_dsh_conversation_flutter'),
    (
      'flutter',
      [
        'test',
        '--no-pub',
        '--platform',
        'chrome',
        'test/native_conversation_browser_test.dart',
        'test/browser_paired_client_test_web.dart',
        'test/web_session_page_test_web.dart',
      ],
      'app/openmuse_web',
    ),
  ];
  for (final step in steps) {
    final result = await Process.run(
      step.$1,
      step.$2,
      workingDirectory: '$root/${step.$3}',
      environment: {'CARGO_NET_OFFLINE': 'true'},
    );
    stdout.write(result.stdout);
    stderr.write(result.stderr);
    print(
      jsonEncode({
        'command': [step.$1, ...step.$2],
        'directory': step.$3,
        'exitCode': result.exitCode,
        'realExecution': true,
      }),
    );
    if (result.exitCode != 0) exit(result.exitCode);
  }
  print(
    jsonEncode({
      'scope': 'cloud-runtime-1.0.4-source-contract-widget-checks',
      'passed': true,
      'realExecution': true,
      'physicalDeviceCertified': false,
      'productionDeploymentCertified': false,
    }),
  );
}
