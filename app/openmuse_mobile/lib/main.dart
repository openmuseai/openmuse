import 'mobile_ai_sharing.dart';
import 'package:openmuse_pdf_component/openmuse_pdf_component.dart';
import 'host/bundled_mcp_packages.dart';
import 'host/cloud_document_access.dart';
import 'legacy_plugin_notice.dart';
import 'package:openmuse_task_notifications/openmuse_task_notifications.dart';
import 'package:openmuse_mcp_app_runtime/openmuse_mcp_app_runtime.dart';
import 'package:openmuse_smart_document/openmuse_smart_document.dart'
    show SmartDocumentAgentScope;
import 'package:openmuse_smart_document_plugins/openmuse_smart_document_plugins.dart';
import 'dart:async';
import 'package:openmuse_resource_center_host/openmuse_resource_center_host.dart';
import 'package:openmuse_resource_notes/openmuse_resource_notes.dart';
import 'package:openmuse_file_viewer/openmuse_file_viewer.dart';
import 'host/mobile_file_viewer.dart';
import 'dart:io';
import 'dart:math';
import 'package:openmuse_dsh_mobile_agent/openmuse_dsh_mobile_agent.dart';
import 'host/mobile_resource_extensions.dart';
import 'host/mcp_release_policy.dart';
import 'host/system_proxy.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:openmuse_app_update/openmuse_app_update.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config_io.dart';
import 'package:muse_speech_contract/muse_speech_contract.dart';
import 'package:openmuse_auth_gotrue/openmuse_auth_gotrue.dart';
import 'package:openmuse_cloud_workspace_plugin/openmuse_cloud_workspace_plugin.dart';
import 'package:openmuse_host_shell/openmuse_host_shell.dart';
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_mobile_core/openmuse_mobile_core.dart';
import 'package:openmuse_mobile_plugin_runtime/openmuse_mobile_plugin_runtime.dart';
import 'package:openmuse_mobile_plugin_market/openmuse_mobile_plugin_market.dart';
import 'package:openmuse_registry_provider/openmuse_registry_provider.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_remote_workbench/openmuse_remote_workbench.dart';
import 'package:openmuse_speech_input/openmuse_speech_input.dart';
import 'package:openmuse_workspace_paired/openmuse_workspace_paired.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'account_deletion.dart';
import 'ai_content_reporting.dart';
import 'native_dsh_page.dart';
import 'native_desktop_shell.dart';
import 'office_viewer_screen.dart';
import 'docx_editor_screen.dart';
import 'mobile_plugins/scheduled_tasks_plugin.dart';
import 'mobile_plugins/workspace_files_plugin.dart';
import 'mobile_sign_in_policy.dart';
import 'task_conversation_gate.dart';
import 'workbuddy/workbuddy_controller.dart';
import 'workbuddy/workbuddy_shell.dart';
import 'workbuddy/workbuddy_theme.dart';

// Mobile distributes the Cloud client by default. The service still
// authorizes every request; restricted distributions can opt out.
const _mobileCloudEnabled = bool.fromEnvironment(
  'OPENMUSE_REMOTE_AGENT',
  defaultValue: true,
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    OpenMuseRegionBootstrap(
      store: (release) async {
        final support = await getApplicationSupportDirectory();
        return FileConfigStore(
          File('${support.path}/region-${release.id}.json'),
        );
      },
      boot: bootOpenMuseMobile,
      allowCountryChange: true,
    ),
  );
}

Future<Widget> bootOpenMuseMobile(
  DeploymentBundle deploymentBundle,
  String? initialLanguage,
) async {
  var runtimeConfig = deploymentBundle.snapshot;
  installConfiguredServiceDnsFallback(runtimeConfig);
  await MobileServiceProxy.configure(runtimeConfig);
  final support = await getApplicationSupportDirectory();
  final localeStore = FileConfigStore(
    File('${support.path}/locale-${runtimeConfig.storageIdentity}.json'),
  );
  final localeController = OpenMuseUiLocale(
    defaultTag: runtimeConfig.defaultLocale,
    initialTag: runtimeConfig.defaultLocale,
    enabledLocales: runtimeConfig.enabledLocales,
    aliases: runtimeConfig.localeAliases,
    systemLocales: WidgetsBinding.instance.platformDispatcher.locales.map(
      (v) => v.toLanguageTag(),
    ),
    preferences: CallbackLocalePreferences(
      readValue: localeStore.read,
      writeValue: localeStore.commit,
    ),
  );
  await localeController.restore();
  if (initialLanguage != null) {
    localeController.selectTag(initialLanguage);
    await localeController.saved;
  }
  final package = await PackageInfo.fromPlatform();
  final runtime = OpenMuseClientRuntime(
    bundle: deploymentBundle,
    transport: createConfigTransport(),
    store: FileConfigStore(
      File('${support.path}/runtime-${runtimeConfig.storageIdentity}.json'),
    ),
    build: int.tryParse(package.buildNumber) ?? 0,
    locale: localeController,
  );
  const secureValues = FlutterSecureValueStore();
  const distributionChannel = String.fromEnvironment(
    'OPENMUSE_DISTRIBUTION_CHANNEL',
  );
  // Do not use a cached public configuration as proof of sign-in. A fresh
  // install and the local guest path can render from signed local data.
  final logoutIntent = Platform.isAndroid
      ? File('${support.path}/logout-${runtimeConfig.storageIdentity}')
      : null;
  var deferRefresh = deferMobileDiscovery;
  if (deferRefresh) {
    try {
      final saved = await SecureAuthSessionStore(
        values: secureValues,
        logoutIntent: logoutIntent,
        key: runtimeConfig.authSessionStorageKey,
      ).read();
      deferRefresh = saved == null || saved.user.id == localAnonymousUserId;
    } on Exception {
      // A locked secure store is not evidence of a prior cloud session.
      // Keep the local path. The auth controller handles restore errors.
    }
  }
  if (deferRefresh) {
    await runtime.restore();
  } else {
    await runtime.bootstrap();
  }
  runtimeConfig = runtime.client.current;
  await MobileServiceProxy.configure(runtimeConfig);
  if (!deferRefresh) runtime.start();

  final endpoints = MobileEndpointConfig.fromEnvironment(config: runtimeConfig);
  final deviceId = await _persistentMobileDeviceId(secureValues);
  final authentication = GoTrueAuthenticationController(
    signInPolicy: await mobileSignInPolicy(runtimeConfig),
    oauthBrowser: NativeGoTrueOAuthBrowser(),
    recoverInterruptedLogout: Platform.isAndroid,
    wechatAuthorization: Platform.isAndroid || Platform.isIOS
        ? NativeWeChatAuthorization()
        : null,
    douyinAuthorization: Platform.isAndroid || Platform.isIOS
        ? NativeDouyinAuthorization()
        : null,
    douyinPreviewWhitelist:
        runtimeConfig.settings.features['auth.douyin.previewWhitelist'] == true,
    networkGuard: runtime.checkNetwork,
    requirePersistedSession: true,
    provider: GoTrueHttpClient(
      networkGuard: runtime.checkNetwork,
      config: GoTrueClientConfig(
        origin: endpoints.gotrueOrigin,
        allowInsecureLoopback: endpoints.allowInsecureLoopback,
      ),
    ),
    store: SecureAuthSessionStore(
      values: secureValues,
      logoutIntent: logoutIntent,
      key: runtimeConfig.authSessionStorageKey,
    ),
    bootstrapper: AppFlowyAccountBootstrapper(
      networkGuard: runtime.checkNetwork,
      cloudOrigin: endpoints.cloudOrigin,
      allowInsecureLoopback: endpoints.allowInsecureLoopback,
    ),
  );
  OpenMuseUpdateController? updates;
  if (deferRefresh) {
    void startAfterLogin() {
      final state = authentication.snapshot;
      if (!state.isAuthenticated ||
          state.identity?.subject == localAnonymousUserId) {
        return;
      }
      authentication.removeListener(startAfterLogin);
      runtime.start();
      unawaited(updates?.check());
    }

    authentication.addListener(startAfterLogin);
  }
  final authPlugin = OpenMuseGoTruePlugin(
    mobileLayout: true,
    authentication: authentication,
    cloudLabel: endpoints.cloudOrigin.toString(),
    termsUri: runtimeConfig.linkUri(LinkId.terms, locale: localeController.tag),
    privacyUri: runtimeConfig.linkUri(
      LinkId.privacy,
      locale: localeController.tag,
    ),
  );
  late final AppFlowyDocumentWorkspace smartDocuments;
  final cloudPlugin = OpenMuseCloudWorkspacePlugin(
    loadSessionPresence: !_mobileCloudEnabled,
    authentication: authentication,
    cloudOrigin: endpoints.cloudOrigin,
    deviceId: deviceId,
    allowInsecureLoopback: endpoints.allowInsecureLoopback,
    onOpenDocument: (page) => smartDocuments.openDocument(page),
    onOpenDatabase: (page) => smartDocuments.databases.openDatabase(page),
  );
  smartDocuments = AppFlowyDocumentWorkspace(
    authentication: authentication,
    service: cloudPlugin.service,
    browserBaseUri:
        runtimeConfig.documentBrowserUri ??
        deploymentBundle.snapshot.documentBrowserUri,
  );
  final deviceDirectory = AccountDeviceDirectoryController(
    authentication: authentication,
    client: AccountDeviceDirectoryClient(
      cloudOrigin: endpoints.cloudOrigin,
      accessToken: authentication.accessToken,
      refreshAccessToken: () => authentication.accessToken(forceRefresh: true),
      allowInsecureLoopback: endpoints.allowInsecureLoopback,
    ),
    registration: () => AccountDeviceRegistration(
      deviceRef: deviceId,
      displayName: 'OpenMuse',
      platform: defaultTargetPlatform.name,
      kind: AccountDeviceKind.mobile,
      capabilities: const {'workspace.cloud', 'paired-desktop.client'},
    ),
  );
  final pairedPlugin = OpenMusePairedDesktopMobilePlugin.discovered(
    directory: deviceDirectory,
    accessToken: authentication.accessToken,
    deviceRef: deviceId,
    allowInsecureLoopback: endpoints.allowInsecureLoopback,
    allowInsecurePrivateNetworkForTesting:
        endpoints.allowInsecurePrivateNetworkForTesting,
  );
  const configuredSpeechModelDirectory = String.fromEnvironment(
    'OPENMUSE_SPEECH_MODEL_DIR',
  );
  final speechModelDirectory = configuredSpeechModelDirectory.isNotEmpty
      ? configuredSpeechModelDirectory
      : '${(await getApplicationSupportDirectory()).path}/speech-model';
  final speechPlugin = OpenMuseSpeechInputPlugin(
    localModel: SherpaZipformerConfig.zh14m(speechModelDirectory),
  );
  final mobileMarketStore = MobilePluginStore(
    Directory(
      '${(await getApplicationSupportDirectory()).path}/mobile-plugins',
    ),
    allowInstall: () => runtime.presentation.isEnabled(AppFeature.pluginMarket),
    allowDownloadedPlugins: false,
  );
  await mobileMarketStore.restore();
  const marketSource = BundledMobileMarketSource(officialRelease: true);
  // Store builds use the fixed, reviewed application composition.
  final launchPolicy = mcpReviewPolicy(
    debugBuild: kDebugMode,
    packagesJson: const String.fromEnvironment(
      'OPENMUSE_MCP_PACKAGE_PINS',
      defaultValue: '{}',
    ),
    remotesJson: const String.fromEnvironment(
      'OPENMUSE_MCP_REMOTE_PINS',
      defaultValue: '{}',
    ),
  );
  await installBundledMcpPackages(
    RemoteMcpMarket(
      runtimeConfig.serviceUri(ServiceId.pluginRegistry),
      File('${support.path}/mcp-remote-installations.json'),
      allowedPackages: launchPolicy.packages,
      allowedRemoteServers: launchPolicy.remotes,
    ),
  );
  final mobileMarketPlugin = OpenMuseMobilePluginMarket(
    mobileMarketStore,
    source: marketSource,
    allowedMcpPackages: launchPolicy.packages,
    allowedMcpRemoteServers: launchPolicy.remotes,
    registryProviders: await () async {
      const registryOverride = String.fromEnvironment(
        'OPENMUSE_MCP_REGISTRY_URL',
      );
      final configured = !kDebugMode || registryOverride.isEmpty
          ? runtimeConfig.serviceUri(ServiceId.pluginRegistry)
          : Uri.parse(registryOverride);
      final providers = McpRegistryProviders(
        file: File(
          '${(await getApplicationSupportDirectory()).path}/mcp-registries.json',
        ),
        defaultOrigin: configured,
      );
      await providers.load();
      return providers;
    }(),
  );
  const speechTestAudio = String.fromEnvironment('OPENMUSE_SPEECH_TEST_AUDIO');
  // The current Android update feed only accepts a Google Play listing. A
  // Chinese-market build must rely on its own store until a channel-specific
  // verified update URL is implemented, rather than sending users to Play.
  if (distributionChannel != 'android-cn') {
    try {
      updates = await bootOpenMuseUpdates(
        config: runtimeConfig,
        checkImmediately: !deferRefresh,
      );
    } catch (error) {
      debugPrint('App update check unavailable: $error');
    }
  }
  return OpenMuseRuntimeHost(
    runtime: runtime,
    child: OpenMuseMobileApplication(
      localeController: localeController,
      runtime: runtime,
      updates: updates,
      remoteApps: kDebugMode
          ? await RemoteMcpApp.load(
              directory: Directory('${support.path}/remote-mcp-apps'),
              scope: () =>
                  authentication.snapshot.identity?.subject ??
                  'signed-out-local',
              readSecret: secureValues.read,
              writeSecret: secureValues.write,
            )
          : const [],
      authenticationPlugin: authPlugin,
      cloudWorkspacePlugin: cloudPlugin,
      smartDocuments: smartDocuments,
      pairedDesktopPlugin: pairedPlugin,
      speechInputPlugin: speechPlugin,
      mobileMarketPlugin: mobileMarketPlugin,
      debugSpeechSource:
          !kReleaseMode &&
              const bool.fromEnvironment('OPENMUSE_SPEECH_E2E_AUTORUN') &&
              speechTestAudio.isNotEmpty
          ? const SpeechFileSource(speechTestAudio)
          : null,
    ),
  );
}

