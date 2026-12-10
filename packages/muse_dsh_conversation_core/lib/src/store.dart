import 'dart:async';
import 'dart:convert';

import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'task_outcome.dart';

export 'task_outcome.dart';

enum DshConnectionPhase { idle, connecting, live, reconnecting, failed, closed }

enum DshConversationRowKind {
  user,
  assistant,
  tool,
  error,
  optimisticUser,
  liveAssistant,
  artifact,
  incompatible,
}

final class DshConversationRow {
  const DshConversationRow({
    required this.key,
    required this.kind,
    required this.text,
    required this.time,
    this.seq,
    this.reasoning = '',
    this.title,
    this.detail,
    this.pending = false,
    this.failed = false,
    this.nativeKey,
    this.nativeContext = const {},
  });

  final String key;
  final DshConversationRowKind kind;
  final String text;
  final String reasoning;
  final String? title;
  final String? detail;
  final int? seq;
  final int time;
  final bool pending;
  final bool failed;
  final String? nativeKey;
  final JsonMap nativeContext;
}

final class DshConversationSnapshot {
  const DshConversationSnapshot({
    required this.sessionId,
    required this.rows,
    required this.phase,
    required this.running,
    required this.hasMore,
    required this.cursor,
    required this.turnCount,
    required this.stepCount,
    this.failure,
    this.incompatibleReason,
    this.title,
    this.agentPreset,
    this.model,
    this.reasoningEffort,
    this.provider,
    this.permissionPreset,
  });

  final String? sessionId;
  final List<DshConversationRow> rows;
  final DshConnectionPhase phase;
  final bool running;
  final bool hasMore;
  final int cursor;
  final int turnCount;
  final int stepCount;
  final String? failure;
  final String? incompatibleReason;
  final String? title;
  final String? agentPreset;
  final String? model;
  final String? reasoningEffort;
  final String? provider;
  final String? permissionPreset;

  bool get requiresWebFallback => incompatibleReason != null;
}

final class DshConversationStore {
  final _taskOutcomes = StreamController<DshTaskOutcome>.broadcast(sync: true);
  Stream<DshTaskOutcome> get taskOutcomes => _taskOutcomes.stream;
  final StreamController<void> _changes = StreamController<void>.broadcast(
    sync: true,
  );
  final Map<int, DshWireEvent> _journal = {};
  final Map<String, _PendingPrompt> _pending = {};
  final Map<String, _LiveAssistant> _live = {};
  String? _sessionId;
  DshConnectionPhase _phase = DshConnectionPhase.idle;
  bool _running = false;
  bool _hasMore = false;
  int _cursor = 0;
  String? _failure;
  String? _incompatibleReason;
  String? _title;
  String? _agentPreset;
  String? _model;
  String? _reasoningEffort;
  String? _provider;
  String? _permissionPreset;

  Stream<void> get changes => _changes.stream;

  /// Disposable input for a granted renderer; system/developer records and
  /// transport credentials are never included in the view data.
  JsonMap webProjection() {
    final current = snapshot;
    final journal =
        _journal.values
            .where(
              (e) => const {
                'user/message',
                'assistant/message',
                'tool/call',
                'tool/result',
                'turn/start',
                'turn/end',
                'step/start',
                'step/end',
              }.contains(e.type),
            )
            .toList()
          ..sort((a, b) => a.seq.compareTo(b.seq));
    final richContent = journal.any((event) {
      if (!{'user/message', 'assistant/message'}.contains(event.type))
        return false;
      final message = event.data['message'];
      final content = message is Map
          ? message['content']
          : event.data['content'];
      return content is List &&
          content.whereType<Map>().any(
            (block) => !{
              'text',
              'reasoning',
              'tool-call',
              'tool-result',
            }.contains(block['type']),
          );
    });
    final supported =
        !richContent &&
        current.rows.every(
          (row) =>
              !const {
                'ask_user_question',
                'todo/write',
                'goal/change',
                'workspace/changes',
              }.contains(row.nativeKey) &&
              row.nativeContext['presented'] == null &&
              const {
                DshConversationRowKind.user,
                DshConversationRowKind.assistant,
                DshConversationRowKind.tool,
                DshConversationRowKind.optimisticUser,
                DshConversationRowKind.liveAssistant,
              }.contains(row.kind),
        );
    return {
      'events': [for (final event in journal) event.raw],
      'live': [
        for (final row in current.rows)
          if (row.kind == DshConversationRowKind.liveAssistant)
            {'text': row.text, 'reasoning': row.reasoning},
      ],
      'optimistic': [
        for (final row in current.rows)
          if (row.kind == DshConversationRowKind.optimisticUser)
            {'text': row.text},
      ],
      'running': current.running,
      'hasMore': current.hasMore,
      'cursor': current.cursor,
      'unsupported': !supported || current.phase != DshConnectionPhase.live,
    };
  }

