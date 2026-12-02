import 'dart:io';

Future<void> main() async {
  final root = File.fromUri(Platform.script).parent.parent.parent.path;
  final result = await Process.run('node', [
    'scripts/ci/verify_real_desktop_switch.mjs',
  ], workingDirectory: root);
  stdout.write(result.stdout);
  stderr.write(result.stderr);
  exitCode = result.exitCode;
}
