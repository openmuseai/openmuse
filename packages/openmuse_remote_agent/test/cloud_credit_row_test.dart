import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';

http.Response snapshot(String amount, {Object? expiry}) => http.Response(
  jsonEncode({
    'available': amount,
    'reserved': '0',
    'nextExpiry': expiry,
    'version': 1,
  }),
  200,
);

Widget view(MockClient client, {bool active = true, String account = 'one'}) =>
    MaterialApp(
      home: Scaffold(
        body: Material(
          child: CloudCreditRow(
            key: ValueKey(account),
            active: active,
            endpoint: RemoteAgentEndpoint(
              Uri.https('example.test'),
              ({bool forceRefresh = false}) async => 'test',
            ),
            createClient: () => client,
          ),
        ),
      ),
    );

Future<void> close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pumpAndSettle();
}

void main() {
  for (final (value, label) in [
    ('0', '0'),
    ('400', '0'),
    ('999999', '0'),
    ('1000000', '1'),
    ('174973200', '174'),
    ('175672000', '175'),
    ('1234567890123', '1,234,567'),
  ]) {
    testWidgets('shows whole credits for $value', (t) async {
      var calls = 0;
      final client = MockClient((r) async {
        calls++;
        expect(r.method, 'GET');
        expect(r.url.path, '/api/muse/model-platform/v1/wallet');
        return snapshot(value);
      });
      await t.pumpWidget(view(client, active: false));
      await t.pump();
      expect(calls, 0);
      await t.pumpWidget(view(client));
      await t.pumpAndSettle();
      expect(find.textContaining(label), findsOneWidget);
      expect(find.textContaining('<1'), findsNothing);
      await t.pump(const Duration(seconds: 16));
      expect(calls, 2);
      await t.pumpWidget(view(client, active: false));
      await t.pump(const Duration(seconds: 18));
      expect(calls, 2);
      await close(t);
    });
  }
  for (final code in [401, 403, 500, 0]) {
    testWidgets('failure $code shows only the placeholder and recovers', (
      t,
    ) async {
      var ok = false;
      final client = MockClient(
        (r) async => ok
            ? snapshot('42000000')
            : code == 0
            ? snapshot('bad')
            : http.Response('error', code),
      );
      await t.pumpWidget(view(client));
      await t.pumpAndSettle();
      expect(find.text('--'), findsOneWidget);
      expect(find.textContaining('error'), findsNothing);
      ok = true;
      await t.tap(find.text('--'));
      await t.pumpAndSettle();
      expect(find.textContaining('42'), findsOneWidget);
      await close(t);
    });
  }
  testWidgets('an old account cannot overwrite the replacement', (t) async {
    final answer = Completer<http.Response>();
    await t.pumpWidget(view(MockClient((_) => answer.future)));
    await t.pump();
    await t.pumpWidget(
      view(MockClient((_) async => snapshot('11000000')), account: 'two'),
    );
    answer.complete(snapshot('99000000'));
    await t.pumpAndSettle();
    expect(find.textContaining('11'), findsOneWidget);
    expect(find.textContaining('99'), findsNothing);
    await close(t);
  });
  testWidgets(
    'history failure keeps balance, permanent credits do not show expiry',
    (t) async {
      var pages = 0;
      await t.pumpWidget(
        view(
          MockClient((r) async {
            if (r.url.path.endsWith('entries')) {
              pages++;
              expect(r.url.queryParameters['kind'], 'spend');
              return pages == 1
                  ? http.Response('', 503)
                  : http.Response(
                      jsonEncode({
                        'items': [
                          {
                            'kind': 'spend',
                            'amount': '3000000',
                            'id': 'txn',
                            'occurredAt': '2026-01-01T00:00:00Z',
                          },
                          {
                            'kind': 'spend',
                            'amount': '227600',
                            'id': 'old',
                            'occurredAt': '2026-01-01T00:00:00Z',
                          },
                        ],
                      }),
                      200,
                    );
            }
            return snapshot(
              '41000000',
              expiry: {'at': '9999-01-01T00:00:00Z', 'amount': '41000000'},
            );
          }),
        ),
      );
      await t.pumpAndSettle();
      expect(pages, 0);
      await t.tap(find.textContaining('41'));
      await t.pumpAndSettle();
      expect(find.text('--'), findsOneWidget);
      expect(find.textContaining('41'), findsWidgets);
      expect(find.textContaining('9999'), findsNothing);
      await t.tap(find.text('--'));
      await t.pumpAndSettle();
      expect(find.text('4 credits'), findsOneWidget);
      expect(find.textContaining('−1'), findsNothing);
      expect(find.text('Daily usage (UTC)'), findsOneWidget);
      expect(find.textContaining('<1'), findsNothing);
      await close(t);
    },
  );

  testWidgets(
    'combine exact spend across pages and show only complete UTC days',
    (t) async {
      var requests = 0;
      Map<String, String> spend(String id, String amount, String at) => {
        'kind': 'spend',
        'id': id,
        'amount': amount,
        'occurredAt': at,
      };
      final first = spend('1', '227600', '2026-12-20T07:59:59+08:00');
      final client = MockClient((r) async {
        if (!r.url.path.endsWith('entries')) return snapshot('174973200');
        expect(r.url.queryParameters['limit'], '100');
        final cursor = r.url.queryParameters['cursor'];
        requests++;
        if (cursor == null)
          return http.Response(
            jsonEncode({
              'items': [first, spend('2', '241200', '2026-12-19T11:11:00Z')],
              'nextCursor': 'second',
            }),
            200,
          );
        expect(cursor, 'second');
        if (requests == 2) return http.Response('', 503);
        return http.Response(
          jsonEncode({
            'items': [
              first,
              spend('3', '230000', '2026-12-19T00:00:00Z'),
              spend('4', '1000001', '2026-12-18T23:59:59Z'),
              spend('5', '3000000', '2026-12-17T21:00:00Z'),
              spend('6', '4000000', '2026-12-16T21:00:00Z'),
            ],
          }),
          200,
        );
      });
      await t.pumpWidget(view(client));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('174'));
      await t.pumpAndSettle();
      expect(find.text('1 credit'), findsNothing);
      await t.tap(find.text('--'));
      await t.pumpAndSettle();
      expect(requests, 3);
      expect(find.text('1 credit'), findsOneWidget);
      expect(find.text('2 credits'), findsOneWidget);
      expect(find.text('3 credits'), findsOneWidget);
      expect(find.text('4 credits'), findsNothing);
      expect(find.textContaining('11:11'), findsNothing);
      final more = find.text('Show more');
      await t.ensureVisible(more);
      await t.tap(more);
      await t.pumpAndSettle();
      expect(find.text('4 credits'), findsOneWidget);
      expect(requests, 3);
      await close(t);
    },
  );
}