  bool get hasPendingPrompts => _pending.isNotEmpty;

  DshConversationSnapshot get snapshot => DshConversationSnapshot(
    sessionId: _sessionId,
    rows: List.unmodifiable(_projectRows()),
    phase: _phase,
    running: _running,
    hasMore: _hasMore,
    cursor: _cursor,
    turnCount: _journal.values
        .where((event) => event.type == 'turn/end')
        .length,
    stepCount: _journal.values
        .where((event) => event.type == 'step/end')
        .length,
    failure: _failure,
    incompatibleReason: _incompatibleReason,
    title: _title,
    agentPreset: _agentPreset,
    model: _model,
    reasoningEffort: _reasoningEffort,
    provider: _provider,
    permissionPreset: _permissionPreset,
  );

  int? get oldestSeq =>
      _journal.isEmpty ? null : _journal.keys.reduce((a, b) => a < b ? a : b);

  /// A bounded local view, never an authority for Desktop state.
  DshSnapshotFrame cachePage({int maxRecords = 120}) {
    final records = _journal.values.toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    final start = records.length > maxRecords ? records.length - maxRecords : 0;
    return DshSnapshotFrame(
      header: {'id': _sessionId},
      cursor: _cursor,
      records: List.unmodifiable(records.skip(start)),
      hasMore: _hasMore || start > 0,
      projections: {
        'values': {
          'title': _title,
          'agentPreset': _agentPreset,
          'modelSelection': {
            'next': {
              'provider': _provider,
              'model': _model,
              'reasoningEffort': _reasoningEffort,
            },
          },
          'permissions': {'currentValue': _permissionPreset},
        },
      },
    );
  }

  void prepend(DshSnapshotFrame page) {
    if (page.header['id'] != _sessionId) return;
    final before = oldestSeq;
    for (final event in page.records) {
      if (before == null || event.seq < before)
        _journal.putIfAbsent(event.seq, () => event);
    }
    _hasMore = page.hasMore;
    _publish();
  }

  void connecting(String sessionId, {bool reconnecting = false}) {
    _sessionId = sessionId;
    _phase = reconnecting
        ? DshConnectionPhase.reconnecting
        : DshConnectionPhase.connecting;
    _failure = null;
    _publish();
  }

