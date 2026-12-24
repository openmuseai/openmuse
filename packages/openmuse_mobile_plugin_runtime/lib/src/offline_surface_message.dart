import 'dart:io';

import 'package:a2ui_core/a2ui_core.dart' as a2ui;
import 'package:genui/genui.dart';

/// A local preview must not fetch remote JSON Schema references. GenUI
/// validates asynchronously in the caller's zone, using its embedded catalog.
/// Only dispatch is scoped here. Plugin capabilities keep their own clients.
void dispatchOffline(SurfaceController surface, a2ui.A2uiMessage message) {
  HttpOverrides.runZoned(
    () => surface.handleMessage(message),
    createHttpClient: (_) => throw const SocketException(
      'Remote schemas are unavailable to local UI validation',
    ),
  );
}
