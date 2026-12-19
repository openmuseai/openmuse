part of '../openmuse_remote_agent.dart';

// Keep the ledger's integer representation intact, including on the web.
BigInt _micros(Object? value) {
  if (value is! String || !RegExp(r'^(0|[1-9][0-9]{0,18})$').hasMatch(value)) {
    throw const FormatException();
  }
  return BigInt.parse(value);
}

String _points(Object? value, {bool roundUp = false}) =>
    _formatPoints(_micros(value), roundUp: roundUp);

String _formatPoints(BigInt micro, {bool roundUp = false}) {
  final unit = BigInt.from(1000000);
  final points = (roundUp ? micro + unit - BigInt.one : micro) ~/ unit;
  return points.toString().replaceAllMapped(
    RegExp(r'\d(?=(\d{3})+$)'),
    (m) => '${m[0]},',
  );
}

final class _Balance {
  _Balance(Map<String, dynamic> v)
    : available = _points(v['available']),
      held = _points(v['reserved']),
      _expiry = v['nextExpiry'] == null
          ? null
          : (
              amount: _points(v['nextExpiry']['amount']),
              date: DateTime.parse(v['nextExpiry']['at'] as String).toLocal(),
            ),
      version = v['version'] as int;
  final String available, held;
  final ({String amount, DateTime date})? _expiry;
  ({String amount, DateTime date})? get expiry {
    final next = _expiry;
    if (next == null || next.amount == '0') return null;
    final until = next.date.difference(DateTime.now());
    return until > Duration.zero && until <= const Duration(days: 30)
        ? next
        : null;
  }

  final int version;
}

typedef _DailySpend = ({DateTime date, String amount});

class _Wallet extends ChangeNotifier {
  _Wallet(this.endpoint, this._client);
  final RemoteAgentEndpoint endpoint;
  final http.Client _client;
  static const _base = '/api/muse/model-platform/v1/wallet';
  _Balance? balance;
  bool loading = false, failed = false, historyFailed = false, fetching = false;
  bool showing = false;
  static const _daysPerPage = 3;
  final spends = <_DailySpend>[];
  final _totals = <DateTime, BigInt>{};
  final _seen = <String>{};
  final _cursors = <String>{};
  String? _cursor;
  bool _loaded = false;
  bool get hasMore => _cursor != null || _totals.length > spends.length;
  int _epoch = 0;
  bool _disposed = false;

  Future<Map<String, dynamic>> _get(
    String path, [
    Map<String, String>? query,
  ]) async {
    final stream = await endpoint._request(_client, 'GET', path, query: query);
    final response = await http.Response.fromStream(stream);
    if (response.statusCode != 200) throw _Failure(response.statusCode);
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  void _clearHistory() {
    _epoch++;
    spends.clear();
    _totals.clear();
    _seen.clear();
    _cursors.clear();
    _cursor = null;
    _loaded = false;
    fetching = false;
    historyFailed = false;
  }

  Future<void> refresh({bool manual = false}) async {
    if (loading || _disposed) return;
    loading = true;
    notifyListeners();
    try {
      final next = _Balance(
        await _get(_base).timeout(const Duration(seconds: 8)),
      );
      if (_disposed) return;
      if (manual ||
          balance?.version != next.version ||
          balance?.available != next.available) {
        _clearHistory();
      }
      failed = false;
      balance = next;
    } catch (_) {
      if (_disposed) return;
      _clearHistory();
      balance = null;
      failed = true;
    } finally {
      if (!_disposed) {
        loading = false;
        notifyListeners();
        if (showing && balance != null && !_loaded && !historyFailed) {
          unawaited(loadHistory());
        }
      }
    }
  }

  Future<void> loadHistory() async {
    if (fetching || _disposed || balance == null) return;
    final epoch = _epoch;
    historyFailed = false;
    fetching = true;
    notifyListeners();
    try {
      // The ledger cursor pins a descending snapshot. Read through the day
      // boundary before publishing totals, even when a day spans many pages.
      final target = spends.length + _daysPerPage;
      while (!_loaded || (_cursor != null && _totals.length <= target)) {
        final page = await _get('$_base/entries', {
          'kind': 'spend',
          'limit': '100',
          if (_cursor != null) 'cursor': _cursor!,
        }).timeout(const Duration(seconds: 8));
        if (_disposed || epoch != _epoch) return;
        final next = page['nextCursor'] as String?;
        if (next != null && (next.isEmpty || _cursors.contains(next))) {
          throw const FormatException();
        }
        final ids = <String>{};
        final additions = <DateTime, BigInt>{};
        for (final row in page['items'] as List) {
          if (row['kind'] != 'spend') continue;
          final id = row['id'] as String;
          if (_seen.contains(id) || !ids.add(id)) continue;
          final at = DateTime.parse(row['occurredAt'] as String).toUtc();
          final day = DateTime.utc(at.year, at.month, at.day);
          final amount = _micros(row['amount']);
          if (amount > BigInt.zero) {
            additions[day] = (additions[day] ?? BigInt.zero) + amount;
          }
        }
        if (next != null && ids.isEmpty) throw const FormatException();
        _seen.addAll(ids);
        additions.forEach((day, amount) {
          _totals[day] = (_totals[day] ?? BigInt.zero) + amount;
        });
        if (next != null) _cursors.add(next);
        _cursor = next;
        _loaded = true;
      }
      final days = _totals.keys.toList()..sort((a, b) => b.compareTo(a));
      spends
        ..clear()
        ..addAll(
          days
              .take(target)
              .map(
                (day) => (
                  date: day,
                  amount: _formatPoints(_totals[day]!, roundUp: true),
                ),
              ),
        );
    } catch (_) {
      if (!_disposed && epoch == _epoch) historyFailed = true;
    } finally {
      if (!_disposed && epoch == _epoch) {
        fetching = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _client.close();
    super.dispose();
  }
}