  void apply(DshFollowFrame frame) {
    switch (frame) {
      case DshSnapshotFrame():
        // A page response can race with a live follow event. Never replace a
        // newer journal with an older recovery snapshot.
        if (frame.cursor < _cursor) return;
        _sessionId = frame.header['id'] as String? ?? _sessionId;
        final oldest = oldestSeq;
        final incomingOldest = frame.records.isEmpty
            ? null
            : frame.records.first.seq;
        final retainedHistory =
            oldest != null &&
            incomingOldest != null &&
            oldest < incomingOldest &&
            incomingOldest <= _cursor + 1;
        if (retainedHistory) {
          _journal.removeWhere((seq, _) => seq >= incomingOldest);
        } else {
          _journal.clear();
        }
        _journal.addEntries(
          frame.records.map((event) => MapEntry(event.seq, event)),
        );
        _cursor = frame.cursor;
        if (!retainedHistory) _hasMore = frame.hasMore;
        _live.clear();
        _applyProjections(frame.projections);
        for (final event in frame.records) {
          _applyPresentationEvent(event);
          _retireObservedPrompt(event);
        }
        _phase = DshConnectionPhase.live;
        _failure = null;
        _scanCompatibility(frame.records);
        final last = frame.records.isEmpty ? null : frame.records.last;
        print(
          'OpenMuse store: snapshot session=$_sessionId cursor=${frame.cursor} '
          'records=${frame.records.length} pending=${_pending.length} '
          'last=${last == null ? '-' : '${last.type}@${last.seq}'}',
        );
      case DshEventFrame():
        final event = frame.event;
        final freshEvent = event.seq > _cursor;
        final newOutcome = freshEvent && _running && event.type == 'turn/end';
        _journal[event.seq] = event;
        if (event.seq > _cursor) _cursor = event.seq;
        if (freshEvent && event.type == 'turn/start') _running = true;
        if (freshEvent && event.type == 'turn/end') _running = false;
        _applyPresentationEvent(event);
        _retireObservedPrompt(event);
        _scanCompatibility([event]);
        if (newOutcome && _sessionId != null) {
          final sessionId = _sessionId!;
          final reason = event.data['reason'];
          final result = switch (reason is Map ? reason['kind'] : null) {
            'completed' => DshTaskResult.completed,
            'error' => DshTaskResult.failed,
            _ => null,
          };
          if (result != null) {
            _taskOutcomes.add(
              DshTaskOutcome(
                sessionId: sessionId,
                sequence: event.seq,
                result: result,
              ),
            );
          }
        }
        print(
          'OpenMuse store: event ${event.type}@${event.seq} '
          'pending=${_pending.length}',
        );
      case DshAssistantStreamFrame():
        _applyAssistantStream(frame.frame);
    }
    _publish();
  }

  void setRunning(bool value) {
    if (_running == value) return;
    _running = value;
    _publish();
  }

  void failed(Object error, {bool reconnecting = true}) {
    _phase = reconnecting
        ? DshConnectionPhase.reconnecting
        : DshConnectionPhase.failed;
    _failure = error.toString();
    _publish();
  }

  void beginPrompt(String requestId, String text, {required int time}) {
    _pending[requestId] = _PendingPrompt(requestId, text, time);
    _publish();
  }

  void promptFailed(String requestId, Object error) {
    final value = _pending[requestId];
    if (value == null) return;
    value
      ..failed = true
      ..failure = error.toString();
    _publish();
  }

  void close() {
    _phase = DshConnectionPhase.closed;
    _publish();
  }

  Future<void> dispose() async {
    await _taskOutcomes.close();
    await _changes.close();
  }

  void _retireObservedPrompt(DshWireEvent event) {
    if (event.type != 'user/message') return;
    final source = event.data['source'];
    if (source is Map && source['rpcId'] is String) {
      final rpcId = source['rpcId'] as String;
      final removed = _pending.remove(rpcId) != null;
      print(
        'OpenMuse store: retire rpc=$rpcId removed=$removed pending=${_pending.length}',
      );
    } else {
      print('OpenMuse store: user/message seq=${event.seq} has no rpcId');
    }
  }

  void _applyProjections(JsonMap projections) {
    final rawValues = projections['values'];
    if (rawValues is! Map) return;
    final values = rawValues.cast<Object?, Object?>();
    _title = values['title'] as String? ?? _title;
    _agentPreset = values['agentPreset'] as String? ?? _agentPreset;
    final rawSelection = values['modelSelection'];
    if (rawSelection is Map) {
      final rawModel = rawSelection['next'] ?? rawSelection['lastUsed'];
      if (rawModel is Map) {
        _provider = rawModel['provider'] as String? ?? _provider;
        _model = rawModel['model'] as String? ?? _model;
        _reasoningEffort =
            rawModel['reasoningEffort'] as String? ?? _reasoningEffort;
      }
    }
    final rawPermissions = values['permissions'];
    if (rawPermissions is Map) {
      _permissionPreset =
          rawPermissions['currentValue'] as String? ?? _permissionPreset;
    }
  }

  void _applyPresentationEvent(DshWireEvent event) {
    if (event.type == 'session/title') {
      _title = event.data['title'] as String? ?? _title;
    } else if (event.type == 'model/selection') {
      _provider = event.data['provider'] as String? ?? _provider;
      _model = event.data['model'] as String? ?? _model;
      _reasoningEffort =
          event.data['reasoningEffort'] as String? ?? _reasoningEffort;
    } else if (event.type == 'permission/preset') {
      _permissionPreset = event.data['preset'] as String? ?? _permissionPreset;
    }
  }

