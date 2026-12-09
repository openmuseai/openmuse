import 'dart:convert';
import 'resource_reference_bridge.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Counts modal Host routes. WebView2 is parented above Flutter, so modal
/// dialogs need the native view hidden. Menus outside the DSH pane do not.
final class DshNativeOverlay {
  DshNativeOverlay._();

  static final ValueNotifier<int> popupRoutes = ValueNotifier(0);

  static bool get obscured => popupRoutes.value > 0;
}

final class DshPopupRouteObserver extends NavigatorObserver {
  /// A navigator owns its observer; separate Host contexts cannot share one.
  DshPopupRouteObserver();
  DshPopupRouteObserver._();

  static final instance = DshPopupRouteObserver._();
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_coversDsh(route)) {
      DshNativeOverlay.popupRoutes.value++;
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _release(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _release(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _release(oldRoute);
    if (_coversDsh(newRoute)) {
      DshNativeOverlay.popupRoutes.value++;
    }
  }

  void _release(Route<dynamic>? route) {
    if (!_coversDsh(route)) return;
    if (DshNativeOverlay.popupRoutes.value <= 0) return;
    DshNativeOverlay.popupRoutes.value--;
  }

  bool _coversDsh(Route<dynamic>? route) =>
      (route is PopupRoute && route.barrierColor != null) ||
      route?.settings.name == openMuseResourceRouteName ||
      route?.settings.name == 'openmuse.plugin-market';
}

Future<bool> _openCanonicalResource(BuildContext context, Object? raw) async {
  final value = raw is String ? jsonDecode(raw) : raw;
  if (value is Map && value['type'] == 'resource.locator.open') {
    final router = ResourceLinkRouting.maybeOf(context)?.locate;
    if (router == null) throw const ResourceFailure('SOURCE_UNAVAILABLE');
    await router(ResourceLocator.fromJson(value['locator']));
    return true;
  }
  if (value is! Map || value['type'] != 'resource.reference.open') return false;
  final uri = value['uri'];
  if (uri is! String) throw const FormatException('Invalid resource reference');
  ResourceReference.fromUri(uri);
  final router = ResourceLinkRouting.maybeOf(context);
  if (router == null) throw const ResourceFailure('SOURCE_UNAVAILABLE');
  await router.open(uri);
  return true;
}

final class DshResourceOpenMessage {
  const DshResourceOpenMessage({
    required this.path,
    required this.cwd,
    this.line,
  });

  factory DshResourceOpenMessage.parse(Object? raw) {
    final value = raw is String ? jsonDecode(raw) : raw;
    if (value is! Map || value['type'] != 'resource.open') {
      throw const FormatException('无效 DSH 文件打开消息');
    }
    final path = value['path'];
    final cwd = value['cwd'];
    if (path is! String ||
        cwd is! String ||
        path.isEmpty ||
        cwd.isEmpty ||
        path.length > 4096 ||
        cwd.length > 4096) {
      throw const FormatException('无效 DSH 文件路径');
    }
    final line = value['line'];
    return DshResourceOpenMessage(
      path: path,
      cwd: cwd,
      line: line is int && line > 0 ? line : null,
    );
  }

  final String path;
  final String cwd;
  final int? line;
}

String parseDshWorkspaceActivation(Object? raw) {
  final value = raw is String ? jsonDecode(raw) : raw;
  if (value is! Map ||
      value['type'] != 'workspace.activate' ||
      value['path'] is! String ||
      (value['path'] as String).isEmpty ||
      (value['path'] as String).length > 4096) {
    throw const FormatException('无效 DSH 工作区切换消息');
  }
  return value['path'] as String;
}

/// UI-only selection from the authenticated DSH view; never an Agent command.
({String kind, String? id}) parseDshNavigationActivation(Object? raw) {
  final value = raw is String ? jsonDecode(raw) : raw;
  if (value is! Map || value['type'] != 'navigation.activate') {
    throw const FormatException('Invalid DSH navigation');
  }
  final kind = value['kind'];
  final id = value[kind == 'session' ? 'sessionId' : 'panelId'];
  if ((kind != 'session' && kind != 'panel') ||
      (id != null && (id is! String || id.isEmpty || id.length > 256)) ||
      (kind == 'session' && id == null)) {
    throw const FormatException('Invalid DSH navigation target');
  }
  return (kind: kind as String, id: id as String?);
}

final class DshWebView extends StatefulWidget {
  const DshWebView({
    super.key,
    required this.url,
    required this.activeMountPath,
    required this.onActivateWorkspace,
    required this.onOpenResource,
    required this.reloadToken,
    this.requestedSession,
    this.requestedPanel,
    this.onNavigation,
    this.presentation = 'conversation',
  });

  final Uri url;
  final String? activeMountPath;
  final Future<void> Function(String path) onActivateWorkspace;
  final Future<void> Function(DshResourceOpenMessage request) onOpenResource;
  final int reloadToken;
  final ValueListenable<String?>? requestedSession;
  final ValueListenable<String?>? requestedPanel;
  final void Function(String kind, String? id)? onNavigation;
  final String presentation;

  @override
  State<DshWebView> createState() => _DshWebViewState();
}

final class _DshWebViewState extends State<DshWebView> {
  MethodChannel? _channel;
  String? _loadError;
  String _appearance = 'light';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final appearance = Theme.of(context).brightness == Brightness.dark
        ? 'dark'
        : 'light';
    if (_appearance == appearance) return;
    _appearance = appearance;
    if (Platform.isMacOS)
      _channel?.invokeMethod<void>('setAppearance', appearance);
  }

  @override
  void initState() {
    super.initState();
    widget.requestedSession?.addListener(_openRequestedSession);
    widget.requestedPanel?.addListener(_openRequestedPanel);
  }

  void _openRequestedSession() {
    final id = widget.requestedSession?.value;
    if (id != null) _channel?.invokeMethod<void>('openSession', id);
  }

  @override
  void didUpdateWidget(DshWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.requestedSession != widget.requestedSession) {
      oldWidget.requestedSession?.removeListener(_openRequestedSession);
      widget.requestedSession?.addListener(_openRequestedSession);
    }
    if (oldWidget.requestedPanel != widget.requestedPanel) {
      oldWidget.requestedPanel?.removeListener(_openRequestedPanel);
      widget.requestedPanel?.addListener(_openRequestedPanel);
    }
    if (oldWidget.reloadToken != widget.reloadToken) {
      _channel?.invokeMethod<void>('reload');
    }
    if (oldWidget.activeMountPath != widget.activeMountPath &&
        widget.activeMountPath != null) {
      _channel?.invokeMethod<void>('activateWorkspace', widget.activeMountPath);
    }
  }

  @override
  void dispose() {
    widget.requestedSession?.removeListener(_openRequestedSession);
    widget.requestedPanel?.removeListener(_openRequestedPanel);
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  void _created(int viewId) {
    final channel = MethodChannel('com.openmuse.dsh/webview/$viewId');
    _channel = channel;
    _openRequestedSession();
    channel.setMethodCallHandler((call) async {
      try {
        switch (call.method) {
          case 'failed':
            if (mounted) setState(() => _loadError = '${call.arguments}');
          case 'resourceOpen':
            if (await _openCanonicalResource(context, call.arguments)) return;
            final request = DshResourceOpenMessage.parse(call.arguments);
            await widget.onOpenResource(request);
          case 'workspaceActivate':
            final raw = call.arguments is String
                ? jsonDecode(call.arguments)
                : call.arguments;
            if (raw is Map && raw['type'] == 'navigation.activate') {
              final target = parseDshNavigationActivation(raw);
              widget.onNavigation?.call(target.kind, target.id);
              return;
            }
            await widget.onActivateWorkspace(
              parseDshWorkspaceActivation(call.arguments),
            );
        }
      } catch (error) {
        debugPrint('Rejected DSH Host bridge message: $error');
      }
    });
    if (widget.activeMountPath != null) {
      channel.invokeMethod<void>('activateWorkspace', widget.activeMountPath);
    }
  }

  void _openRequestedPanel() {
    _channel?.invokeMethod<void>('selectPanel', widget.requestedPanel?.value);
  }

  @override
  Widget build(BuildContext context) {
    if (_loadError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_loadError!),
            TextButton(
              onPressed: () {
                setState(() => _loadError = null);
              },
              child: const Text('重新加载 Agent'),
            ),
          ],
        ),
      );
    }
    if (Platform.isWindows || Platform.isLinux) {
      return _WindowsDshSlot(
        url: widget.url,
        activeMountPath: widget.activeMountPath,
        onActivateWorkspace: widget.onActivateWorkspace,
        onOpenResource: widget.onOpenResource,
        reloadToken: widget.reloadToken,
        requestedSession: widget.requestedSession,
        requestedPanel: widget.requestedPanel,
        onNavigation: widget.onNavigation,
        presentation: widget.presentation,
      );
    }
    if (!Platform.isMacOS) {
      return Center(
        child: SelectableText(
          'DSH 已启动：\n${widget.url}\n\n当前平台的嵌入式 WebView 仍在适配。',
          textAlign: TextAlign.center,
        ),
      );
    }
    return SizedBox.expand(
      child: AppKitView(
        // creationParams are read only when the platform view is created.
        // A restarted sidecar gets a new loopback port; a stable key would
        // keep the previous page, whose follow stream never resolves.
        key: ValueKey<String>(widget.url.toString()),
        viewType: 'com.openmuse.dsh/webview',
        creationParams: {
          'url': widget.url.toString(),
          'appearance': _appearance,
          'presentation': widget.presentation,
          if (ResourceLinkRouting.maybeOf(context) != null)
            'resourceReferenceScript': openMuseResourceReferenceScript,
          if (widget.activeMountPath != null)
            'activeMountPath': widget.activeMountPath,
        },
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _created,
      ),
    );
  }
}

