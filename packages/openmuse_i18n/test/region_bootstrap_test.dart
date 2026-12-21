import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

InstalledRelease release(String market) => InstalledRelease.parse(
  File(
    '../openmuse_runtime_config/assets/releases/$market.json',
  ).readAsStringSync(),
);
void main() {
  testWidgets(
    'opt-in mobile selection tears down private form state and persists the service',
    (tester) async {
      final installed = release('ios-app-store'), store = MemoryConfigStore();
      final boots = <String>[];
      Widget root() => OpenMuseRegionBootstrap(
        allowCountryChange: true,
        loadRelease: () async => installed,
        store: (_) async => store,
        boot: (bundle, _) async {
          boots.add(
            (bundle.snapshot.json['scope'] as Map)['dataRegion'] as String,
          );
          return const MaterialApp(home: Scaffold(body: TextField()));
        },
      );
      await tester.pumpWidget(root());
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'private draft');
      final scope = OpenMuseServiceCountryScope.maybeOf(
        tester.element(find.byType(TextField)),
      )!;
      expect(scope.canChange, isTrue);
      expect(scope.region.id, 'us');
      await expectLater(scope.onSelect('unlisted'), throwsA(anything));
      expect(find.text('private draft'), findsOneWidget);
      final switching = scope.onSelect('cn');
      await tester.pumpAndSettle();
      await switching;
      expect(find.text('private draft'), findsNothing);
      expect(boots, ['us', 'cn']);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(root());
      await tester.pumpAndSettle();
      expect(boots, ['us', 'cn', 'cn']);
    },
  );

  for (final scenario in [
    ('china', 'cn'),
    ('overseas', 'us'),
    ('ios-app-store', 'us'),
  ]) {
    testWidgets(
      '${scenario.$1} opens the configured service without country or duplicate consent UI',
      (tester) async {
        final installed = release(scenario.$1), store = MemoryConfigStore();
        String? booted;
        await tester.pumpWidget(
          OpenMuseRegionBootstrap(
            requiresLegalConsent: true,
            loadRelease: () async => installed,
            store: (_) async => store,
            boot: (bundle, _) async {
              booted =
                  (bundle.snapshot.json['scope'] as Map)['dataRegion']
                      as String;
              return const MaterialApp(home: Text('login page'));
            },
          ),
        );
        await tester.pumpAndSettle();
        expect(booted, scenario.$2);
        expect(find.text('login page'), findsOneWidget);
        expect(find.byKey(const ValueKey('legal-checkbox')), findsNothing);
        expect(find.byKey(const ValueKey('region-continue')), findsNothing);
        final region = installed.regions.firstWhere((r) => r.id == booted);
        expect(
          await RegionSelection(installed, store).hasAcceptedLegal(region),
          isFalse,
        );
      },
    );
  }
  testWidgets(
    'valid existing service binding is retained without offering country switching',
    (tester) async {
      final installed = release('ios-app-store'), store = MemoryConfigStore();
      await RegionSelection(installed, store).choose('cn');
      String? booted;
      await tester.pumpWidget(
        OpenMuseRegionBootstrap(
          loadRelease: () async => installed,
          store: (_) async => store,
          boot: (bundle, _) async {
            booted =
                (bundle.snapshot.json['scope'] as Map)['dataRegion'] as String;
            return MaterialApp(
              home: Builder(
                builder: (context) => Text(
                  OpenMuseServiceCountryScope.maybeOf(
                    context,
                  )!.canChange.toString(),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(booted, 'cn');
      expect(find.text('false'), findsOneWidget);
    },
  );
  testWidgets('loading never flashes country or legal pages', (tester) async {
    final loaded = Completer<InstalledRelease>(), booted = Completer<Widget>();
    await tester.pumpWidget(
      OpenMuseRegionBootstrap(
        loadRelease: () => loaded.future,
        store: (_) async => MemoryConfigStore(),
        boot: (_, _) => booted.future,
      ),
    );
    void loading() {
      expect(find.byKey(const ValueKey('bootstrap-loading')), findsOneWidget);
      expect(find.byKey(const ValueKey('region-continue')), findsNothing);
      expect(find.byKey(const ValueKey('legal-checkbox')), findsNothing);
    }

    loading();
    loaded.complete(release('overseas'));
    await tester.pump();
    loading();
    booted.complete(const MaterialApp(home: Text('ready')));
    await tester.pumpAndSettle();
    expect(find.text('ready'), findsOneWidget);
  });
  testWidgets(
    'ambiguous installation without an installed default never guesses residency',
    (tester) async {
      final data =
          jsonDecode(
                File(
                  '../openmuse_runtime_config/assets/releases/ios-app-store.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      data.remove('defaultRegion');
      var boots = 0;
      await tester.pumpWidget(
        OpenMuseRegionBootstrap(
          loadRelease: () async => InstalledRelease.parse(jsonEncode(data)),
          store: (_) async => MemoryConfigStore(),
          boot: (_, _) async {
            boots++;
            return const SizedBox();
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(boots, 0);
      expect(find.byKey(const ValueKey('bootstrap-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('region-continue')), findsNothing);
    },
  );
  testWidgets(
    'failure to persist the installation binding cannot boot services',
    (tester) async {
      var boots = 0;
      await tester.pumpWidget(
        OpenMuseRegionBootstrap(
          loadRelease: () async => release('overseas'),
          store: (_) async => _BrokenStore(),
          boot: (_, _) async {
            boots++;
            return const SizedBox();
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(boots, 0);
      expect(find.byKey(const ValueKey('bootstrap-error')), findsOneWidget);
    },
  );
}

final class _BrokenStore implements ConfigStore {
  @override
  Future<String?> read() async => null;
  @override
  Future<void> commit(String record) async =>
      throw StateError('storage unavailable');
}
