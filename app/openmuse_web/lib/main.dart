import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:openmuse_pdf_component/openmuse_pdf_component.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue_web.dart';
import 'package:openmuse_host_shell/openmuse_host_shell.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

import 'auth/browser_auth.dart';
import 'auth/web_deployment.dart';
import 'auth/browser_locale.dart';
import 'auth/browser_config_store.dart';
import 'workbench/web_session_page.dart';
import 'workbench/document_link_page.dart';
import 'package:openmuse_smart_document_plugins/public_document.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final editingEntry = DocumentBrowserTarget.parseEditing(Uri.base.fragment);
  final documentEntry =
      DocumentBrowserTarget.parse(Uri.base.fragment) ?? editingEntry;
  InstalledRelease? webRelease;
  runApp(
    OpenMuseRegionBootstrap(
      requiresLegalConsent: documentEntry == null || editingEntry != null,
      loadRelease: () async => webRelease = await loadWebInstalledRelease(),
      store: (release) async => BrowserConfigStore('region-${release.id}'),
      boot: (bundle, language) => bootOpenMuseWeb(
        bundle,
        language,
        documentEntry: documentEntry,
        editingDocument: editingEntry != null,
        regionLabels: webRelease!.regions
            .firstWhere(
              (value) =>
                  value.id == bundle.snapshot.json['scope']['dataRegion'],
            )
            .labels,
      ),
    ),
  );
}

Future<Widget> bootOpenMuseWeb(
  DeploymentBundle bundle,
  String? initialLanguage, {
  DocumentBrowserTarget? documentEntry,
  bool editingDocument = false,
  Map<String, String> regionLabels = const {},
}) async {
  final config = bundle.snapshot;
  final locale = OpenMuseUiLocale(
    defaultTag: config.defaultLocale,
    enabledLocales: config.enabledLocales,
    aliases: config.localeAliases,
    systemLocales: WidgetsBinding.instance.platformDispatcher.locales.map(
      (v) => v.toLanguageTag(),
    ),
    preferences: BrowserLocalePreferences(
      'openmuse.locale.${config.storageIdentity}',
    ),
  );
  await locale.restore();
  final requestedLanguage = initialLanguage ?? Uri.base.queryParameters['lang'];
  if (requestedLanguage != null &&
      config.enabledLocales.contains(requestedLanguage)) {
    locale.selectTag(requestedLanguage);
    await locale.saved;
  }
  const build = int.fromEnvironment('OPENMUSE_BUILD_NUMBER');
  final runtime = OpenMuseClientRuntime(
    bundle: bundle,
    transport: createConfigTransport(),
    store: BrowserConfigStore(config.storageIdentity),
    build: build,
    locale: locale,
  );
  await runtime.bootstrap();
  runtime.start();
  syncBrowserLocale(locale);
  locale.addListener(() => syncBrowserLocale(locale));
  return OpenMuseRuntimeHost(
    runtime: runtime,
    child: OpenMuseWebApp(
      config: runtime.client.current,
      localeController: locale,
      runtime: runtime,
      regionLabels: regionLabels,
      documentEntry: documentEntry,
      editingDocument: editingDocument,
    ),
  );
}

final class OpenMuseWebApp extends StatefulWidget {
  const OpenMuseWebApp({
    super.key,
    this.authentication,
    this.config,
    this.localeController,
    this.runtime,
    this.regionLabels = const {},
    this.documentEntry,
    this.editingDocument = false,
  });

  final Map<String, String> regionLabels;
  final DocumentBrowserTarget? documentEntry;
  final bool editingDocument;
  final RuntimeConfig? config;
  final OpenMuseUiLocale? localeController;
  final OpenMuseClientRuntime? runtime;

  /// Injection point for widget and integration tests.
  final GoTrueAuthenticationController? authentication;

  @override
  State<OpenMuseWebApp> createState() => _OpenMuseWebAppState();
}