Future<String> _persistentMobileDeviceId(SecureValueStore values) async {
  const key = 'openmuse.device.id.v1';
  final existing = await values.read(key);
  if (existing != null &&
      existing.startsWith('mobile.') &&
      existing.length <= 160) {
    return existing;
  }
  final random = Random.secure();
  final suffix = List.generate(
    20,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final value = 'mobile.$suffix';
  await values.write(key, value);
  return value;
}

@immutable
final class MobileEndpointConfig {
  const MobileEndpointConfig({
    required this.gotrueOrigin,
    required this.cloudOrigin,
    required this.allowInsecureLoopback,
    required this.pairedDesktopOrigin,
    required this.allowInsecurePrivateNetworkForTesting,
  });

  factory MobileEndpointConfig.fromEnvironment({
    required RuntimeConfig config,
  }) => MobileEndpointConfig(
    gotrueOrigin: Uri.parse(
      _mobileEndpoint(
        key: 'OPENMUSE_GOTRUE_ORIGIN',
        dartDefine: const String.fromEnvironment('OPENMUSE_GOTRUE_ORIGIN'),
        // A physical Mobile device resolves loopback to itself. Local backend
        // development remains available through an explicit dart-define.
        debugDefault: config.serviceUri(ServiceId.auth).toString(),
        releaseDefault: config.serviceUri(ServiceId.auth).toString(),
      ),
    ),
    cloudOrigin: Uri.parse(
      _mobileEndpoint(
        key: 'OPENMUSE_CLOUD_ORIGIN',
        dartDefine: const String.fromEnvironment('OPENMUSE_CLOUD_ORIGIN'),
        debugDefault: config.serviceUri(ServiceId.cloud).toString(),
        releaseDefault: config.serviceUri(ServiceId.cloud).toString(),
      ),
    ),
    allowInsecureLoopback: _mobileBool(
      key: 'OPENMUSE_ALLOW_INSECURE_LOOPBACK',
      dartDefine: const String.fromEnvironment(
        'OPENMUSE_ALLOW_INSECURE_LOOPBACK',
      ),
      fallback: !kReleaseMode,
    ),
    pairedDesktopOrigin: Uri.parse(
      const String.fromEnvironment(
        'OPENMUSE_PAIRED_DESKTOP_ORIGIN',
        defaultValue: 'http://127.0.0.1:13180',
      ),
    ),
    allowInsecurePrivateNetworkForTesting:
        !kReleaseMode &&
        const bool.fromEnvironment(
          'OPENMUSE_ALLOW_INSECURE_PRIVATE_NETWORK_FOR_TESTING',
          defaultValue: false,
        ),
  );

  final Uri gotrueOrigin;
  final Uri cloudOrigin;
  final bool allowInsecureLoopback;
  final Uri pairedDesktopOrigin;
  final bool allowInsecurePrivateNetworkForTesting;
}

String _mobileEndpoint({
  required String key,
  required String dartDefine,
  required String debugDefault,
  required String releaseDefault,
}) {
  final compiled = dartDefine.trim();
  if (kDebugMode && compiled.isNotEmpty) return compiled;
  final environment = kDebugMode ? Platform.environment[key]?.trim() : null;
  if (environment != null && environment.isNotEmpty) return environment;
  return kReleaseMode ? releaseDefault : debugDefault;
}

bool _mobileBool({
  required String key,
  required String dartDefine,
  required bool fallback,
}) {
  final raw =
      (dartDefine.trim().isNotEmpty
              ? dartDefine
              : kDebugMode
              ? Platform.environment[key]
              : null)
          ?.trim()
          .toLowerCase();
  if (raw == 'true' || raw == '1') return true;
  if (raw == 'false' || raw == '0') return false;
  return fallback;
}

final class OpenMuseMobileApplication extends StatefulWidget {
  const OpenMuseMobileApplication({
    super.key,
    required this.authenticationPlugin,
    required this.cloudWorkspacePlugin,
    required this.pairedDesktopPlugin,
    this.remoteApps = const [],
    this.speechInputPlugin,
    this.mobileMarketPlugin,
    this.remoteWorkbenchPlugin,
    this.smartDocuments,
    this.officeEngine,
    this.debugSpeechSource,
    this.updates,
    this.localeController,
    this.runtime,
  });

  final List<RemoteMcpApp> remoteApps;
  final OpenMuseUiLocale? localeController;
  final OpenMuseClientRuntime? runtime;
  final OpenMuseGoTruePlugin authenticationPlugin;
  final OpenMuseCloudWorkspacePlugin cloudWorkspacePlugin;
  final AppFlowyDocumentWorkspace? smartDocuments;
  final OpenMusePairedDesktopMobilePlugin pairedDesktopPlugin;
  final OpenMuseSpeechInputPlugin? speechInputPlugin;
  final OpenMuseMobilePluginMarket? mobileMarketPlugin;
  final OpenMuseRemoteWorkbenchPlugin? remoteWorkbenchPlugin;
  final OfficeEnginePort? officeEngine;
  final SpeechAudioSource? debugSpeechSource;
  final OpenMuseUpdateController? updates;

  @override
  State<OpenMuseMobileApplication> createState() =>
      OpenMuseMobileApplicationState();
}

final class OpenMuseMobileApplicationState
    extends State<OpenMuseMobileApplication>
    with WidgetsBindingObserver {
  late final OpenMusePluginRegistry _plugins;
  final _editorAgent = ValueNotifier<bool>(false);
  late final _contentReports = AiContentReportClient(
    origin: widget.cloudWorkspacePlugin.service.baseUri,
    accessToken: () => widget.authenticationPlugin.authentication.accessToken(),
    currentAccount: () =>
        widget.authenticationPlugin.authentication.snapshot.identity?.subject,
    networkGuard: () => widget.runtime?.checkNetwork(),
    allowInsecureLoopback: !kReleaseMode,
  );
  final _fileViewer = OpenMuseFileViewerPlugin();
  late final List<OpenMusePlugin> _compiledClientPlugins = [
    OpenMuseTaskNotifications(
      readPreference: () => const FlutterSecureValueStore().read(
        'openmuse.local-task-notifications.enabled',
      ),
      writePreference: (value) => const FlutterSecureValueStore().write(
        'openmuse.local-task-notifications.enabled',
        value,
      ),
    ),
    OpenMuseResourceNotesPlugin(),
    ...createNativeSmartDocumentPlugins(cloudDocuments: widget.smartDocuments),
    // Mobile 1.0.4 ships the document viewport without the PDF toolbars.
    if (OpenMusePdfComponent.supported) OpenMusePdfComponent(readerOnly: true),
    _fileViewer,
  ];
  late final OpenMuseRemoteWorkbenchPlugin _workbench;
  late final MobileScheduledTasksPlugin _scheduledTasks;
  late final MobileWorkspaceFilesPlugin _workspaceFiles;
  late final OpenMuseDshMobileAgent _agent;
  late final MobileResourceExtensions _extensions;
  String? _extensionIdentity, _extensionGrant;
  final _pairedMcpApps = <String, RemoteMcpApp>{};
  Future<void> _pairedMcpSync = Future.value();
  Future<void> _syncPairedMcpApps() {
    return _pairedMcpSync = _pairedMcpSync
        .then((_) async {
          for (final app in _pairedMcpApps.values) {
            await app.closeSession();
            await _plugins.uninstall(app.id);
          }
          _pairedMcpApps.clear();
          final connection =
              widget.pairedDesktopPlugin.controller.snapshot.connection;
          if (!mounted || connection == null) return;
          final account = widget
              .authenticationPlugin
              .authentication
              .snapshot
              .identity
              ?.subject;
          if (account == null) return;
          final apps = await loadPairedMcpApps(
            origin: Uri.parse(connection.session.origin),
            grant: connection.grantRef,
            scope: () =>
                widget
                    .authenticationPlugin
                    .authentication
                    .snapshot
                    .identity
                    ?.subject ??
                'signed-out-local',
            sessionCurrent: () =>
                mounted &&
                widget
                        .pairedDesktopPlugin
                        .controller
                        .snapshot
                        .connection
                        ?.grantRef ==
                    connection.grantRef,
          );
          if (!mounted ||
              widget
                      .pairedDesktopPlugin
                      .controller
                      .snapshot
                      .connection
                      ?.grantRef !=
                  connection.grantRef) {
            return;
          }
          for (final app in apps) {
            final existing = _plugins.plugin(app.id);
            if (existing != null) {
              if (existing is! RemoteMcpApp) continue;
              await existing.closeSession();
              await _plugins.uninstall(app.id);
            }
            _pairedMcpApps[app.id] = app;
            _plugins.install(app);
            await _plugins.activate(app.id);
          }
        })
        .catchError((Object error) {
          debugPrint('Paired Apps unavailable: ${error.runtimeType}');
        });
  }

  void _extensionScopeChanged() {
    final identity =
        widget.authenticationPlugin.authentication.snapshot.identity?.subject;
    final grant =
        widget.pairedDesktopPlugin.controller.snapshot.connection?.grantRef;
    if (identity != _extensionIdentity) {
      for (final app in widget.remoteApps) {
        unawaited(app.closeSession());
      }
    }
    if (identity != _extensionIdentity || grant != _extensionGrant) {
      _extensionIdentity = identity;
      _extensionGrant = grant;
      unawaited(_extensions.clear());
      unawaited(_syncPairedMcpApps());
    }
  }

  Future<bool> _approveExtension(String title, String details) async {
    final localeStrings = _locale.strings;

    final navigationContext = _navigatorKey.currentContext;
    if (navigationContext == null || !navigationContext.mounted) return false;
    return await showDialog<bool>(
          context: navigationContext,
          builder: (dialog) => AlertDialog(
            title: Text(title),
            content: Text(details),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: Text((localeStrings.mobileCancelCda6010b())),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text((localeStrings.mobileAllow295ba601())),
              ),
            ],
          ),
        ) ??
        false;
  }

  final _navigatorKey = GlobalKey<NavigatorState>();
  final Set<String> _registeredMobilePlugins = {};
  Future<void> _marketSync = Future<void>.value();
  late final _locale = widget.localeController ?? OpenMuseUiLocale();
  ThemeMode _themeMode = ThemeMode.system;
  static const _themeKey = 'openmuse.mobile.theme-mode.v1';

  Future<void> _restoreThemeMode() async {
    try {
      final saved = await const FlutterSecureValueStore().read(_themeKey);
      final mode = ThemeMode.values.where((item) => item.name == saved);
      if (mounted && mode.isNotEmpty) setState(() => _themeMode = mode.first);
    } on Object {
      // Preferences failure should never block app launch.
    }
  }

  void _setThemeMode(ThemeMode mode) {
    setState(() => _themeMode = mode);
    unawaited(const FlutterSecureValueStore().write(_themeKey, mode.name));
  }

  @visibleForTesting
  List<String> get installedPluginIds =>
      _plugins.descriptors.map((descriptor) => descriptor.id).toList();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restoreThemeMode());
    _workbench =
        widget.remoteWorkbenchPlugin ?? OpenMuseRemoteWorkbenchPlugin();
    _scheduledTasks = MobileScheduledTasksPlugin(strings: _locale.strings);
    _workspaceFiles = MobileWorkspaceFilesPlugin(strings: _locale.strings);
    _workspaceFiles.onOpenResource = _openWorkspaceResource;
    unawaited(
      _localMcpMarket()
          .then((market) => market.refreshInstalledCapabilities())
          .catchError((Object error) {
            debugPrint('Installed plugin capability refresh unavailable');
          }),
    );
    _plugins =
        OpenMusePluginRegistry(
            context: OpenMusePluginContext(
              localizations: OpenMusePluginLocalizationAdapter(_locale),
              configuration: widget.runtime == null
                  ? null
                  : OpenMusePluginConfigurationAdapter(widget.runtime!),
              executeHostCommand: (_, _) async => null,
            ),
          )
          ..install(widget.authenticationPlugin)
          ..install(widget.cloudWorkspacePlugin)
          ..install(widget.pairedDesktopPlugin)
          ..install(_workbench)
          ..install(_scheduledTasks)
          ..install(_workspaceFiles);
    _agent = OpenMuseDshMobileAgent(
      context: () => _navigatorKey.currentContext,
      connection: () =>
          widget.pairedDesktopPlugin.controller.snapshot.connection,
    );
    _plugins.install(_agent);
    for (final app in widget.remoteApps) {
      _plugins.install(app);
    }
    for (final plugin in _compiledClientPlugins) {
      _plugins.install(plugin);
    }
    _extensions = MobileResourceExtensions(
      market: _localMcpMarket,
      contributors: () => [
        for (final d in _plugins.descriptors)
          if (_plugins.plugin(d.id)
              case final OpenMuseToolContributor contributor)
            (id: d.id, plugin: contributor),
      ],
      approve: _approveExtension,
    );
    _extensionIdentity =
        widget.authenticationPlugin.authentication.snapshot.identity?.subject;
    _extensionGrant =
        widget.pairedDesktopPlugin.controller.snapshot.connection?.grantRef;
    widget.authenticationPlugin.authentication.addListener(
      _extensionScopeChanged,
    );
    widget.pairedDesktopPlugin.controller.addListener(_extensionScopeChanged);
    unawaited(_syncPairedMcpApps());
    final speech = widget.speechInputPlugin;
    final market = widget.mobileMarketPlugin;
    if (speech != null) _plugins.install(speech);
    if (market != null) _plugins.install(market);
    market?.store.addListener(_onMobileMarketChanged);
    _onMobileMarketChanged();
    unawaited(() async {
      await _plugins.activate(widget.authenticationPlugin.descriptor.id);
      if (speech != null) await _plugins.activate(speech.descriptor.id);
      if (market != null) await _plugins.activate(market.descriptor.id);
      await _plugins.activate(_workbench.descriptor.id);
      for (final app in widget.remoteApps) {
        await _plugins.activate(app.descriptor.id);
      }
      if (market == null ||
          await market.builtInPreferences.isEnabled(
            _scheduledTasks.descriptor.id,
          )) {
        await _plugins.activate(_scheduledTasks.descriptor.id);
      }
      if (market == null ||
          await market.builtInPreferences.isEnabled(
            _workspaceFiles.descriptor.id,
          )) {
        await _plugins.activate(_workspaceFiles.descriptor.id);
      }
      await _plugins.activate(widget.cloudWorkspacePlugin.descriptor.id);
      await _plugins.activate(widget.pairedDesktopPlugin.descriptor.id);
      for (final plugin in _compiledClientPlugins) {
        if (market == null ||
            !mobilePluginCanBeManaged(plugin) ||
            await market.builtInPreferences.isEnabled(plugin.descriptor.id)) {
          await _plugins.activate(plugin.descriptor.id);
        }
      }
    }());
  }

  @override
  void didChangeLocales(List<Locale>? locales) => _locale.updateSystemLocales(
    (locales ?? []).map((v) => v.toLanguageTag()),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.mobileMarketPlugin?.store.removeListener(_onMobileMarketChanged);
    widget.authenticationPlugin.authentication.removeListener(
      _extensionScopeChanged,
    );
    widget.pairedDesktopPlugin.controller.removeListener(
      _extensionScopeChanged,
    );
    _extensions.dispose();
    unawaited(_agent.deactivate());
    unawaited(
      _marketSync
          .then(
            (_) => Future.wait([
              _plugins.deactivate(widget.cloudWorkspacePlugin.descriptor.id),
              _plugins.deactivate(widget.pairedDesktopPlugin.descriptor.id),
              _plugins.deactivate(widget.authenticationPlugin.descriptor.id),
              if (widget.speechInputPlugin case final speech?)
                _plugins.deactivate(speech.descriptor.id),
              if (widget.mobileMarketPlugin case final market?)
                _plugins.deactivate(market.descriptor.id),
              for (final id in _registeredMobilePlugins)
                _plugins.deactivate(id),
              _plugins.deactivate(_scheduledTasks.descriptor.id),
              _plugins.deactivate(_workspaceFiles.descriptor.id),
              _plugins.deactivate(_workbench.descriptor.id),
              for (final plugin in _compiledClientPlugins)
                _plugins.deactivate(plugin.descriptor.id),
            ]),
          )
          .whenComplete(() {
            _scheduledTasks.dispose();
            _workspaceFiles.dispose();
            for (final id in _registeredMobilePlugins) {
              final plugin = _plugins.plugin(id);
              if (plugin is OpenMuseWebViewInstalledPlugin) plugin.dispose();
            }
            _plugins.dispose();
            widget.smartDocuments?.dispose();
          }),
    );
    _editorAgent.dispose();
    _locale.dispose();
    widget.updates?.dispose();
    super.dispose();
  }

  void _onMobileMarketChanged() {
    _marketSync = _marketSync
        .then((_) async {
          final store = widget.mobileMarketPlugin?.store;
          if (store == null) return;
          final current = {
            for (final bundle in store.installedBundles) bundle.id: bundle,
          };
          for (final stale in _registeredMobilePlugins.difference(
            current.keys.toSet(),
          )) {
            final removed = _plugins.plugin(stale);
            await _plugins.uninstall(stale);
            if (removed is OpenMuseWebViewInstalledPlugin) removed.dispose();
            _registeredMobilePlugins.remove(stale);
          }
          for (final bundle in current.values) {
            final existing = _plugins.plugin(bundle.id);
            if (existing != null &&
                (existing.descriptor.version != bundle.version ||
                    (bundle.isWebView !=
                        (existing is OpenMuseWebViewInstalledPlugin)))) {
              await _plugins.uninstall(bundle.id);
              if (existing is OpenMuseWebViewInstalledPlugin) {
                existing.dispose();
              }
              _registeredMobilePlugins.remove(bundle.id);
            }
            if (!_registeredMobilePlugins.contains(bundle.id)) {
              _plugins.install(
                bundle.isWebView
                    ? OpenMuseWebViewInstalledPlugin(
                        bundle,
                        bundle.manifest.name,
                      )
                    : OpenMuseQuickJsInstalledPlugin(bundle, bundle.id),
              );
              _registeredMobilePlugins.add(bundle.id);
            }
            if (store.isEnabled(bundle.id)) {
              await _plugins.activate(bundle.id);
            } else {
              await _plugins.deactivate(bundle.id);
            }
          }
        })
        .catchError((Object error, StackTrace stack) {
          debugPrint('Mobile plugin registry sync failed: $error\n$stack');
        });
  }

  Future<RemoteMcpMarket> _localMcpMarket() async {
    final provider = widget.mobileMarketPlugin?.registryProviders?.selected;
    if (provider == null) {
      throw StateError('No MCP Registry provider is configured');
    }
    final support = await getApplicationSupportDirectory();
    return RemoteMcpMarket(
      provider,
      File('${support.path}/mcp-remote-installations.json'),
      allowedPackages: widget.mobileMarketPlugin?.allowedMcpPackages,
      allowedRemoteServers:
          widget.mobileMarketPlugin?.allowedMcpRemoteServers ?? const {},
    );
  }

  Future<bool> _openWorkspaceResource(
    OpenMuseResource resource,
    Future<Map<String, Object?>> Function() read,
    ValueChanged<String> reportStep, {
    Future<void> Function(Uint8List)? onSave,
  }) async {
    final localeStrings = _locale.strings;

    final payload = await read();
    if (payload['bytes'] is! Uint8List) {
      throw FormatException(
        (localeStrings.mobileUnableToReadTheFile8c868ffb()),
      );
    }
    final bytes = payload['bytes'] as Uint8List;
    if (bytes.length > 64 * 1024 * 1024) {
      throw FormatException(
        (localeStrings.mobileTheFileExceedsThe64MibLimitAd41f580()),
      );
    }
    final mediaType =
        ((payload['mediaType'] as String?) ??
                resource.mediaType ??
                'application/octet-stream')
            .split(';')
            .first
            .trim()
            .toLowerCase();
    resource = OpenMuseResource(
      uri: resource.uri,
      displayName: resource.displayName,
      mediaType: mediaType,
      reference: resource.reference,
    );
    reportStep((localeStrings.mobileFindingAnInstalledEditor78027f4d()));
    // Built-in previews do not depend on a market account or a remote editor.
    if (onSave == null &&
        (_fileViewer.canPreviewText(resource) ||
            _fileViewer.descriptor.editors[2].accepts(resource))) {
      return _openFileViewer(resource, bytes, reportStep);
    }
    final market = await _localMcpMarket();
    final candidates = <RemoteMcpEntry>[];
    for (final entry in await market.installedEntries()) {
      if (!market.hasOfflineUi(entry) &&
          !market.nativeMediaTypes.containsKey(entry.name)) {
        continue;
      }
      final types = await market.resourceMediaTypes(entry);
      if (resource.mediaType != null && types.contains(resource.mediaType)) {
        candidates.add(entry);
      }
    }
    final navigationContext = _navigatorKey.currentContext;
    if (navigationContext == null || !navigationContext.mounted) return false;
    RemoteMcpEntry? editor;
    final saved = await const FlutterSecureValueStore().read(
      'openmuse.mobile.default-editor.${resource.extension}',
    );
    if (!navigationContext.mounted) return false;
    for (final candidate in candidates) {
      if (candidate.name == saved) editor = candidate;
    }
    if (editor == null && candidates.length == 1) editor = candidates.single;
    if (editor == null && candidates.length > 1) {
      editor = await showDialog<RemoteMcpEntry>(
        context: navigationContext,
        builder: (dialog) => AlertDialog(
          title: Text(
            (localeStrings.mobileWhichEditorShouldOpenBd34ddac(
              value1: resource.displayName,
            )),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final candidate in candidates)
                ListTile(
                  title: Text(candidate.title),
                  onTap: () => Navigator.pop(dialog, candidate),
                  trailing: IconButton(
                    tooltip: (localeStrings
                        .mobileSetAsTheDefaultEditor310a2582()),
                    icon: const Icon(Icons.push_pin_outlined),
                    onPressed: () async {
                      await const FlutterSecureValueStore().write(
                        'openmuse.mobile.default-editor.${resource.extension}',
                        candidate.name,
                      );
                      if (dialog.mounted) Navigator.pop(dialog, candidate);
                    },
                  ),
                ),
            ],
          ),
        ),
      );
      if (editor == null) return false;
    }
    if (editor == null) {
      return _openFileViewer(resource, bytes, reportStep);
    }
    reportStep((localeStrings.mobilePreparingTheLocalEditor139ca003()));
    final appHtml = await market.mcpAppDocument(editor);
    final browserPermissions = await market.mcpAppBrowserPermissions(editor);
    if (!mounted) return false;
    reportStep((localeStrings.mobileOpeningTheLocalEditor59b2af8c()));
    await _navigatorKey.currentState?.push<void>(
      MaterialPageRoute(
        settings: const RouteSettings(name: openMuseResourceRouteName),
        builder: (_) => RemoteMcpOfflineAppPage(
          title: resource.displayName,
          digest: editor!.packageSha256!.toLowerCase(),
          fileName: resource.displayName,
          mediaType: mediaType,
          fileBytes: bytes,
          onSave: onSave,
          appHtml: appHtml,
          browserPermissions: browserPermissions,
        ),
      ),
    );
    return true;
  }

  Future<bool> _openFileViewer(
    OpenMuseResource resource,
    Uint8List bytes,
    ValueChanged<String> reportStep,
  ) async {
    final navigator = _navigatorKey.currentState;
    if (navigator == null || !mounted) return false;
    await _plugins.activate(_fileViewer.descriptor.id);
    reportStep(_locale.strings.mobileOpeningTheLocalEditor59b2af8c());
    return openMobileFileViewer(
      navigator: navigator,
      plugin: _fileViewer,
      resource: resource,
      bytes: bytes,
      cacheRoot: await getTemporaryDirectory(),
    );
  }

  Future<void> _getUpdate(OpenMuseRelease release) async {
    await launchUrl(release.downloadUri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _locale,
    builder: (context, _) => OpenMuseUiLocaleScope(
      controller: _locale,
      child: MaterialApp(
        navigatorKey: _navigatorKey,
        debugShowCheckedModeBanner: false,
        title: 'OpenMuse',
        locale: _locale.locale,
        theme: workBuddyTheme(brightness: Brightness.light),
        darkTheme: workBuddyTheme(brightness: Brightness.dark),
        themeMode: _themeMode,
        localizationsDelegates: [
          OpenMuseStringsDelegate(_locale.catalog),
          ...OpenMuseAuthLocalizations.localizationsDelegates,
        ],
        supportedLocales: _locale.supportedLocales,
        builder: (context, child) => AiContentReportScope(
          client: _contentReports,
          child: MobileResourceExtensionLayer(
            controller: _extensions,
            child: OpenMuseRuntimeNotice(
              child: LegacyPluginNotice(
                store: widget.mobileMarketPlugin?.store,
                child: ValueListenableBuilder<bool>(
                  valueListenable: _editorAgent,
                  child: child ?? const SizedBox.shrink(),
                  builder: (_, enabled, navigator) =>
                      MobileEditorPolicy(enabled: enabled, child: navigator!),
                ),
              ),
            ),
          ),
        ),
        home: OpenMuseStartupUpdatePrompt(
          controller: widget.updates,
          onUpdate: _getUpdate,
          child: _MobileEntry(
            plugin: widget.authenticationPlugin,
            child: _WorkBuddyHost(
              editorAgent: _editorAgent,
              runtime: widget.runtime,
              welcomeRegion:
                  (widget.runtime?.client.current.json['scope']
                          as Map?)?['dataRegion']
                      as String? ??
                  'us',
              plugins: _plugins,
              canOpenResource: (record) async {
                final market = await _localMcpMarket();
                for (final entry in await market.installedEntries()) {
                  if ((market.hasOfflineUi(entry) ||
                          market.nativeMediaTypes.containsKey(entry.name)) &&
                      (await market.resourceMediaTypes(
                        entry,
                      )).contains(record.mediaType)) {
                    return true;
                  }
                }
                return false;
              },
              openResource: (record, bytes, save) => _openWorkspaceResource(
                OpenMuseResource(
                  uri: Uri(scheme: 'resource', path: '/${record.name}'),
                  displayName: record.name,
                  mediaType: record.mediaType,
                  reference: record.reference(),
                ),
                () async => {
                  'bytes': Uint8List.fromList(bytes),
                  'mediaType': record.mediaType,
                },
                (_) {},
                onSave: save,
              ),
              themeMode: _themeMode,
              onThemeMode: _setThemeMode,
              authentication: widget.authenticationPlugin.authentication,
              cloudLabel: widget.authenticationPlugin.cloudLabel,
              cloudService: widget.cloudWorkspacePlugin.service,
              refreshWorkspaces: widget.cloudWorkspacePlugin.controller.refresh,
              networkGuard: widget.runtime?.checkNetwork,
              smartDocuments: widget.smartDocuments,
              pairedDesktop: widget.pairedDesktopPlugin.controller,
              speechRecognition: widget.speechInputPlugin,
              officeEngine: widget.officeEngine,
              debugSpeechSource: widget.debugSpeechSource,
              mobileMarketPlugin: widget.mobileMarketPlugin,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Skipping the welcome screen stays local. It must not manufacture a cloud
/// identity or prevent a later login from the profile page.
/// Restrict both native and sandboxed editors above the navigator so open
/// resources receive a policy change without losing their editing session.
final class MobileEditorPolicy extends StatelessWidget {
  const MobileEditorPolicy({
    super.key,
    required this.enabled,
    required this.child,
  });
  final bool enabled;
  final Widget child;
  // MCP feature keys use the installed plugin ID as a dotted namespace.
  static final _slidesPolicy = Set<String>.unmodifiable(<String>{
    "${bundledSlidesEntry.name.replaceAll('/', '.')}.agent.enabled",
  });
  @override
  Widget build(BuildContext context) => SmartDocumentAgentScope(
    enabled: enabled,
    child: McpDisabledFeatures(
      keys: enabled ? const {} : _slidesPolicy,
      child: child,
    ),
  );
}

final class _MobileEntry extends StatefulWidget {
  const _MobileEntry({required this.plugin, required this.child});
  final OpenMuseGoTruePlugin plugin;
  final Widget child;
  @override
  State<_MobileEntry> createState() => _MobileEntryState();
}

final class _MobileEntryState extends State<_MobileEntry> {
  bool _skipped = false;
  @override
  Widget build(BuildContext context) {
    final plugin = widget.plugin;
    if (!plugin.mobileLayout || _skipped) return widget.child;
    return ListenableBuilder(
      listenable: plugin.authentication,
      builder: (context, _) {
        final snapshot = plugin.authentication.snapshot;
        if (snapshot.isAuthenticated) return widget.child;
        if (snapshot.phase == OpenMuseAuthenticationPhase.restoring) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final config = RuntimeConfigScope.maybeOf(context);
        final locale = stringsOf(context).locale;
        return OpenMuseLoginScreen(
          mobileLayout: true,
          authentication: plugin.authentication,
          termsUri:
              config?.linkUri(LinkId.terms, locale: locale) ?? plugin.termsUri,
          privacyUri:
              config?.linkUri(LinkId.privacy, locale: locale) ??
              plugin.privacyUri,
          onAnonymous: () => setState(() => _skipped = true),
        );
      },
    );
  }
}

final class _WorkBuddyHost extends StatefulWidget {
  final ValueNotifier<bool> editorAgent;
  const _WorkBuddyHost({
    required this.editorAgent,
    required this.plugins,
    this.welcomeRegion = 'us',
    this.runtime,
    this.canOpenResource,
    this.openResource,
    required this.themeMode,
    required this.onThemeMode,
    required this.authentication,
    required this.cloudService,
    required this.refreshWorkspaces,
    this.networkGuard,
    this.smartDocuments,
    required this.pairedDesktop,
    this.speechRecognition,
    this.cloudLabel,
    this.officeEngine,
    this.debugSpeechSource,
    this.mobileMarketPlugin,
  });

  final OpenMuseAuthenticationController authentication;
  final VoidCallback? networkGuard;
  final OpenMusePluginRegistry plugins;
  final String welcomeRegion;
  final OpenMuseClientRuntime? runtime;
  final Future<bool> Function(ResourceRecord)? canOpenResource;
  final Future<bool> Function(
    ResourceRecord,
    List<int>,
    Future<void> Function(Uint8List)?,
  )?
  openResource;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeMode;
  final String? cloudLabel;
  final AppFlowyCloudWorkspaceService cloudService;
  final Future<void> Function() refreshWorkspaces;
  final AppFlowyDocumentWorkspace? smartDocuments;
  final PairedDesktopMobileController pairedDesktop;
  final SpeechRecognitionPort? speechRecognition;
  final OfficeEnginePort? officeEngine;
  final SpeechAudioSource? debugSpeechSource;
  final OpenMuseMobilePluginMarket? mobileMarketPlugin;

  @override
  State<_WorkBuddyHost> createState() => _WorkBuddyHostState();
}

final class _WorkBuddyHostState extends State<_WorkBuddyHost>
    with WidgetsBindingObserver {
  WorkBuddyController _buddy = WorkBuddyController();
  TaskConversationGate? _gate;
  void _attachGate() {
    _gate?.dispose();
    final runtime = widget.runtime;
    if (runtime == null) {
      _syncEditorAgent(!kReleaseMode);
      if (kReleaseMode) _buddy.setTasksEnabled(false);
      return;
    }
    final subject = _accountSubject;
    _gate = TaskConversationGate(
      runtime,
      subject == localAnonymousUserId ? null : subject,
      () => widget.authentication.accessToken(),
      (enabled) {
        if (!mounted) return;
        _syncEditorAgent(widget.welcomeRegion == 'us' || enabled);
        if (_buddy.tasksEnabled == enabled) return;
        setState(() => _buddy.setTasksEnabled(enabled));
      },
    )..start();
  }

  // The initial decision can arrive while the navigator is being built.
  void _syncEditorAgent(bool enabled) {
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      final gate = _gate;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(gate, _gate)) {
          widget.editorAgent.value = enabled;
        }
      });
    } else {
      widget.editorAgent.value = enabled;
    }
  }

  String? _accountSubject;
  final AcceptanceDesktop? _acceptance = debugAcceptanceDesktop();
  late OpenMuseHostComposition _composition;
  NativeResourceCenter? _resources;
  Object? _resourceFailure;
  int _resourceEpoch = 0;
  Future<void> _resourceWork = Future.value();
  Future<void> _openResources() async {
    final epoch = ++_resourceEpoch,
        scope = _accountSubject ?? 'signed-out-local';
    final previous = _resources;
    _resources = null;
    _resourceFailure = null;
    if (mounted) setState(() {});
    final work = _resourceWork.catchError((Object _) {}).then((_) async {
      await previous?.close();
      if (!mounted || epoch != _resourceEpoch) return;
      try {
        const values = FlutterSecureValueStore();
        var device = await values.read('openmuse.resource.device.v1');
        if (device == null) {
          device = opaqueResourceId('mobile');
          await values.write('openmuse.resource.device.v1', device);
        }
        late NativeResourceCenter resources;
        resources = await NativeResourceCenter.open(
          seedWelcomeResources: true,
          welcomeRegion: widget.welcomeRegion,
          scope: scope,
          deviceRef: device,
          deviceLabel: Platform.isIOS ? 'iPhone' : 'Android',
          registry: widget.plugins,
          canOpenLegacy: widget.canOpenResource,
          openLegacy: widget.openResource == null
              ? null
              : (record, bytes) async {
                  final provider = resources.hub.provider(record.identity);
                  var current = record;
                  final editable =
                      provider.available &&
                      provider.source.canEdit &&
                      !record.readOnly;
                  if (!editable) {
                    return widget.openResource!(record, bytes, null);
                  }
                  return widget.openResource!(record, bytes, (content) async {
                    final updated = await provider.commit(
                      current.identity.resource,
                      current.version,
                      content,
                      resourceOperationKey('legacy-editor-save'),
                      resources.hub.access(
                        'legacy-editor-save',
                        operations: {ResourceOperation.edit},
                        resourceKeys: {record.identity.key},
                      ),
                    );
                    current = updated;
                    await resources.hub.refreshRecord(updated);
                  });
                },
        );
        if (!mounted || epoch != _resourceEpoch) {
          await resources.close();
          return;
        }
        resources.controller.presentEditor = (presentation) async {
          if (!mounted || epoch != _resourceEpoch) {
            throw const ResourceFailure('RESOURCE_SESSION_CLOSED');
          }
          final id = presentation.session.record.identity;
          if (id.source != widget.smartDocuments?.sourceId ||
              id.mount != 'pages') {
            return presentResourceEditor(
              context,
              resources.controller,
              presentation,
            );
          }
          final access = CloudDocumentAccess(
            widget.cloudService,
            id.workspace,
            id.resource,
          );
          ResourceEditorSession? viewer;
          try {
            final permission = await access.read();
            if (!mounted ||
                epoch != _resourceEpoch ||
                !presentation.session.isActive) {
              return;
            }
            if (permission == DocumentPermission.denied) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                SnackBar(
                  content: Text(
                    stringsOf(context).resourcecenterSharedChanged(),
                  ),
                ),
              );
              return;
            }
            if (permission == DocumentPermission.readOnly &&
                presentation.session.allowEditing) {
              viewer = resources.controller.createEditorSession(
                presentation.session.opened,
                presentation.choice,
                readOnly: true,
              );
              presentation = ResourceEditorPresentation(
                presentation.choice,
                viewer,
              );
            }
            await presentResourceEditor(
              context,
              resources.controller,
              presentation,
              accessRevoked: access.revoked(permission),
            );
          } on CloudServiceException {
            if (mounted && epoch == _resourceEpoch) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                SnackBar(
                  content: Text(
                    stringsOf(context).resourcecenterSharedOpenError(),
                  ),
                ),
              );
            }
          } finally {
            viewer?.dispose();
            if (mounted && epoch == _resourceEpoch) {
              unawaited(widget.refreshWorkspaces());
            }
          }
        };
        widget.smartDocuments?.attach(resources.controller);
        setState(() {
          _resources = resources;
          _resourceFailure = null;
        });
        _resourcePairChanged();
      } on Object catch (error) {
        if (mounted && epoch == _resourceEpoch) {
          setState(() => _resourceFailure = error);
        }
      }
    });
    _resourceWork = work;
    await work;
  }

  void _resourcePairChanged() {
    final resources = _resources;
    if (resources == null) return;
    final connection = widget.pairedDesktop.snapshot.connection;
    if (connection == null) {
      unawaited(resources.disconnect());
      return;
    }
    final origin = Uri.parse(connection.session.origin);
    unawaited(
      resources
          .connect(
            key: connection.grantRef,
            peerRef: connection.deviceRef,
            endpoint: origin.resolve('/openmuse/resource-center/v1'),
            headers: () => {
              HttpHeaders.cookieHeader:
                  'OpenMuse-Paired=${connection.grantRef}',
            },
            allowPrivateNetwork:
                connection.session.allowInsecurePrivateNetworkForTesting,
          )
          .catchError((Object error) {
            if (mounted) {
              debugPrint(
                'Resource peer unavailable: ${error is ResourceFailure ? error.code : error.runtimeType}',
              );
            }
          }),
    );
  }

  @override
  void initState() {
    super.initState();
    _accountSubject = widget.authentication.snapshot.identity?.subject;
    _attachGate();
    widget.pairedDesktop.addListener(_resourcePairChanged);
    unawaited(_openResources());
    WidgetsBinding.instance.addObserver(this);
    widget.authentication.addListener(_onAuth);
    widget.mobileMarketPlugin?.store.addListener(_onMarketStoreChanged);
    _recompose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _buddy.attachStrings(stringsOf(context));
    _recompose();
  }

  @override
  void didUpdateWidget(covariant _WorkBuddyHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.authentication != widget.authentication) {
      oldWidget.authentication.removeListener(_onAuth);
      widget.authentication.addListener(_onAuth);
    }
    if (oldWidget.runtime != widget.runtime ||
        oldWidget.authentication != widget.authentication) {
      _attachGate();
    }
    if (oldWidget.mobileMarketPlugin?.store !=
        widget.mobileMarketPlugin?.store) {
      oldWidget.mobileMarketPlugin?.store.removeListener(_onMarketStoreChanged);
      widget.mobileMarketPlugin?.store.addListener(_onMarketStoreChanged);
    }
    _recompose();
  }

  void _onMarketStoreChanged() {
    if (mounted) setState(_recompose);
  }

  void _onAuth() {
    if (!mounted) return;
    final subject = widget.authentication.snapshot.identity?.subject;
    if (subject != _accountSubject) {
      final previous = _buddy;
      _buddy = WorkBuddyController(strings: stringsOf(context));
      _accountSubject = subject;
      _attachGate();
      unawaited(_openResources());
      widget.pairedDesktop.disconnect();
      WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
    setState(_recompose);
  }

  void _recompose() {
    final identity = widget.authentication.snapshot.identity;
    _composition = connectedCloudMobileComposition(
      strings: _buddy.strings,
      session: identity == null
          ? const MobileAccountSession.signedOut()
          : MobileAccountSession.authenticated(
              identity.contactLabel ??
                  _buddy.strings.format('auth.accountSectionTitle'),
            ),
      apiOrigin: widget.cloudService.baseUri,
      accessToken: () => widget.authentication.accessToken(),
      refreshAccessToken: () =>
          widget.authentication.accessToken(forceRefresh: true),
      service: widget.cloudService,
      officeEngine: widget.officeEngine,
      pluginStore: widget.mobileMarketPlugin?.store,
      pairedDesktop: widget.pairedDesktop,
      onSignOut: widget.authentication.signOut,
    );
  }

  Future<void> _deleteAccount() async {
    final auth = widget.authentication;
    final subject = auth.snapshot.identity?.subject;
    final strings = stringsOf(context);
    if (subject == null || subject.isEmpty) {
      throw AccountDeletionException(
        strings.mobileYourSessionHasExpiredSignInAgainAnd9fd9856b(),
      );
    }
    bool stillCurrent() =>
        mounted &&
        identical(widget.authentication, auth) &&
        auth.snapshot.identity?.subject == subject;
    final origin = widget.cloudService.baseUri;
    final guard = widget.networkGuard;
    final reports = AiContentReportScope.maybeOf(context);
    if (reports != null) {
      try {
        await reports.eraseForAccount(account: subject);
      } on AiReportFailure {
        throw AccountDeletionException(strings.commonAiReportDeleteFailed());
      }
    }
    await deleteOpenMuseAccount(
      strings: strings,
      cloudOrigin: origin,
      accessToken: auth.accessToken,
      isCurrentAccount: stillCurrent,
      networkGuard: guard,
    );
    if (stillCurrent()) await auth.signOut();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.authentication.removeListener(_onAuth);
    widget.mobileMarketPlugin?.store.removeListener(_onMarketStoreChanged);
    widget.pairedDesktop.removeListener(_resourcePairChanged);
    _resourceEpoch++;
    final resources = _resources;
    unawaited(
      _resourceWork.catchError((Object _) {}).then((_) async {
        await resources?.close();
      }),
    );
    _gate?.dispose();
    _buddy.dispose();
    _acceptance?.controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_gate?.refresh());
      unawaited(widget.pairedDesktop.directory?.reconcile());
      _resourcePairChanged();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_resources?.disconnect());
    }
  }

  @override
  Widget build(BuildContext context) => ResourceLinkRouting(
    tryLocate: (locator) async {
      final center = _resources;
      if (center == null) {
        showResourceError(context, const ResourceFailure('SOURCE_UNAVAILABLE'));
        return false;
      }
      return openResourceLocator(context, center.controller, locator);
    },
    open: (uri) async {
      final center = _resources;
      if (center == null) return;
      try {
        await openResourcePage(
          context,
          center.controller,
          ResourceReference.fromUri(uri),
        );
      } on Object catch (error) {
        if (context.mounted) showResourceError(context, error);
      }
    },
    child: WorkBuddyShell(
      configGate: developerConfigBuild ? _gate : null,
      key: ValueKey(
        'workbuddy.${_buddy.tasksEnabled}.${_accountSubject ?? 'signed-out'}',
      ),
      controller: _buddy,
      pluginRegistry: widget.plugins,
      resources: _resources,
      resourceFailure: _resourceFailure,
      onRetryResources: () => unawaited(_openResources()),
      themeMode: widget.themeMode,
      onThemeMode: widget.onThemeMode,
      authentication: widget.authentication,
      pairedDesktop: widget.pairedDesktop,
      deviceSelectionStore: const FlutterSecureValueStore(),
      catalog: _composition.workspaceCatalog,
      remoteAgentEndpoint:
          _buddy.tasksEnabled && _mobileCloudEnabled && _accountSubject != null
          ? RemoteAgentEndpoint(
              widget.cloudService.baseUri,
              widget.authentication.accessToken,
              networkGuard: widget.networkGuard,
            )
          : null,
      speechRecognition: widget.speechRecognition,
      debugSpeechSource: widget.debugSpeechSource,
      remoteWorkbench: _acceptance?.controller,
      mobileMarketPlugin: widget.mobileMarketPlugin,
      cloudLabel: widget.cloudLabel,
      onSignOut: widget.authentication.signOut,
      onDeleteAccount: _deleteAccount,
    ),
  );
}