  void _applyAssistantStream(JsonMap frame) {
    final type = frame['type'];
    final attemptId = frame['attemptId'];
    if (attemptId is! String) return;
    switch (type) {
      case 'start':
        _live[attemptId] = _LiveAssistant(
          attemptId,
          frame['startedAfterSeq'] is int
              ? frame['startedAfterSeq']! as int
              : _cursor,
        );
      case 'chunk':
        final value = _live.putIfAbsent(
          attemptId,
          () => _LiveAssistant(attemptId, _cursor),
        );
        final chunk = frame['chunk'];
        if (chunk is Map) {
          if (chunk['type'] == 'text-delta' && chunk['text'] is String) {
            value.text.write(chunk['text']);
          }
          if (chunk['type'] == 'reasoning-delta' && chunk['text'] is String) {
            value.reasoning.write(chunk['text']);
          }
        }
      case 'end':
        final outcome = frame['outcome'];
        if (outcome is Map && outcome['kind'] == 'committed') {
          _live.remove(attemptId);
        }
    }
  }

  void _scanCompatibility(Iterable<DshWireEvent> events) {
    // Unknown plugin events are represented by an element-level row in
    // [_rowOf]. They must never evict the rest of a usable native transcript.
  }

  List<DshConversationRow> _projectRows() {
    final events = _journal.values.toList()
      ..sort((left, right) => left.seq.compareTo(right.seq));
    final activeSurface = <int>[];
    for (final event in events.where(_isSurfaceEvent)) {
      final op = event.surfaceOp;
      if (op == 'append' || op == null) {
        activeSurface.add(event.seq);
      } else if (op is Map && op['op'] == 'replace') {
        final start = op['startSeq'];
        final end = op['endSeq'];
        if (start is int && end is int) {
          activeSurface.removeWhere((seq) => seq >= start && seq <= end);
          activeSurface.add(event.seq);
          activeSurface.sort();
        }
      }
    }
    final active = activeSurface.toSet();
    final rows = <DshConversationRow>[];
    final toolCalls = <String, JsonMap>{};
    final completedToolCalls = <String>{};
    final presentedByAssistant = _presentedByClosingAssistant(events);
    for (final event in events.where((event) => event.type == 'tool/call')) {
      final callId = event.data['callId'];
      if (callId is String) toolCalls[callId] = event.data;
    }
    for (final event in events.where((event) => event.type == 'tool/result')) {
      final message = event.data['message'];
      final callId = message is Map ? message['toolCallId'] : null;
      if (callId is String) completedToolCalls.add(callId);
    }
    for (final event in events) {
      if (_isSurfaceEvent(event) && !active.contains(event.seq)) continue;
      if (event.type == 'tool/call' &&
          completedToolCalls.contains(event.data['callId'])) {
        continue;
      }
      final row = _rowOf(
        event,
        toolCalls,
        presented: presentedByAssistant[event.seq] ?? const [],
      );
      if (row != null) rows.add(row);
    }
    rows.addAll(
      _pending.values.map(
        (value) => DshConversationRow(
          key: 'pending:${value.requestId}',
          kind: DshConversationRowKind.optimisticUser,
          text: value.text,
          detail: value.failure,
          time: value.time,
          pending: !value.failed,
          failed: value.failed,
        ),
      ),
    );
    rows.addAll(
      _live.values.map(
        (value) => DshConversationRow(
          key: 'live:${value.attemptId}',
          kind: DshConversationRowKind.liveAssistant,
          text: value.text.toString(),
          reasoning: value.reasoning.toString(),
          time: DateTime.now().millisecondsSinceEpoch,
          pending: true,
        ),
      ),
    );
    return rows;
  }

