import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart' show stringsOf;

/// Keep the previous account hidden until the new storage is ready.
final class AccountWorkspaceGate extends StatelessWidget {
  const AccountWorkspaceGate({
    super.key,
    required this.ready,
    required this.subject,
    required this.failed,
    required this.onRetry,
    required this.child,
  });
  final ValueListenable<String?> ready;
  final String? Function() subject;
  final ValueListenable<String?>? failed;
  final VoidCallback? onRetry;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([ready, failed]),
    builder: (context, _) {
      final current = subject();
      if (current != null && ready.value == current) {
        return KeyedSubtree(key: ValueKey(current), child: child);
      }
      if (current == null || failed?.value != current || onRetry == null) {
        return const Center(child: CircularProgressIndicator());
      }
      final strings = stringsOf(context);
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(strings.shellWorkspacesFailed()),
            ),
            const SizedBox(height: 16),
            TextButton(
              key: ValueKey(current),
              autofocus: true,
              onPressed: () {
                // A queued activation can arrive after retry or account switch.
                if (subject() == current &&
                    failed?.value == current &&
                    ready.value != current) {
                  onRetry!();
                }
              },
              child: Text(strings.commonRetry()),
            ),
          ],
        ),
      );
    },
  );
}