/// Composition entry used by the login/bootstrap layer after it has obtained
/// an account session and a short-lived access-token provider. No credential is
/// compiled into the Mobile artifact or stored by the Cloud adapter.
OpenMuseHostComposition connectedCloudMobileComposition({
  OpenMuseStrings? strings,
  required OpenMuseSessionPort session,
  required Uri apiOrigin,
  required AccessTokenProvider accessToken,
  RefreshAccessTokenProvider? refreshAccessToken,
  String deviceId = 'mobile.openmuse',
  bool allowHttpForTesting = false,
  AppFlowyCloudWorkspaceService? service,
  OfficeEnginePort? officeEngine,
  MobilePluginStore? pluginStore,
  PairedDesktopMobileController? pairedDesktop,
  Future<void> Function()? onSignOut,
}) {
  final cloud =
      service ??
      AppFlowyCloudWorkspaceService(
        baseUri: apiOrigin,
        accessToken: accessToken,
        refreshAccessToken: refreshAccessToken,
        deviceId: deviceId,
        allowHttpForTesting: allowHttpForTesting,
      );
  return mobileComposition(
    strings: strings,
    session: session,
    cloudService: cloud,
    dshConnector: cloud,
    resources: cloud,
    resourceCatalog: cloud,
    officeCommits: cloud,
    officeEngine: officeEngine,
    pluginStore: pluginStore,
    pairedDesktop: pairedDesktop,
    onSignOut: onSignOut,
  );
}