final class _OpenMuseWebAppState extends State<OpenMuseWebApp>
    with WidgetsBindingObserver {
  late final _locale = widget.localeController ?? OpenMuseUiLocale();
  BrowserGoTrueProvider? _provider;
  late final GoTrueAuthenticationController _authentication;
  final _pdfNavigator = GlobalKey<NavigatorState>();
  OpenMusePluginRegistry? _pdfRegistry;
  Future<void> openLocalPdf(Uint8List bytes, String name) async {
    if (bytes.isEmpty ||
        bytes.length > 64 * 1024 * 1024 ||
        !name.toLowerCase().endsWith('.pdf')) {
      throw ArgumentError('Invalid local PDF');
    }
    var registry = _pdfRegistry;
    if (registry == null) {
      registry = OpenMusePluginRegistry(
        context: OpenMusePluginContext(
          executeHostCommand: (_, _) async =>
              throw UnsupportedError('Unavailable command'),
        ),
      );
      final plugin = await OpenMusePdfComponent.loadBundled();
      registry.install(plugin);
      await registry.activate(plugin.descriptor.id);
      _pdfRegistry = registry;
    }
    final resource = OpenMuseResource(
      uri: Uri.dataFromBytes(bytes, mimeType: 'application/pdf'),
      displayName: name,
      mediaType: 'application/pdf',
    );
    final candidate = registry.editorCandidates(resource).first;
    await _pdfNavigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          appBar: AppBar(title: Text(name)),
          body: candidate.plugin.buildEditor(context, resource),
        ),
      ),
    );
  }

  Future<void> _pickLocalPdf() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      withData: true,
    );
    if (picked == null || !mounted) return;
    final file = picked.files.single;
    if (file.bytes != null) await openLocalPdf(file.bytes!, file.name);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _provider = widget.authentication == null
        ? BrowserGoTrueProvider(
            origin: widget.config?.webServiceUri(ServiceId.auth, Uri.base),
            networkGuard: widget.runtime?.checkNetwork,
          )
        : null;
    _authentication =
        widget.authentication ??
        GoTrueAuthenticationController(
          networkGuard: widget.runtime?.checkNetwork,
          provider: _provider!,
          store: BrowserAuthSessionStore(
            key: widget.config?.webAuthSessionStorageKey,
          ),
        );
    unawaited(_authentication.restore());
  }

  @override
  void didChangeLocales(List<Locale>? locales) => _locale.updateSystemLocales(
    (locales ?? []).map((v) => v.toLanguageTag()),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _locale.dispose();
    _provider?.close();
    if (widget.authentication == null) _authentication.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _locale,
    builder: (context, _) => OpenMuseUiLocaleScope(
      controller: _locale,
      child: MaterialApp(
        navigatorKey: _pdfNavigator,
        locale: _locale.locale,
        supportedLocales: _locale.supportedLocales,
        builder: (context, child) =>
            OpenMuseRuntimeNotice(child: child ?? const SizedBox.shrink()),
        localizationsDelegates: [
          OpenMuseStringsDelegate(_locale.catalog),
          ...OpenMuseAuthLocalizations.localizationsDelegates,
        ],
        debugShowCheckedModeBanner: false,
        title: 'OpenMuse',
        theme: buildOpenMuseTheme(),
        initialRoute: widget.documentEntry != null
            ? '${widget.documentEntry!.route}${widget.editingDocument ? '/edit' : ''}'
            : widget.config?.navigation?.entry.path,
        onGenerateInitialRoutes: (name) => [
          _route(context, RouteSettings(name: name)),
        ],
        onGenerateRoute: (settings) => _route(context, settings),
      ),
    ),
  );

  Route<void> _route(BuildContext context, RouteSettings settings) {
    final navigation =
        (RuntimeConfigScope.maybeOf(context) ?? widget.config)?.navigation;
    final route = navigation?.resolve(settings.name ?? '');
    final document = DocumentBrowserTarget.parse(settings.name ?? '');
    final edit = DocumentBrowserTarget.parseEditing(settings.name ?? '');
    return MaterialPageRoute<void>(
      settings: settings,
      builder: (context) {
        if (document != null || edit != null) {
          return DocumentLinkPage(
            target: (document ?? edit)!,
            initialEditing: edit != null,
            authentication: _authentication,
            config: widget.config,
          );
        }
        if (navigation != null && route == null) {
          return Scaffold(
            body: Center(child: Text(_locale.strings.commonRouteUnavailable())),
          );
        }
        return _sessionGate(context);
      },
    );
  }

  Widget _sessionGate(BuildContext context) => AnimatedBuilder(
    animation: _authentication,
    builder: (context, _) {
      final snapshot = _authentication.snapshot;
      if (snapshot.isAuthenticated) {
        return WebSessionPage(
          authentication: _authentication,
          config: widget.config,
        );
      }
      if (snapshot.phase == OpenMuseAuthenticationPhase.restoring) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      return Column(
        children: [
          Expanded(
            child: OpenMuseLoginScreen(
              authentication: _authentication,
              cloudLabel:
                  widget.regionLabels[_locale.tag] ??
                  widget.regionLabels.values.firstOrNull ??
                  'OpenMuse',
              termsUri: (RuntimeConfigScope.maybeOf(context) ?? widget.config)
                  ?.linkUri(LinkId.terms, locale: _locale.tag),
              privacyUri: (RuntimeConfigScope.maybeOf(context) ?? widget.config)
                  ?.linkUri(LinkId.privacy, locale: _locale.tag),
            ),
          ),
          SafeArea(
            child: TextButton.icon(
              key: const ValueKey('web-open-local-pdf'),
              onPressed: _pickLocalPdf,
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: const Text('PDF'),
            ),
          ),
        ],
      );
    },
  );
}
