import 'dart:async';
import 'package:flutter/widgets.dart';
import 'auth_models.dart';

/// A browser or provider may finish without delivering a callback. Only wait
/// for cancellation while our own activity is in the foreground. In particular
/// a permission sheet may briefly resume it before the provider actually opens.
final class AndroidAuthorizationReturn with WidgetsBindingObserver {
  final _abandoned = Completer<Never>();
  Timer? _timer;

  Future<T> wait<T>(Future<T> Function() launch) async {
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    try {
      if (binding.lifecycleState == AppLifecycleState.resumed) {
        // Some OEM launch blockers send no lifecycle event at all.
        _arm(const Duration(seconds: 10));
      }
      return await Future.any<T>([launch(), _abandoned.future]);
    } finally {
      _timer?.cancel();
      binding.removeObserver(this);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _timer?.cancel();
    if (state == AppLifecycleState.resumed) _arm(const Duration(seconds: 2));
  }

  void _arm(Duration delay) {
    _timer = Timer(delay, () {
      if (!_abandoned.isCompleted) {
        _abandoned.completeError(
          const AuthFailure(
            AuthFailureKind.canceled,
            'Authorization closed without a callback.',
          ),
        );
      }
    });
  }
}