OpenMuseHostComposition mobileComposition({
  OpenMuseStrings? strings,
  OpenMuseSessionPort session = const MobileAccountSession.signedOut(),
  CloudWorkspaceService? cloudService,
  DshRuntimeConnector? dshConnector,
  ResourceRangePort? resources,
  CloudResourceCatalogPort? resourceCatalog,
  OfficeResourceCommitPort? officeCommits,
  OfficeEnginePort? officeEngine,
  MobilePluginStore? pluginStore,
  PairedDesktopMobileController? pairedDesktop,
  Future<void> Function()? onSignOut,
}) {
  final legacySharing = MobileAiSharing(null, 'legacy', '');
  final catalog = _MobileCatalogAdapter(
    cloudService,
    pairedDesktop,
    strings: strings,
  );
  return OpenMuseHostComposition(
    platform: OpenMuseHostPlatform.mobile,
    session: session,
    workspaceCatalog: catalog,
    capabilitySnapshot: _MobileCapabilities(
      cloudService != null,
      pairedDesktop != null,
      _supportsFormat(officeEngine, OfficeFormat.word),
      _supportsFormat(officeEngine, OfficeFormat.sheet),
      _supportsFormat(officeEngine, OfficeFormat.slides) &&
          (pluginStore == null || pluginStore.isEnabled('com.openmuse.pptx')),
      _supportsFormat(officeEngine, OfficeFormat.pdf),
    ),
    workspaceBuilder: (context, workspace) {
      if (workspace.placement == WorkspacePlacement.pairedDesktop) {
        final controller = pairedDesktop;
        final connection = controller?.snapshot.connection;
        if (controller == null) {
          return Scaffold(
            body: Center(
              child: Text(
                (stringsOf(
                  context,
                ).mobileThePairedDesktopPluginIsUnavailableD368a69e()),
              ),
            ),
          );
        }
        if (connection == null) {
          return PairedDesktopConnectScreen(controller: controller);
        }
        return PairedDesktopWorkspaceScreen(connection: connection);
      }
      final record = catalog.cloudRecord(workspace.workspaceRef);
      if (record == null ||
          cloudService == null ||
          dshConnector == null ||
          resources == null) {
        return Scaffold(
          appBar: AppBar(title: Text(workspace.title)),
          body: Center(
            child: Text(
              (stringsOf(context).mobileCloudWorkspaceIsNotConnected9de62d6c()),
            ),
          ),
        );
      }
      return CloudWorkspaceScreen(
        sharing: legacySharing,
        record: record,
        service: cloudService,
        connector: dshConnector,
        resources: resources,
        resourceCatalog: resourceCatalog,
        officeEngine: officeEngine,
        pluginStore: pluginStore,
        officeCommits: officeCommits,
      );
    },
    accountDevicesBuilder: pairedDesktop?.directory == null
        ? null
        : (_) => AccountDevicesScreen(controller: pairedDesktop!),
    onSignOut: onSignOut,
  );
}