final class _WindowsDshSlot extends StatefulWidget {
  const _WindowsDshSlot({
    required this.url,
    required this.activeMountPath,
    required this.onActivateWorkspace,
    required this.onOpenResource,
    required this.reloadToken,
    this.requestedSession,
    this.requestedPanel,
    this.onNavigation,
    required this.presentation,
  });

  final Uri url;
  final String? activeMountPath;
  final Future<void> Function(String path) onActivateWorkspace;
  final Future<void> Function(DshResourceOpenMessage request) onOpenResource;
  final int reloadToken;
  final ValueListenable<String?>? requestedSession;
  final ValueListenable<String?>? requestedPanel;
  final void Function(String kind, String? id)? onNavigation;
  final String presentation;

  @override
  State<_WindowsDshSlot> createState() => _WindowsDshSlotState();
}

final class _WindowsDshSlotState extends State<_WindowsDshSlot>
    with WidgetsBindingObserver {
  late final MethodChannel channel;
  String? _error;

  @override
  void initState() {
    super.initState();
    channel = MethodChannel(
      widget.presentation == 'navigation'
          ? 'com.openmuse.dsh/webview/navigation'
          : 'com.openmuse.dsh/webview',
    );
    WidgetsBinding.instance.addObserver(this);
    DshNativeOverlay.popupRoutes.addListener(_onHostOverlay);
    channel.setMethodCallHandler(_onNativeCall);
    widget.requestedSession?.addListener(_scheduleBounds);
    widget.requestedPanel?.addListener(_scheduleBounds);
    _scheduleBounds();
  }

  @override
  void didUpdateWidget(covariant _WindowsDshSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.requestedSession != widget.requestedSession) {
      oldWidget.requestedSession?.removeListener(_scheduleBounds);
      widget.requestedSession?.addListener(_scheduleBounds);
    }
    if (oldWidget.requestedPanel != widget.requestedPanel) {
      oldWidget.requestedPanel?.removeListener(_scheduleBounds);
      widget.requestedPanel?.addListener(_scheduleBounds);
    }
    if (oldWidget.reloadToken != widget.reloadToken) {
      channel.invokeMethod<void>('reload');
      if (_error != null) setState(() => _error = null);
    }
    _scheduleBounds();
  }

  @override
  void didChangeMetrics() => _scheduleBounds();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DshNativeOverlay.popupRoutes.removeListener(_onHostOverlay);
    widget.requestedSession?.removeListener(_scheduleBounds);
    widget.requestedPanel?.removeListener(_scheduleBounds);
    channel.setMethodCallHandler(null);
    channel.invokeMethod<void>('dispose');
    super.dispose();
  }

  void _onHostOverlay() {
    if (DshNativeOverlay.obscured) {
      channel.invokeMethod<void>('hide');
      return;
    }
    _scheduleBounds();
  }

  Future<void> _onNativeCall(MethodCall call) async {
    if (call.method == 'resourceOpen') {
      try {
        if (await _openCanonicalResource(context, call.arguments)) return;
        final request = DshResourceOpenMessage.parse(call.arguments);
        await widget.onOpenResource(request);
      } catch (error) {
        debugPrint('Rejected DSH resource open: $error');
      }
      return;
    }
    if (call.method == 'workspaceActivate') {
      try {
        final raw = call.arguments is String
            ? jsonDecode(call.arguments)
            : call.arguments;
        if (raw is Map && raw['type'] == 'navigation.activate') {
          final target = parseDshNavigationActivation(raw);
          widget.onNavigation?.call(target.kind, target.id);
          return;
        }
        await widget.onActivateWorkspace(
          parseDshWorkspaceActivation(call.arguments),
        );
      } catch (error) {
        debugPrint('Rejected DSH workspace activation: $error');
      }
      return;
    }
    if (call.method == 'failed' && mounted) {
      await channel.invokeMethod<void>('hide');
      setState(() => _error = '${call.arguments}');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!TickerMode.valuesOf(context).enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) channel.invokeMethod<void>('hide');
      });
      return const SizedBox.expand();
    }
    _scheduleBounds();
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SelectableText(_error!, textAlign: TextAlign.center),
              TextButton(
                onPressed: () async {
                  await channel.invokeMethod<void>('reload');
                  if (mounted) setState(() => _error = null);
                },
                child: const Text('重新加载 Agent'),
              ),
            ],
          ),
        ),
      );
    }
    // The panel column passes a loose width. An empty ColoredBox would
    // collapse to that minimum and the native view would never be shown.
    return SizedBox.expand(
      child: ColoredBox(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xff202228)
            : const Color(0xfffbfbfc),
      ),
    );
  }

  void _scheduleBounds() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted ||
          _error != null ||
          DshNativeOverlay.obscured ||
          !TickerMode.valuesOf(context).enabled)
        return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null ||
          !box.hasSize ||
          box.size.width < 1 ||
          box.size.height < 1) {
        return;
      }
      final origin = box.localToGlobal(Offset.zero);
      // GTK coordinates are logical pixels; WebView2 expects physical pixels.
      final ratio = Platform.isLinux
          ? 1.0
          : MediaQuery.devicePixelRatioOf(context);
      try {
        await channel.invokeMethod<void>('show', {
          'x': origin.dx * ratio,
          'y': origin.dy * ratio,
          'width': box.size.width * ratio,
          'height': box.size.height * ratio,
          'url': widget.url.toString(),
          'panel': widget.requestedPanel?.value,
          if (ResourceLinkRouting.maybeOf(context) != null)
            'resourceReferenceScript': openMuseResourceReferenceScript,
          if (widget.activeMountPath != null) 'mount': widget.activeMountPath,
          if (widget.requestedSession?.value != null)
            'session': widget.requestedSession!.value,
        });
      } on PlatformException catch (error) {
        if (!mounted || _error != null) return;
        setState(() => _error = error.message ?? '无法嵌入 DSH 面板');
      }
    });
  }
}
