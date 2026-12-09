import 'package:openmuse_host/main.dart' as host;
import 'package:openmuse_native_office/openmuse_native_office.dart';

/// Entry point for a distribution that explicitly supplies the native sources.
Future<void> main() => host.launchOpenMuseHost(
  pluginAssemblies: [NativeOfficeAssembly.new],
);