  DshConversationRow? _rowOf(
    DshWireEvent event,
    Map<String, JsonMap> toolCalls, {
    List<JsonMap> presented = const [],
  }) {
    switch (event.type) {
      case 'user/message':
        final source = event.data['source'];
        if (source is Map && source['kind'] != 'user') return null;
        return DshConversationRow(
          key: 'event:${event.seq}',
          kind: DshConversationRowKind.user,
          text: _contentText(event.data['content']),
          time: event.time,
          seq: event.seq,
        );
      case 'assistant/message':
        final message = event.data['message'];
        return DshConversationRow(
          key: 'event:${event.seq}',
          kind: DshConversationRowKind.assistant,
          text: _contentText(message is Map ? message['content'] : null),
          reasoning: _contentText(
            message is Map ? message['content'] : null,
            type: 'reasoning',
          ),
          time: event.time,
          seq: event.seq,
          nativeContext: presented.isEmpty
              ? const {}
              : {'presented': presented},
        );
      case 'tool/call':
        final name = event.data['name'] as String? ?? 'Tool';
        final arguments = _decodeJsonOrText(event.data['arguments']);
        return DshConversationRow(
          key: 'event:${event.seq}',
          kind: DshConversationRowKind.tool,
          title: _toolTitle(name, completed: false),
          text: event.data['arguments'] as String? ?? '',
          detail: '运行中',
          time: event.time,
          seq: event.seq,
          nativeKey: name,
          nativeContext: {
            'tool': {
              'phase': 'call',
              'callId': event.data['callId'],
              'name': name,
              'arguments': arguments,
            },
          },
        );
      case 'tool/result':
        final message = event.data['message'];
        final failed = message is Map && message['isError'] == true;
        final callId = message is Map ? message['toolCallId'] : null;
        final call = callId is String ? toolCalls[callId] : null;
        final name = call?['name'] as String?;
        final resultText = _contentText(
          message is Map ? message['content'] : null,
        );
        return DshConversationRow(
          key: 'event:${event.seq}',
          kind: failed
              ? DshConversationRowKind.error
              : DshConversationRowKind.tool,
          title: _toolTitle(name ?? 'Tool', completed: true, failed: failed),
          text: resultText,
          detail: event.data['error'] is Map
              ? (event.data['error'] as Map)['reason'] as String?
              : null,
          failed: failed,
          time: event.time,
          seq: event.seq,
          nativeKey: name,
          nativeContext: {
            'tool': {
              'phase': 'result',
              'callId': callId,
              'name': name,
              'arguments': _decodeJsonOrText(call?['arguments']),
              'result': _decodeJsonOrText(resultText),
              'meta': event.data['meta'],
              'error': event.data['error'],
            },
          },
        );
      case 'llm/retry':
        return DshConversationRow(
          key: 'event:${event.seq}',
          kind: DshConversationRowKind.error,
          title: '模型重试',
          text: event.data['reason']?.toString() ?? '正在重试模型请求',
          time: event.time,
          seq: event.seq,
        );
      case 'deliverables/presented':
        // File cards belong on the closing assistant, matching the official
        // turn tail. The event itself is not a separate transcript row.
        return null;
      case 'todo/write':
        final todos = _todoItems(event.data['todos']);
        if (todos.isEmpty) return null;
        return DshConversationRow(
          key: 'event:${event.seq}',
          kind: DshConversationRowKind.artifact,
          title: '任务',
          text: todos.map((item) => item['content']).join('\n'),
          time: event.time,
          seq: event.seq,
          nativeKey: 'todo/write',
          nativeContext: {'todos': todos},
        );
      case 'goal/change':
        final goal = _goalSnapshot(event.data);
        if (goal == null) return null;
        return DshConversationRow(
          key: 'event:${event.seq}',
          kind: DshConversationRowKind.artifact,
          title: goal['label'] as String? ?? '目标',
          text: goal['objective'] as String? ?? '',
          time: event.time,
          seq: event.seq,
          nativeKey: 'goal/change',
          nativeContext: {'goal': goal},
        );
      case 'workspace/changes':
        final turn = event.data['turn'];
        if (turn is! int || turn < 1) return null;
        return DshConversationRow(
          key: 'event:${event.seq}',
          kind: DshConversationRowKind.artifact,
          title: '工作区产物',
          text: '本轮生成或修改的文件',
          time: event.time,
          seq: event.seq,
          nativeKey: 'workspace/changes',
          nativeContext: {
            'workspaceChanges': {'seq': event.seq, 'turn': turn},
          },
        );
      case 'turn/end':
        final reason = event.data['reason'];
        if (reason is Map && reason['kind'] == 'error') {
          final error = reason['error'];
          return DshConversationRow(
            key: 'event:${event.seq}',
            kind: DshConversationRowKind.error,
            title: '本轮运行失败',
            text: error is Map
                ? error['message']?.toString() ?? 'DSH Agent 执行失败'
                : reason['message']?.toString() ?? 'DSH Agent 执行失败',
            detail: error is Map ? error['code']?.toString() : null,
            time: event.time,
            seq: event.seq,
          );
        }
      default:
        if (!_knownEvents.contains(event.type) && !event.ignorable) {
          return DshConversationRow(
            key: 'incompatible:${event.seq}',
            kind: DshConversationRowKind.incompatible,
            title: 'Mobile 暂不支持此 DSH 元素',
            text: event.type,
            detail: '其它消息仍以原生方式显示；可按需打开 Web 兼容模式。',
            time: event.time,
            seq: event.seq,
          );
        }
    }
    return null;
  }

