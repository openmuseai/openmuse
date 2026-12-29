import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'client_runtime.dart';
import 'controller.dart';

/// Host policy can restrict a plugin feature without modifying signed settings.
final class McpDisabledFeatures extends InheritedWidget {
  const McpDisabledFeatures({
    super.key,
    required this.keys,
    required super.child,
  });
  final Set<String> keys;
  @override
  bool updateShouldNotify(McpDisabledFeatures oldWidget) =>
      keys != oldWidget.keys;
}

/// Public presentation data only. No service addresses, tokens, user identity,
/// documents, or signing roots are sent into the sandboxed MCP Apps View.
Map<String, Object?> mcpAppPresentation(BuildContext context) {
  final disabled =
      context.dependOnInheritedWidgetOfExactType<McpDisabledFeatures>()?.keys ??
      const <String>{};
  final runtime = OpenMuseRuntimeHost.maybeOf(context);
  final config = RuntimeConfigScope.maybeOf(context);
  final locale =
      OpenMuseLocaleScope.maybeOf(context)?.tag ??
      Localizations.maybeLocaleOf(context)?.toLanguageTag();
  if (runtime != null && locale != null) {
    unawaited(
      runtime.preparePluginMessages(locale).catchError((Object _) {
        /* Keep the View's bundled/last verified language. */
      }),
    );
  }
  final settings = config?.json['settings'] as Map?;
  return {
    'locale': ?locale,
    'theme': Theme.of(context).brightness.name,
    if (config != null || disabled.isNotEmpty)
      'openmuse': {
        'schemaVersion': 1,
        if (config != null) 'releaseId': config.releaseId,
        'settings': {
          ...?settings,
          if (disabled.isNotEmpty)
            'features': {
              ...?settings?['features'] as Map?,
              for (final key in disabled) key: false,
            },
        },
        'localeCatalog':
            (config?.json['localization'] as Map?)?['localeCatalog'] ??
            const [],
        'languagePacks': [
          if (runtime != null)
            for (final resource
                in (runtime.client.current.json['resources'] as List? ??
                    const []))
              if (resource['kind'] == 'pluginMessages' &&
                  runtime.client.resources.containsKey(resource['id']))
                jsonDecode(
                  utf8.decode(runtime.client.resources[resource['id']]!),
                ),
        ],
      },
  };
}