final class MobileAccountSession implements OpenMuseSessionPort {
  const MobileAccountSession.authenticated(this.accountLabel) : signedIn = true;
  const MobileAccountSession.signedOut()
    : signedIn = false,
      accountLabel = null;
  @override
  final bool signedIn;
  @override
  final String? accountLabel;
}

final class _MobileCatalogAdapter implements WorkspaceCatalogPort {
  _MobileCatalogAdapter(
    this.service,
    this.pairedDesktop, {
    OpenMuseStrings? strings,
  }) : _strings = strings ?? OpenMuseStrings.fallback;
  final OpenMuseStrings _strings;
  final CloudWorkspaceService? service;
  final PairedDesktopMobileController? pairedDesktop;
  final Map<String, CloudWorkspaceRecord> _records = {};

  CloudWorkspaceRecord? cloudRecord(String workspaceRef) =>
      _records[workspaceRef];

  @override
  Future<List<WorkspaceSummary>> listWorkspaces() async {
    final provider = service;
    final values = provider == null
        ? const <CloudWorkspaceRecord>[]
        : await provider.listWorkspaces();
    var sessions = const <DshSessionSummary>[];
    if (provider is DshSessionCatalogPort) {
      try {
        sessions = await (provider as DshSessionCatalogPort).listSessions();
      } on Object {
        // Session presence enriches the catalog but does not own it. A DSH
        // pool outage must not hide otherwise usable Cloud workspaces.
      }
    }
    final runningByWorkspace = {
      for (final session in sessions.where((value) => value.isRunning))
        session.workspaceRef: session.sessionRef,
    };
    _records
      ..clear()
      ..addEntries(values.map((value) => MapEntry(value.workspaceRef, value)));
    final result = values
        .map(
          (value) => WorkspaceSummary(
            workspaceRef: value.workspaceRef,
            title: value.title,
            placement: WorkspacePlacement.cloud,
            writable:
                value.writable &&
                value.storageState == CloudStorageState.available,
            runningSessionRef: runningByWorkspace[value.workspaceRef],
          ),
        )
        .toList(growable: true);
    final paired = pairedDesktop;
    if (paired != null) {
      final connection = paired.snapshot.connection;
      result.add(
        WorkspaceSummary(
          workspaceRef: connection?.workspaceRef ?? 'openmuse.paired.connect',
          title:
              connection?.workspaceTitle ??
              (_strings.mobileConnectToDesktop60b27881()),
          placement: WorkspacePlacement.pairedDesktop,
          writable: false,
          runningSessionRef: connection?.session.sessionRef,
        ),
      );
    }
    return result;
  }
}

