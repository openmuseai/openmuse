import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Returns only to this application's resolved launcher, without forwarding
/// authorization data or allowing an implicit application chooser.
final class AndroidApplicationReturn {
  static AndroidIntent _intent(String package, String? component) =>
      AndroidIntent(
        action: 'android.intent.action.MAIN',
        category: 'android.intent.category.LAUNCHER',
        package: package,
        componentName: component,
        flags: [Flag.FLAG_ACTIVITY_CLEAR_TOP, Flag.FLAG_ACTIVITY_SINGLE_TOP],
      );

  Future<void> call() async {
    final package = (await PackageInfo.fromPlatform()).packageName;
    if (package.isEmpty) throw StateError('Application identity unavailable');
    final launcher = await _intent(package, null).getResolvedActivity();
    if (launcher == null ||
        launcher.packageName != package ||
        launcher.activityName.isEmpty) {
      throw StateError('Application launcher unavailable');
    }
    // launch() can discard an unresolvable package. Pinning its verified
    // component prevents that fallback from selecting a different application.
    await _intent(package, launcher.activityName).launch();
  }
}
