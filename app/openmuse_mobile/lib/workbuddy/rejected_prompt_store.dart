import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';

/// The same workspace/task IDs can exist in more than one account or region.
final class SecureRejectedPromptStore implements RejectedPromptStore {
  SecureRejectedPromptStore(this.storage, Uri origin, String subject)
    : _scope = [origin.toString(), subject];

  final SecureValueStore storage;
  final List<String> _scope;

  String _key(String workspace, String task) {
    final scope = jsonEncode([..._scope, workspace, task]);
    return 'openmuse.mobile.unsent.${sha256.convert(utf8.encode(scope))}';
  }

  @override
  Future<RejectedPrompt?> read(String workspace, String task) async {
    final raw = await storage.read(_key(workspace, task));
    if (raw == null) return null;
    final data = jsonDecode(raw);
    if (data case {'text': final String text, 'cursor': final int cursor}) {
      if (text.trim().isNotEmpty && cursor >= 0) {
        return (text: text, cursor: cursor);
      }
    }
    return null;
  }

  @override
  Future<void> write(String workspace, String task, RejectedPrompt? prompt) {
    final key = _key(workspace, task);
    if (prompt == null) return storage.delete(key);
    return storage.write(
      key,
      jsonEncode({'text': prompt.text, 'cursor': prompt.cursor}),
    );
  }
}