  String _contentText(Object? content, {String type = 'text'}) {
    if (content is! List) return '';
    return content
        .whereType<Map>()
        .where((block) => block['type'] == type && block['text'] is String)
        .map((block) => block['text'] as String)
        .join();
  }

  Object? _decodeJsonOrText(Object? value) {
    if (value is! String) return value;
    try {
      return jsonDecode(value);
    } on FormatException {
      return value;
    }
  }

  String _toolTitle(
    String name, {
    required bool completed,
    bool failed = false,
  }) {
    final action = switch (name) {
      'read' || 'read_image' => '读取文件',
      'bash' || 'pwsh' || 'terminal_send' => '运行命令',
      'write' => '写入文件',
      'edit' || 'str_replace_editor' => '修改文件',
      'glob' || 'grep' => '搜索工作区',
      'web_search' => '搜索网络',
      'web_fetch' => '读取网页',
      'ask_user_question' => '提问',
      'present' => '交付文件',
      _ => null,
    };
    if (name == 'present') {
      final status = failed
          ? '交付失败'
          : completed
          ? '已交付'
          : '正在交付';
      return '交付文件 · $status';
    }
    if (action == null) {
      if (failed) return '$name 失败';
      return completed ? '$name 完成' : name;
    }
    if (failed) return '$action失败';
    return completed ? '已$action' : '正在$action';
  }

  /// Official turn tail: the latest declaration of each path presented before
  /// the closing assistant of that turn.
  Map<int, List<JsonMap>> _presentedByClosingAssistant(
    List<DshWireEvent> events,
  ) {
    final filesByTurn = <int, List<_PresentedFile>>{};
    final closingSeq = <int, int>{};
    int? turn;
    for (final event in events) {
      final eventTurn = event.data['turn'];
      if (eventTurn is int && eventTurn >= 1) turn = eventTurn;
      final bucket = turn ?? 0;
      if (event.type == 'deliverables/presented') {
        filesByTurn
            .putIfAbsent(bucket, () => [])
            .addAll(_presentedFiles(event));
      }
      if (event.type == 'assistant/message') {
        closingSeq[bucket] = event.seq;
      }
    }
    final attached = <int, List<JsonMap>>{};
    for (final entry in closingSeq.entries) {
      final files = _dedupePresented(
        filesByTurn[entry.key] ?? const [],
        beforeSeq: entry.value,
      );
      if (files.isNotEmpty) attached[entry.value] = files;
    }
    return attached;
  }

  List<_PresentedFile> _presentedFiles(DshWireEvent event) {
    final values = event.data['files'];
    if (values is! List) return const [];
    final files = <_PresentedFile>[];
    for (var index = 0; index < values.length; index++) {
      final value = values[index];
      if (value is! Map) continue;
      final path = value['path'];
      final description = value['description'];
      if (path is! String || path.trim().isEmpty) continue;
      if (description != null && description is! String) continue;
      final slash = path.lastIndexOf('/');
      final backslash = path.lastIndexOf('\\');
      final cut = slash > backslash ? slash : backslash;
      files.add(
        _PresentedFile(
          seq: event.seq,
          index: index,
          path: path,
          name: cut == -1 ? path : path.substring(cut + 1),
          description: description is String ? description : null,
        ),
      );
    }
    return files;
  }

