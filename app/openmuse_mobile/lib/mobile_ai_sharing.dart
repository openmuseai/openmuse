import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'mobile_build_locale.dart';

/// One choice for this account and service region, across all conversations.
final class MobileAiSharing {
  MobileAiSharing(this._store, String region, String subject, {this.onRevoke})
    : _key =
          'openmuse.mobile.ai-sharing.v1.${base64Url.encode(utf8.encode(jsonEncode([region, subject])))}';

  final SecureValueStore? _store;
  final String _key;
  final VoidCallback? onRevoke;
  bool _active = true, _busy = false;
  bool? _allowed;

  void invalidate() => _active = false;

  Future<bool?> _read() async {
    if (_store == null) return _allowed;
    final value = await _store.read(_key);
    return value == null ? null : value == 'allow';
  }

  Future<void> _save(bool allow) async {
    await _store?.write(_key, allow ? 'allow' : 'deny');
    _allowed = allow;
    if (_active && !allow) onRevoke?.call();
  }

  void _notify(BuildContext context, {bool error = false}) {
    if (!_active || !context.mounted) return;
    final s = stringsOf(context);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          error
              ? s.commonMobileSharingError()
              : s.commonMobileSharingDisabled(),
        ),
      ),
    );
  }

  Future<bool> request(
    BuildContext context,
    String recipient, {
    String? price,
    String buttonKey = 'ai-sharing-allow',
  }) async {
    if (!_active || _busy || recipient.trim().isEmpty) return false;
    _busy = true;
    try {
      final allowed = await _read();
      if (!_active || !context.mounted) return false;
      if (allowed != null) {
        if (!allowed) _notify(context);
        return allowed;
      }
      // Remember dismissal even if the process is killed while the dialog is open.
      await _store?.write(_key, 'deny');
      _allowed = false;
      if (!_active || !context.mounted) return false;
      final s = stringsOf(context);
      final accepted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: Text(s.commonMobileSharingTitle()),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(s.commonMobileSharingBody(recipient: recipient)),
              if (price != null) Text(price),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(s.commonAiSharingCancel()),
            ),
            FilledButton(
              key: ValueKey(buttonKey),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(s.commonMobileSharingAllow()),
            ),
          ],
        ),
      );
      if (accepted != true || !_active || !context.mounted) return false;
      await _save(true);
      return _active && context.mounted;
    } on Object {
      if (context.mounted) _notify(context, error: true);
      return false;
    } finally {
      _busy = false;
    }
  }

  Widget control() => FutureBuilder<bool?>(
    future: _read(),
    builder: (context, snapshot) {
      final s = stringsOf(context);
      var enabled = snapshot.data == true;
      return StatefulBuilder(
        builder: (context, refresh) => SwitchListTile(
          key: const ValueKey('ai-sharing-control'),
          title: Text(s.commonMobileSharingSetting()),
          subtitle: Text(
            snapshot.hasError
                ? s.commonMobileSharingError()
                : s.commonMobileSharingScope(),
          ),
          value: enabled,
          onChanged:
              snapshot.hasError ||
                  snapshot.connectionState != ConnectionState.done
              ? null
              : (value) async {
                  if (_busy || !_active) return;
                  _busy = true;
                  try {
                    await _save(value);
                    if (_active && context.mounted)
                      refresh(() => enabled = value);
                  } on Object {
                    if (context.mounted) _notify(context, error: true);
                  } finally {
                    _busy = false;
                  }
                },
        ),
      );
    },
  );
}
