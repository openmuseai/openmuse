import 'dart:async';
import 'package:flutter/material.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'controller.dart';
import 'legal_consent_page.dart' show openMuseOnboardingTheme;

/// Resolves an installation's service boundary before constructing adapters.
/// Legal consent belongs to the login action, not a separate launch page.
final class OpenMuseRegionBootstrap extends StatefulWidget {
  const OpenMuseRegionBootstrap({
    super.key,
    required this.store,
    required this.boot,
    this.loadRelease = loadInstalledRelease,
    this.requiresLegalConsent = false,
    this.allowCountryChange = false,
  });
  final Future<ConfigStore> Function(InstalledRelease) store;
  final Future<Widget> Function(DeploymentBundle, String? initialLanguage) boot;
  final Future<InstalledRelease> Function() loadRelease;

  /// Retained for source compatibility; launch never records legal acceptance.
  final bool requiresLegalConsent;
  final bool allowCountryChange;
  @override
  State<OpenMuseRegionBootstrap> createState() => _RegionBootstrapState();
}

final class _RegionBootstrapState extends State<OpenMuseRegionBootstrap> {
  final _locale = OpenMuseLocaleController(
    systemLocales: WidgetsBinding.instance.platformDispatcher.locales.map(
      (v) => v.toLanguageTag(),
    ),
  );
  RegionSelection? _selection;
  Widget? _app;
  InstalledRegion? _activeRegion;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final release = await widget.loadRelease();
      final selection = RegionSelection(release, await widget.store(release));
      var region = await selection.restore();
      if (region == null) {
        final available = release.regions.where((r) => r.available).toList();
        final id =
            release.defaultRegion ??
            (available.length == 1 ? available.single.id : null);
        // Ambiguous custom installations must supply a trusted default; never
        // infer residency from UI language, network location, or list order.
        if (id == null) throw StateError('Missing installed default region');
        region = await selection.choose(id);
      }
      if (!mounted) return;
      _locale.applyConfiguration(
        catalog: _locale.catalog,
        defaultTag: release.defaultLocale,
        enabledLocales: _locale.catalog.locales.map((v) => v.tag),
      );
      _selection = selection;
      _activeRegion = region;
      final app = await widget.boot(
        region.bundle!,
        _locale.followsSystem ? null : _locale.tag,
      );
      if (mounted) setState(() => _app = app);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  bool _switching = false;
  Future<void> _select(String id) async {
    final selection = _selection!;
    if (!widget.allowCountryChange ||
        _switching ||
        id == _activeRegion?.id ||
        selection.release.fixedRegion != null) {
      return;
    }
    _switching = true;
    try {
      final region = await selection.choose(id);
      if (!mounted) return;
      // Tear down the old navigator, credentials and runtime before starting
      // adapters in the new service boundary. Never carry a login form over.
      setState(() {
        _app = null;
        _failed = false;
      });
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final app = await widget.boot(
        region.bundle!,
        _locale.followsSystem ? null : _locale.tag,
      );
      if (mounted) {
        setState(() {
          _activeRegion = region;
          _app = app;
        });
      }
    } catch (_) {
      if (mounted && _app == null) {
        setState(() => _failed = true);
      } else {
        rethrow;
      }
    } finally {
      _switching = false;
    }
  }

  @override
  void dispose() {
    _locale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_app case final app?) {
      return OpenMuseServiceCountryScope(
        region: _activeRegion!,
        regions: _selection!.release.regions,
        canChange:
            widget.allowCountryChange &&
            _selection!.release.fixedRegion == null &&
            _selection!.release.regions.where((r) => r.available).length > 1,
        onSelect: _select,
        child: app,
      );
    }
    return MaterialApp(
      initialRoute: '/',
      debugShowCheckedModeBanner: false,
      theme: openMuseOnboardingTheme(Brightness.light),
      darkTheme: openMuseOnboardingTheme(Brightness.dark),
      home: Scaffold(
        key: ValueKey(_failed ? 'bootstrap-error' : 'bootstrap-loading'),
        body: Center(
          child: _failed
              ? Text(_locale.strings.commonRegionFailed())
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Image.asset(
                      'packages/openmuse_i18n/assets/brand/openmuse-mark.png',
                      width: 56,
                      height: 56,
                      excludeFromSemantics: true,
                    ),
                    const SizedBox(height: 24),
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// Installed service boundary, independent of display language.
final class OpenMuseServiceCountryScope extends InheritedWidget {
  const OpenMuseServiceCountryScope({
    super.key,
    required this.region,
    required this.regions,
    required this.canChange,
    required this.onSelect,
    required super.child,
  });
  final InstalledRegion region;
  final List<InstalledRegion> regions;
  final bool canChange;
  final Future<void> Function(String id) onSelect;
  static OpenMuseServiceCountryScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<OpenMuseServiceCountryScope>();
  @override
  bool updateShouldNotify(OpenMuseServiceCountryScope oldWidget) =>
      oldWidget.region.id != region.id ||
      oldWidget.canChange != canChange ||
      oldWidget.regions != regions;
}