  List<JsonMap> _dedupePresented(
    List<_PresentedFile> files, {
    required int beforeSeq,
  }) {
    final order = <String>[];
    final latest = <String, _PresentedFile>{};
    for (final file in files) {
      if (file.seq >= beforeSeq) continue;
      if (!latest.containsKey(file.path)) order.add(file.path);
      latest[file.path] = file;
    }
    return [
      for (final path in order)
        {
          'seq': latest[path]!.seq,
          'index': latest[path]!.index,
          'path': latest[path]!.path,
          'name': latest[path]!.name,
          if (latest[path]!.description != null)
            'description': latest[path]!.description,
        },
    ];
  }

  List<JsonMap> _todoItems(Object? value) {
    if (value is! List) return const [];
    final items = <JsonMap>[];
    final seen = <String>{};
    for (final raw in value) {
      if (raw is! Map) continue;
      final content = raw['content'];
      final status = raw['status'];
      if (content is! String ||
          content.trim().isEmpty ||
          seen.contains(content)) {
        continue;
      }
      if (status != 'pending' &&
          status != 'in_progress' &&
          status != 'completed') {
        continue;
      }
      seen.add(content);
      items.add({'content': content, 'status': status});
    }
    return items;
  }

  JsonMap? _goalSnapshot(JsonMap data) {
    if (data['operation'] == 'clear') return null;
    final goal = data['goal'];
    if (goal is! Map) return null;
    final objective = goal['objective'];
    final phase = goal['phase'];
    if (objective is! String || objective.trim().isEmpty) return null;
    if (phase == 'complete') return null;
    final label = switch (phase) {
      'paused' => '已暂停的目标',
      'blocked' => '受阻的目标',
      'active' => '进行中的目标',
      _ => null,
    };
    if (label == null) return null;
    final blocked = goal['blockedReason'];
    final blockedMessage = blocked is Map ? blocked['message'] : null;
    return {
      'label': label,
      'phase': phase,
      'objective': objective.trim(),
      if (blockedMessage is String && blockedMessage.isNotEmpty)
        'blockedMessage': blockedMessage,
    };
  }

  bool _isSurfaceEvent(DshWireEvent event) => const {
    'system/message',
    'developer/message',
    'user/message',
    'assistant/message',
    'tool/result',
  }.contains(event.type);

  void _publish() {
    if (!_changes.isClosed) _changes.add(null);
  }
}

final class _PresentedFile {
  const _PresentedFile({
    required this.seq,
    required this.index,
    required this.path,
    required this.name,
    this.description,
  });

  final int seq;
  final int index;
  final String path;
  final String name;
  final String? description;
}

final class _PendingPrompt {
  _PendingPrompt(this.requestId, this.text, this.time);
  final String requestId;
  final String text;
  final int time;
  bool failed = false;
  String? failure;
}

final class _LiveAssistant {
  _LiveAssistant(this.attemptId, this.startedAfterSeq);
  final String attemptId;
  final int startedAfterSeq;
  final StringBuffer text = StringBuffer();
  final StringBuffer reasoning = StringBuffer();
}

const _knownEvents = <String>{
  'permission/preset',
  'sandbox/mode',
  'approval/policy',
  'agent/inbox/spliced',
  'session/start',
  'session/end-seed',
  'session/title',
  'session/title-llm-request',
  'turn/start',
  'turn/end',
  'step/start',
  'step/end',
  'user/message',
  'developer/message',
  'system/message',
  'assistant/message',
  'assistant/attempt',
  'tool/call',
  'tool/result',
  'request/header',
  'request/context',
  // DSH command lifecycle records are transport/control events. User-visible
  // state is projected by the command itself (for example permission/preset),
  // so rendering these as unsupported plugin UI would be misleading.
  'command/run',
  'command/done',
  'model/selection',
  'llm/retry',
  'deliverables/presented',
  'todo/write',
  'goal/change',
};