final class AccountDevicesScreen extends StatelessWidget {
  const AccountDevicesScreen({super.key, required this.controller});

  final PairedDesktopMobileController controller;

  @override
  Widget build(BuildContext context) {
    final directory = controller.directory;
    return Scaffold(
      appBar: AppBar(
        title: Text((stringsOf(context).mobileAccountDevicesB456d767())),
      ),
      body: directory == null
          ? Center(
              child: Text(
                (stringsOf(
                  context,
                ).mobileTheDeviceDirectoryIsUnavailableF874e876()),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  (stringsOf(context).mobileDevicesOnYourAccountE2737cc7()),
                  style: TextStyle(fontSize: 20),
                ),
                const SizedBox(height: 6),
                Text(
                  (stringsOf(
                    context,
                  ).mobileConnectToAnOnlineDesktopOfflineDevic84faed1b()),
                ),
                const SizedBox(height: 16),
                AccountDeviceList(
                  controller: directory,
                  excludeDeviceRef: controller.requesterDeviceRef,
                  onSelect: (device) => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => PairedDesktopConnectScreen(
                        controller: controller,
                        initialDevice: device,
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

final class PairedDesktopConnectScreen extends StatefulWidget {
  const PairedDesktopConnectScreen({
    super.key,
    required this.controller,
    this.initialDevice,
  });

  final PairedDesktopMobileController controller;
  final AccountDevice? initialDevice;

  @override
  State<PairedDesktopConnectScreen> createState() =>
      _PairedDesktopConnectScreenState();
}

final class _PairedDesktopConnectScreenState
    extends State<PairedDesktopConnectScreen> {
  AccountDevice? _selectedDevice;

  @override
  void initState() {
    super.initState();
    _selectedDevice = widget.initialDevice;
  }

  Future<void> _connect() async {
    final target = _selectedDevice;
    if (target == null) return;
    final connected = await widget.controller.connectDevice(target);
    final connection = widget.controller.snapshot.connection;
    if (connected && connection != null && mounted) {
      await Navigator.of(context).pushReplacement<void, void>(
        MaterialPageRoute(
          builder: (_) => PairedDesktopWorkspaceScreen(connection: connection),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text((stringsOf(context).mobileChooseAComputer7f4e6ff3())),
    ),
    body: ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final snapshot = widget.controller.snapshot;
        return ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Icon(Icons.devices_outlined, size: 48),
            const SizedBox(height: 18),
            Text(
              (stringsOf(
                context,
              ).mobileChooseAnOnlineComputerSignedInToThe0a48865d()),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 18),
            if (widget.controller.directory case final directory?)
              AccountDeviceList(
                controller: directory,
                excludeDeviceRef: widget.controller.requesterDeviceRef,
                selectedDeviceRef: _selectedDevice?.deviceRef,
                onSelect: (device) => setState(() => _selectedDevice = device),
              ),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const ValueKey('paired-desktop-connect'),
              onPressed: snapshot.connecting || _selectedDevice?.online != true
                  ? null
                  : _connect,
              icon: snapshot.connecting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.arrow_forward),
              label: Text(
                _selectedDevice == null
                    ? (stringsOf(
                        context,
                      ).mobileChooseAnOnlineComputer6c104504())
                    : (stringsOf(context).mobileOpen9cdb481b(
                        value1: _selectedDevice!.displayName,
                      )),
              ),
            ),
            if (snapshot.failureMessage case final message?) ...[
              const SizedBox(height: 16),
              Text(
                message,
                key: const ValueKey('paired-desktop-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        );
      },
    ),
  );
}

final class PairedDesktopWorkspaceScreen extends StatelessWidget {
  const PairedDesktopWorkspaceScreen({super.key, required this.connection});

  final PairedDesktopConnection connection;

  @override
  Widget build(BuildContext context) =>
      NativeDesktopShell(connection: connection);
}

bool _supportsFormat(OfficeEnginePort? engine, OfficeFormat format) {
  if (engine == null) return false;
  if (engine is MultiFormatOfficeEngine) return engine.formats.contains(format);
  return format == OfficeFormat.word;
}

final class _MobileCapabilities implements CapabilitySnapshotPort {
  const _MobileCapabilities(
    this.cloudConnected,
    this.pairedDesktopConnected,
    this.docxEngineConnected,
    this.xlsxEngineConnected,
    this.pptxEngineConnected,
    this.pdfEngineConnected,
  );
  final bool cloudConnected;
  final bool pairedDesktopConnected;
  final bool docxEngineConnected;
  final bool xlsxEngineConnected;
  final bool pptxEngineConnected;
  final bool pdfEngineConnected;
  @override
  Set<String> get capabilities => {
    'resource.viewer',
    if (cloudConnected) 'workspace.cloud',
    if (cloudConnected) 'dsh.remote',
    if (pairedDesktopConnected) 'workspace.paired',
    if (pairedDesktopConnected) 'dsh.paired',
    if (docxEngineConnected) 'office.docx.engine',
    if (xlsxEngineConnected) 'office.xlsx.engine',
    if (pptxEngineConnected) 'office.pptx.engine',
    if (pdfEngineConnected) 'office.pdf.engine',
  };
}

final class CloudWorkspaceScreen extends StatefulWidget {
  const CloudWorkspaceScreen({
    this.sharing,
    super.key,
    required this.record,
    required this.service,
    required this.connector,
    required this.resources,
    this.resourceCatalog,
    this.officeEngine,
    this.pluginStore,
    this.officeCommits,
  });
  final MobileAiSharing? sharing;
  final CloudWorkspaceRecord record;
  final CloudWorkspaceService service;
  final DshRuntimeConnector connector;
  final ResourceRangePort resources;
  final CloudResourceCatalogPort? resourceCatalog;
  final OfficeEnginePort? officeEngine;
  final MobilePluginStore? pluginStore;
  final OfficeResourceCommitPort? officeCommits;

  @override
  State<CloudWorkspaceScreen> createState() => _CloudWorkspaceScreenState();
}

final class _CloudWorkspaceScreenState extends State<CloudWorkspaceScreen> {
  late final _sharing = widget.sharing ?? MobileAiSharing(null, 'legacy', '');
  late final CloudWorkspaceCoordinator coordinator;
  late final Future<List<CloudResourceRecord>> opening;

  @override
  void initState() {
    super.initState();
    widget.pluginStore?.addListener(_onPluginStoreChanged);
    coordinator = CloudWorkspaceCoordinator(
      service: widget.service,
      connector: widget.connector,
      resources: widget.resources,
    );
    opening = coordinator.select(widget.record).then((_) {
      final catalog = widget.resourceCatalog;
      if (catalog == null) return const <CloudResourceRecord>[];
      return catalog.listResources(
        workspaceRef: widget.record.workspaceRef,
        revision: widget.record.revision,
        generation: coordinator.flow.generation,
      );
    });
  }

  void _onPluginStoreChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.pluginStore?.removeListener(_onPluginStoreChanged);
    super.dispose();
  }

  bool get _pptxPluginEnabled =>
      widget.pluginStore == null ||
      widget.pluginStore!.isEnabled('com.openmuse.pptx');

  bool _isDocx(CloudResourceRecord value) =>
      value.mediaType ==
          'application/vnd.openxmlformats-officedocument.wordprocessingml.document' ||
      value.mediaType == 'application/docx';

  bool _isXlsx(CloudResourceRecord value) =>
      value.mediaType ==
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' ||
      value.mediaType == 'application/xlsx';

  bool _isPptx(CloudResourceRecord value) =>
      value.mediaType ==
          'application/vnd.openxmlformats-officedocument.presentationml.presentation' ||
      value.mediaType == 'application/pptx';

  bool _isPdf(CloudResourceRecord value) =>
      value.mediaType == 'application/pdf';

  // Cloud resources must use the injected engine and revision transaction.
  // The standalone product screens save local copies and are used only by the
  // local-file entry points, not for cloud writes.
  Future<void> _openPdf(CloudResourceRecord resource) =>
      _openViewer(resource, OfficeFormat.pdf);

  Future<void> _openSpreadsheet(CloudResourceRecord resource) =>
      _openViewer(resource, OfficeFormat.sheet);

  Future<void> _openDocx(CloudResourceRecord resource) async {
    final localeStrings = stringsOf(context);

    final engine = widget.officeEngine;
    final commits = widget.officeCommits;
    if (engine == null || commits == null || !_isDocx(resource)) return;
    try {
      final generation = coordinator.flow.generation;
      final handle = await widget.service.issueResourceHandle(
        workspaceRef: widget.record.workspaceRef,
        resourceRef: resource.resourceRef,
        revision: resource.revision,
        audience: 'openmuse-mobile-office',
        generation: generation,
      );
      if (!mounted ||
          handle.resourceRef != resource.resourceRef ||
          handle.revision != resource.revision ||
          handle.generation != generation) {
        throw StateError('late or cross-resource Office handle');
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => DocxEditorScreen(
            title: resource.title,
            handle: handle,
            engine: engine,
            ranges: widget.resources,
            commits: commits,
            generation: generation,
            nowMs: () => DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text((localeStrings.mobileUnableToOpenDocxE1967d9f())),
          ),
        );
      }
    }
  }

  Future<void> _openViewer(
    CloudResourceRecord resource,
    OfficeFormat format,
  ) async {
    final localeStrings = stringsOf(context);

    final engine = widget.officeEngine;
    if (engine == null ||
        (format == OfficeFormat.slides && !_pptxPluginEnabled) ||
        (format == OfficeFormat.sheet && !_isXlsx(resource)) ||
        (format == OfficeFormat.slides && !_isPptx(resource)) ||
        (format == OfficeFormat.pdf && !_isPdf(resource))) {
      return;
    }
    try {
      final generation = coordinator.flow.generation;
      final handle = await widget.service.issueResourceHandle(
        workspaceRef: widget.record.workspaceRef,
        resourceRef: resource.resourceRef,
        revision: resource.revision,
        audience: 'openmuse-mobile-office',
        generation: generation,
      );
      if (!mounted ||
          handle.resourceRef != resource.resourceRef ||
          handle.revision != resource.revision ||
          handle.generation != generation) {
        throw StateError('late or cross-resource Office handle');
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => OfficeViewerScreen(
            title: resource.title,
            format: format,
            handle: handle,
            engine: engine,
            ranges: widget.resources,
            generation: generation,
            nowMs: () => DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              (localeStrings.mobileUnableToOpenThisDocumentA6fd0081()),
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.record.title)),
    body: FutureBuilder<List<CloudResourceRecord>>(
      future: opening,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('Cloud Workspace · Degraded'));
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: Text('Cloud Workspace · Queued'));
        }
        final session = coordinator.presentation.session;
        final resources = snapshot.data ?? const <CloudResourceRecord>[];
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'Cloud Workspace · Remote DSH',
              key: ValueKey('workspace-placement'),
            ),
            const SizedBox(height: 8),
            Text('Revision ${coordinator.flow.revision}'),
            Text(
              widget.record.storageState == CloudStorageState.available
                  ? (widget.record.writable
                        ? (stringsOf(
                            context,
                          ).mobileStorageReadAndWrite34cf9652())
                        : (stringsOf(context).mobileStorageReadOnlyE72ee688()))
                  : 'Storage · Unavailable',
            ),
            Text('DSH · ${coordinator.flow.state.name}'),
            if (session != null)
              Text(
                (stringsOf(context).mobileRemoteDshConnectedF83ee6e6()),
                key: const ValueKey('remote-dsh-session'),
              ),
            if (session != null) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const ValueKey('open-remote-dsh'),
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => NativeDshPage(
                      sharing: _sharing,
                      session: session,
                      workspaceTitle: widget.record.title,
                    ),
                  ),
                ),
                icon: const Icon(Icons.auto_awesome_outlined),
                label: Text((stringsOf(context).mobileOpenAssistant018b4e66())),
              ),
            ],
            if (resources.isNotEmpty) const Divider(),
            for (final resource in resources)
              ListTile(
                key: ValueKey('resource-${resource.resourceRef}'),
                title: Text(resource.title),
                subtitle: Text(
                  _isPptx(resource) && !_pptxPluginEnabled
                      ? (stringsOf(
                          context,
                        ).mobileInstallThePptxViewerToOpenThisFile8e07e3cd())
                      : resource.mediaType,
                ),
                enabled:
                    (_isDocx(resource) &&
                        widget.officeEngine != null &&
                        widget.officeCommits != null) ||
                    (_isXlsx(resource) && widget.officeEngine != null) ||
                    (_isPptx(resource) &&
                        widget.officeEngine != null &&
                        _pptxPluginEnabled) ||
                    (_isPdf(resource) && widget.officeEngine != null),
                onTap: () {
                  if (_isXlsx(resource)) {
                    _openSpreadsheet(resource);
                  } else if (_isPptx(resource)) {
                    _openViewer(resource, OfficeFormat.slides);
                  } else if (_isPdf(resource)) {
                    _openPdf(resource);
                  } else {
                    _openDocx(resource);
                  }
                },
              ),
          ],
        );
      },
    ),
  );
}
