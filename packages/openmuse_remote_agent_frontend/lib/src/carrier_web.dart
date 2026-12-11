import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;
import 'bridge.dart';

Widget buildDshCarrier(RemoteAgentFrontendBridge bridge) =>
    _BrowserCarrier(bridge: bridge);

final class _BrowserCarrier extends StatefulWidget {
  const _BrowserCarrier({required this.bridge});
  final RemoteAgentFrontendBridge bridge;
  @override
  State<_BrowserCarrier> createState() => _BrowserCarrierState();
}

final class _BrowserCarrierState extends State<_BrowserCarrier> {
  static const _channel = 'openmuse.dsh.frontend/v1';
  final _nonce = List.generate(
    32,
    (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  web.HTMLIFrameElement? _frame;
  late final JSFunction _listener;
  bool _ready = false;
  String get _origin => web.window.location.origin;
  @override
  void initState() {
    super.initState();
    _listener = ((web.MessageEvent event) => unawaited(_message(event))).toJS;
    web.window.addEventListener('message', _listener);
    widget.bridge.addListener(_changed);
  }

  void _post(Map<String, Object?> message) =>
      _frame?.contentWindow?.postMessage(
        jsonEncode({'channel': _channel, 'nonce': _nonce, ...message}).toJS,
        _origin.toJS,
      );
  void _changed() {
    if (_ready) _post({'kind': 'snapshot', 'snapshot': widget.bridge.snapshot});
  }

  Future<void> _message(web.MessageEvent event) async {
    if (!mounted ||
        event.origin != _origin ||
        event.source != _frame?.contentWindow ||
        !event.data.isA<JSString>())
      return;
    final text = (event.data as JSString).toDart;
    if (text.length > 256 * 1024) return;
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on Object {
      return;
    }
    if (decoded is! Map ||
        decoded['channel'] != _channel ||
        decoded['nonce'] != _nonce)
      return;
    if (decoded['kind'] == 'ready') {
      _ready = true;
      _changed();
      return;
    }
    final id = decoded['id'],
        method = decoded['method'],
        input = decoded['input'];
    if (decoded['kind'] != 'request' ||
        id is! int ||
        method is! String ||
        input is! Map)
      return;
    try {
      final value = await widget.bridge.request(
        method,
        input.cast<String, dynamic>(),
      );
      if (mounted)
        _post({
          'kind': 'response',
          'id': id,
          'value': value,
          if (method != 'draft') 'snapshot': widget.bridge.snapshot,
        });
    } on Object {
      if (mounted)
        _post({
          'kind': 'response',
          'id': id,
          'error': 'CLOUD_FRONTEND_REQUEST_FAILED',
        });
    }
  }

  @override
  void dispose() {
    widget.bridge.removeListener(_changed);
    web.window.removeEventListener('message', _listener);
    _frame?.src = 'about:blank';
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView.fromTagName(
    tagName: 'iframe',
    onElementCreated: (element) {
      final frame = element as web.HTMLIFrameElement;
      _frame = frame;
      frame.title = 'DSH';
      frame.setAttribute('sandbox', 'allow-scripts allow-same-origin');
      frame.style
        ..border = '0'
        ..width = '100%'
        ..height = '100%'
        ..display = 'block';
      frame.src = Uri.parse(web.document.baseURI)
          .resolve(
            'assets/packages/openmuse_remote_agent_frontend/assets/index.html',
          )
          .replace(fragment: _nonce)
          .toString();
    },
  );
}
