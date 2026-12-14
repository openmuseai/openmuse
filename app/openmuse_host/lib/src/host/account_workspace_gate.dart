import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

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
  final ValueListenable<bool> failed;
  final VoidCallback onRetry;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([ready, failed]),
    builder: (context, _) {
      final current = subject();
      if (current != null && ready.value == current) {
        return KeyedSubtree(key: ValueKey(current), child: child);
      }
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!failed.value) const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(failed.value ? '工作区暂时无法加载，请重试。' : '正在加载工作区…'),
            if (failed.value)
              TextButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      );
    },
  );
}
