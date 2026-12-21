import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

Future<GoTrueSignInPolicy> mobileSignInPolicy(RuntimeConfig config) async {
  final catalog =
      jsonDecode(await rootBundle.loadString('assets/mobile_sign_in.json'))
          as Map<String, dynamic>;
  final region = (config.json['scope'] as Map)['dataRegion'];
  final names = catalog[region == 'cn' ? 'cn' : 'overseas'] as List;
  return GoTrueSignInPolicy.mobile(
    config,
    installed: {
      for (final name in names.whereType<String>())
        for (final method in OpenMuseSignInMethod.values)
          if (method.name == name) method,
    },
  );
}
