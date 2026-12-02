library;

import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_resource_notes/openmuse_resource_notes.dart';

List<OpenMusePlugin> createOpenMuseClientPlugins() => [
  OpenMuseResourceNotesPlugin(),
];
