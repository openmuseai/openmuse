import 'dart:collection';
import 'dart:convert';
import 'package:flutter/foundation.dart';

/// Content-free monotonic timings shared by optional host plugins.
/// Never pass identities, paths, URLs, tokens, or exception messages as stages.
final class StartupTrace {
  StartupTrace() : id = (++_sequence).toString(), _clock = Stopwatch()..start();
  static int _sequence = 0;
  static final _processClock = Stopwatch()..start();
  static final _recent = Queue<Map<String, Object>>();
  static List<Map<String, Object>> get recent => List.unmodifiable(_recent);
  final String id;
  final Stopwatch _clock;

  void mark(String stage, {bool ok = true}) {
    if (!RegExp(r'^[a-z][a-z0-9_.]{0,79}$').hasMatch(stage)) {
      throw ArgumentError('Invalid startup stage');
    }
    final event = Map<String, Object>.unmodifiable({
      'flow': id,
      'stage': stage,
      'elapsedMs': _clock.elapsedMilliseconds,
      'processElapsedMs': _processClock.elapsedMilliseconds,
      'ok': ok,
    });
    _recent.add(event);
    while (_recent.length > 256) {
      _recent.removeFirst();
    }
    debugPrint('OMSTART ${jsonEncode(event)}');
  }

  Future<T> measure<T>(String stage, Future<T> Function() action) async {
    mark('$stage.begin');
    try {
      final result = await action();
      mark('$stage.end');
      return result;
    } catch (_) {
      mark('$stage.end', ok: false);
      rethrow;
    }
  }
}
