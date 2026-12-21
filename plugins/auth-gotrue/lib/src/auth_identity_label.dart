import 'package:flutter/widgets.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

/// Display-only fallback; never used as an account identity or contact claim.
String authIdentityDisplayLabel(
  BuildContext context,
  OpenMuseAuthenticatedIdentity identity,
) {
  final name = identity.displayName?.trim();
  if (name != null && name.isNotEmpty) return name;
  final contact = identity.contactLabel;
  if (contact != null) return contact;
  final strings = stringsOf(context);
  final key = switch (identity.provider) {
    'wechat' => 'auth.wechatUserFallback',
    'douyin' => 'auth.douyinUserFallback',
    _ => null,
  };
  if (key == null) return strings.format('auth.signedInAccount');
  final subject = identity.subject.replaceAll(RegExp('[^a-zA-Z0-9]'), '');
  if (subject.isEmpty) return strings.format('auth.signedInAccount');
  return strings.format(key, {
    'id': subject.substring(0, subject.length < 8 ? subject.length : 8),
  });
}
