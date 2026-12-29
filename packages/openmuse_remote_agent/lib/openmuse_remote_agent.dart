import 'dart:typed_data' show BytesBuilder;
import 'dart:async';
import 'dart:convert';
import 'package:muse_resource_center/muse_resource_center.dart'
    show resourceDigest;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:muse_dsh_conversation_core/muse_dsh_conversation_core.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:muse_dsh_conversation_flutter/muse_dsh_conversation_flutter.dart';

part 'src/reply_feedback.dart';
part 'src/cloud_wallet.dart';
part 'src/task_artifact.dart';
part 'src/cloud_credit_row.dart';

const remoteAgentEnabled = bool.fromEnvironment('OPENMUSE_REMOTE_AGENT');
const _api = '/api/openmuse/remote-agent/v1';

typedef RemoteAgentToken = Future<String?> Function({bool forceRefresh});

final class RemoteAgentEndpoint {
  RemoteAgentEndpoint(this.origin, this.accessToken, {this.networkGuard}) {
    final local = {'127.0.0.1', 'localhost', '::1'}.contains(origin.host);
    if (origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        (origin.scheme != 'https' &&
            !(kDebugMode && local && origin.scheme == 'http'))) {
      throw ArgumentError('Invalid remote Agent origin');
    }
  }

  final Uri origin;
  final RemoteAgentToken accessToken;
  final void Function()? networkGuard;

  Future<http.StreamedResponse> open(
    http.Client client,
    String method,
    String path, {
    Map<String, Object?>? data,
    Map<String, String>? query,
  }) => _request(client, method, '$_api$path', data: data, query: query);

  Future<http.StreamedResponse> _request(
    http.Client client,
    String method,
    String path, {
    Map<String, Object?>? data,
    Map<String, String>? query,
    List<int>? bytes,
  }) async {
    for (final refresh in [false, true]) {
      networkGuard?.call();
      final token = await accessToken(forceRefresh: refresh);
      if (token == null || token.isEmpty) throw const _Failure(401);
      networkGuard?.call();
      final request =
          http.Request(
              method,
              origin.replace(path: path, queryParameters: query),
            )
            ..followRedirects = false
            ..headers['Authorization'] = 'Bearer $token';
      if (bytes != null) {
        request.headers['Content-Type'] = 'application/octet-stream';
        request.bodyBytes = bytes;
      }
      if (data != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(data);
      }
      final response = await client
          .send(request)
          .timeout(
            Duration(
              seconds: switch ((method, path)) {
                ('POST', '$_api/leases') => 90,
                ('POST', final path) when path.endsWith('/prompt') => 8,
                _ => 40,
              },
            ),
          );
      if (response.statusCode == 401 && !refresh) {
        await response.stream.drain<void>();
        continue;
      }
      return response;
    }
    throw const _Failure(401);
  }

  Future<Map<String, dynamic>> json(
    http.Client client,
    String method,
    String path, [
    Map<String, Object?>? data,
  ]) async {
    final stream = await open(
      client,
      method,
      path,
      data: data,
      query: path == '/workspaces' && method == 'GET'
          ? const {'includeTasks': 'true'}
          : null,
    );
    final response = await http.Response.fromStream(
      stream,
    ).timeout(const Duration(seconds: 10));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (response.statusCode == 429 || response.statusCode == 409) {
        try {
          final data = jsonDecode(response.body);
          if (data is Map && data['error'] is String)
            throw _Failure(response.statusCode, data['error'] as String);
        } on FormatException {
          /* Non-JSON rejection. */
        }
      }
      throw _Failure(response.statusCode);
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }
}

final class _Failure implements Exception {
  const _Failure(this.status, [this.code]);
  final String? code;
  final int status;
}

/// An explicitly rejected prompt. Never enqueue this as a transport event.
typedef RejectedPrompt = ({String text, int cursor});

abstract interface class RejectedPromptStore {
  Future<RejectedPrompt?> read(String workspace, String task);
  Future<void> write(String workspace, String task, RejectedPrompt? prompt);
}

/// Cloud transport and state; the Host owns navigation, header and composer.
final class RemoteAgentController extends ChangeNotifier {
  RemoteAgentController({
    required this.endpoint,
    this.workspaceId,
    this.inlineReplies = false,
    this.checkSharingOnEverySend = false,
    this.rejectedPrompts,
  });

  /// Account privacy choices can change even while a lease is valid.
  final bool checkSharingOnEverySend;
  final bool inlineReplies;
  final RejectedPromptStore? rejectedPrompts;

  Future<void> _saveRejection(
    String workspace,
    String task,
    RejectedPrompt? prompt,
  ) async {
    try {
      await rejectedPrompts?.write(workspace, task, prompt);
    } on Exception {
      // A locked keychain must not change the outcome of a model request.
    }
  }

  Future<_LocalTurn?> _restoreRejection(
    String? workspace,
    String? task,
    List<Map<String, dynamic>> events,
  ) async {
    if (!inlineReplies ||
        workspace == null ||
        task == null ||
        rejectedPrompts == null)
      return null;
    try {
      final prompt = await rejectedPrompts!.read(workspace, task);
      if (prompt == null || !mounted) return null;
      // A successful manual resend may have reached the server just before
      // termination. Its journal takes precedence over the local copy.
      if (events.any(
        (e) =>
            e['method'] == 'user.text' &&
            (e['seq'] as int? ?? 0) > prompt.cursor &&
            e['params']?['text'] == prompt.text,
      )) {
        await _saveRejection(workspace, task, null);
        return null;
      }
      return _LocalTurn(prompt.text)..failure = 402;
    } on Exception {
      return null;
    }
  }

  // View-local presentation only. It never advances the server cursor or
  // becomes part of the conversation sent to the model.
  _LocalTurn? _local;
  int _submissionRevision = 0;
  bool get hasInlineFailure =>
      _local?.failure != null ||
      (inlineReplies &&
          _status == 502 &&
          _records.lastOrNull?['method'] == 'turn.failed');
  static const _taskSyncInterval = Duration(seconds: 5);
  final RemoteAgentEndpoint endpoint;
  final String? workspaceId;
  final _client = http.Client();
  http.Client? _eventsClient;
  final _input = TextEditingController();
  List<({String id, String title})> _workspaces = [];
  String? _selected, _recipient, _lease, _task;
  Map<String, dynamic>? _managedQuote;
  List<Map<String, dynamic>> _tasks = [];
  final _records = <Map<String, dynamic>>[];
  final _drafts = <String, String>{};
  bool _switching = false;
  int? _status;
  String? _quotaError;
  int _cursor = 0;
  int _epoch = 0;
  int _viewGeneration = 0;
  final _pastDraftScopes = <String, String>{};
  final _clientRequests = <int, String>{};
  ({String context, String text})? _queuedViewDraft;
  ({String id, String task, String text, int afterSeq, int view})?
  _pendingClientPrompt;
  bool _loading = true, _sending = false, _busy = false, _reconnecting = false;
  bool _closed = false, _closing = false;
  bool _taskViewVisible = false, _taskSyncInProgress = false;
  Timer? _taskSyncTimer;
  Timer? _replyCheck;
  int _catalogGeneration = 0;

  bool _disposed = false;
  bool get mounted => !_disposed;
  RemoteAgentEndpoint get _api => endpoint;
  var _store = DshConversationStore();
  DshConversationStore get store => _store;
  List<({String id, String title})> get workspaces =>
      List.unmodifiable(_workspaces);
  List<Map<String, dynamic>> get tasks => List.unmodifiable(_tasks);
  String? get selectedWorkspace => _selected;
  String? get selectedTask => _task;
  String? get recipient => _recipient;
  Map<String, dynamic>? get tokenPricing =>
      _managedQuote?['tokenPricing'] as Map<String, dynamic>?;
  String? get budgetMicropoints => _managedQuote?['maxMicropoints'] as String?;
  String? get modelNotice => _managedQuote?['noticeUrl'] as String?;
  int? get status => _status;
  bool get loading => _loading || _switching;
  bool get sending => _sending;
  bool get running => _busy;
  bool get runtimeRetired => _closed;
  TextEditingController get draft => _input;

  /// A presentation generation survives draft-to-task allocation, but changes
  /// on navigation. It is not a server task or lease identity.
  int get viewGeneration => _viewGeneration;
  String get viewContext => '${_selected ?? ''}/$_viewGeneration';

  void _replaceView() {
    _pastDraftScopes[viewContext] = _task ?? 'draft.${_selected ?? ''}';
    if (_pastDraftScopes.length > 32)
      _pastDraftScopes.remove(_pastDraftScopes.keys.first);
    _viewGeneration++;
    _local = null;
    _clientRequests.clear();
    _pendingClientPrompt = null;
    _queuedViewDraft = null;
  }

  /// Late carrier messages may save the draft they own, never the newly
  /// selected task's input. They cannot send a prompt or change navigation.
  bool saveViewDraft(String context, String text) {
    if (!mounted) return false;
    if (context == viewContext) {
      if (loading) return false;
      if (_sending) {
        _queuedViewDraft = (context: context, text: text);
        return true;
      }
      if (_input.text != text) _input.text = text;
      return true;
    }
    final scope = _pastDraftScopes[context];
    if (scope == null) return false;
    _drafts[scope] = text;
    return true;
  }

  /// Read-only task events for alternate DSH frontend carriers. Credentials and
  /// private runtime addresses never belong to the presentation contract.
  List<Map<String, dynamic>> get transcriptEvents => List.unmodifiable(
    _records.map(
      (record) => Map<String, dynamic>.unmodifiable({
        ...record,
        if (record['seq'] case final int seq)
          if (_clientRequests[seq] case final String id) 'clientRequestId': id,
        if (record['params'] case final Map params)
          'params': Map<String, dynamic>.unmodifiable(
            params.cast<String, dynamic>(),
          ),
      }),
    ),
  );
  Future<bool> Function(String)? _approve;
  int _approvalEpoch = 0;
  void revokePendingSend() => _approvalEpoch++;
  Future<void>? _catalogRequest;
  Future<void> load() =>
      _catalogRequest ??= _load().whenComplete(() => _catalogRequest = null);
  bool get canCompose =>
      !loading &&
      _selected != null &&
      _recipient != null &&
      _status != 403 &&
      _status != 401;

  String? availabilityMessage(OpenMuseStrings strings) {
    if (loading) return null;
    if (_status != null) {
      return switch (_status) {
        401 => strings.commonRemoteAgentSignIn(),
        402 => strings.commonCloudInsufficient(),
        403 => strings.commonCloudAccessDenied(),
        429 when _quotaError == 'DAILY_POINTS_LIMIT' =>
          strings.commonCloudDailyLimit(),
        429 when _quotaError == 'CLOUD_CONCURRENCY_LIMIT' =>
          strings.commonCloudBusy(),
        429 => strings.commonRemoteAgentCapacity(),
        _ => strings.commonRemoteAgentUnavailable(),
      };
    }
    if (_selected == null) return strings.commonCloudNoWritableWorkspace();
    if (_recipient == null) return strings.commonCloudModelUnavailable();
    return null;
  }

  Future<void> refreshTasks() => _loadTasks();
  Future<void> selectTask(Map<String, dynamic>? task, {String? workspace}) =>
      _selectTask(task, workspace: workspace);
  Future<void> cancel() => _stop();

  /// The lease stream follows one runtime. An open task also has to notice
  /// when a different device starts a new runtime for that task.
  void setTaskViewVisible(bool visible) {
    if (!mounted || _taskViewVisible == visible) return;
    _taskViewVisible = visible;
    _scheduleTaskSync(delay: Duration.zero);
  }

  bool _uploadingInputs = false;
  Future<bool> send(
    String text, {
    required Future<bool> Function(String) approve,
    String? clientRequestId,
    TurnBatch? inputs,
  }) async {
    if (!canCompose || _sending || _busy) return false;
    _approve = approve;
    _uploadingInputs = inputs != null;
    if (inlineReplies) {
      if (text.trim().isEmpty) return false;
      _local = _LocalTurn(text.trim());
      _submissionRevision++;
      _input.clear();
    } else {
      _input.text = text;
    }
    final context = viewContext;
    try {
      final accepted = await _send(
        clientRequestId: inputs?.id ?? clientRequestId,
        promptText: inlineReplies ? text : null,
        inputs: inputs,
        retryExpiredLease: inputs == null,
      );
      if (accepted &&
          inlineReplies &&
          viewContext == context &&
          _task != null &&
          _selected != null &&
          rejectedPrompts != null) {
        await _saveRejection(_selected!, _task!, null);
      }
      if (mounted &&
          viewContext == context &&
          _local != null &&
          !hasInlineFailure) {
        setState(() => _local = null);
      }
      return accepted;
    } finally {
      _uploadingInputs = false;
      final queued = _queuedViewDraft;
      _queuedViewDraft = null;
      if (mounted &&
          queued != null &&
          queued.context == context &&
          viewContext == context) {
        _input.text = queued.text;
      }
    }
  }

  Future<bool> _consent(String recipient) async {
    final epoch = _approvalEpoch;
    final accepted = await (_approve?.call(recipient) ?? Future.value(false));
    return mounted && epoch == _approvalEpoch && accepted;
  }

  void _jumpToLatest() {} // DSH's shared surface owns transcript scrolling.
  void setState(VoidCallback update) {
    if (!mounted) return;
    update();
    _scheduleTaskSync();
    _projectTranscript();
    notifyListeners();
  }

  bool get _canSyncTask =>
      mounted &&
      _taskViewVisible &&
      _task != null &&
      _lease == null &&
      !loading &&
      !_sending;

  void _scheduleTaskSync({Duration delay = _taskSyncInterval}) {
    if (!_canSyncTask) {
      _taskSyncTimer?.cancel();
      _taskSyncTimer = null;
    } else if (_taskSyncTimer == null && !_taskSyncInProgress) {
      _taskSyncTimer = Timer(delay, () {
        _taskSyncTimer = null;
        unawaited(_syncTask());
      });
    }
  }

  Future<void> _syncTask() async {
    if (!_canSyncTask) return;
    final task = _task!;
    final epoch = _epoch;
    var nextDelay = _taskSyncInterval;
    _taskSyncInProgress = true;
    try {
      final record = await _api.json(_client, 'GET', '/tasks/$task');
      if (!_canSyncTask ||
          epoch != _epoch ||
          record['id'] != task ||
          record['workspaceId'] != _selected) {
        return;
      }
      final events = (record['events'] as List).cast<Map<String, dynamic>>();
      final cursor = _lastSequence(events);
      final active = record['activeLeaseRef'] as String?;
      if (cursor < _cursor || (cursor == _cursor && active == null)) return;
      setState(() {
        _records
          ..clear()
          ..addAll(events);
        _cursor = cursor;
        if (_local case final turn?) {
          if (events.any(turn.matches)) _local = null;
        }
        _lease = active;
        _status = null;
        _closed = active == null;
        _busy = active != null && _turnInProgress(events);
      });
      if (active != null) unawaited(_watch(active, ++_epoch));
    } on Object {
      // Keep the last successful transcript during a network interruption.
      nextDelay = const Duration(seconds: 15);
    } finally {
      _taskSyncInProgress = false;
      _scheduleTaskSync(delay: nextDelay);
    }
  }

  int _lastSequence(List<Map<String, dynamic>> events) => events.fold<int>(
    0,
    (cursor, event) =>
        cursor < (event['seq'] as int) ? event['seq'] as int : cursor,
  );

  bool _turnInProgress(List<Map<String, dynamic>> events) =>
      events.lastWhere(
        (event) => const [
          'user.text',
          'session.idle',
          'turn.failed',
          'lease.closed',
        ].contains(event['method']),
        orElse: () => const {},
      )['method'] ==
      'user.text';

  bool _loadedOnce = false;
  Future<void> _load() async {
    _catalogGeneration++;
    _replaceView();
    final previousWorkspace = _selected, previousTask = _task;
    setState(() {
      _loading = true;
      _status = null;
    });
    try {
      final data = await _api.json(_client, 'GET', '/workspaces');
      final items = (data['workspaces'] as List).cast<Map<String, dynamic>>();
      final workspaces = [
        for (final item in items)
          if (workspaceId == null || workspaceId == item['id'])
            (id: item['id'] as String, title: item['title'] as String),
      ];
      if (!mounted) return;
      // Older gateways return only the catalog. New gateways authorize the
      // catalog and task list together, avoiding a second mobile round trip.
      final taskData = data.containsKey('tasks')
          ? data
          : await _api.json(_client, 'GET', '/tasks');
      if (!mounted) return;
      final visibleIds = workspaces.map((w) => w.id).toSet();
      final tasks = (taskData['tasks'] as List)
          .cast<Map<String, dynamic>>()
          .where((t) => visibleIds.contains(t['workspaceId']))
          .toList();
      setState(() {
        _tasks = tasks;
        _workspaces = workspaces;
        _selected = workspaces.any((w) => w.id == previousWorkspace)
            ? previousWorkspace
            : workspaces.length == 1
            ? workspaces.single.id
            : null;
        _recipient = data['recipient'] as String?;
        _managedQuote = data['managedQuote'] as Map<String, dynamic>?;
        _selected ??= workspaces.isEmpty ? null : workspaces.first.id;
      });
      final activeTask = _tasks
          .where((task) => task['active'] == true)
          .firstOrNull;
      final previous = _tasks
          .where(
            (task) =>
                task['id'] == previousTask && task['workspaceId'] == _selected,
          )
          .firstOrNull;
      if (_loadedOnce) {
        await _selectTask(previous, workspace: _selected);
      } else if (activeTask != null || _tasks.isNotEmpty) {
        await _selectTask(activeTask ?? _tasks.first);
      }
      _loadedOnce = true;
    } on Object catch (error) {
      if (!mounted) return;
      final status = error is _Failure ? error.status : 0;
      if (status == 401 || status == 403) {
        revokePendingSend();
        _forgetLease();
        _workspaces = [];
        _tasks = [];
        _records.clear();
        _selected = _recipient = _task = null;
        _managedQuote = null;
        _loadedOnce = false;
      }
      setState(() => _status = status);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // Do not reuse a half-open catalog connection for a billable upload.
  // A response timeout is ambiguous, even if the proxy returns 408.
  Future<void> _postPrompt(String lease, String text, [String? batch]) async {
    final upload = http.Client();
    try {
      await _api.json(upload, 'POST', '/leases/$lease/prompt', {
        'text': text,
        if (batch != null) 'batchId': batch,
      });
    } finally {
      upload.close();
    }
  }

  // Reconcile with the authenticated journal. Never post a second prompt.
  Future<void> _reconcilePrompt(String lease, int epoch) async {
    final task = _task;
    if (task == null) return;
    try {
      final data = await _api
          .json(_client, 'GET', '/tasks/$task')
          .timeout(const Duration(seconds: 3));
      if (!mounted ||
          epoch != _epoch ||
          _task != task ||
          _lease != lease ||
          data['id'] != task ||
          data['workspaceId'] != _selected ||
          data['activeLeaseRef'] != lease)
        return;
      for (final event
          in (data['events'] as List).cast<Map<String, dynamic>>()) {
        if (_epoch != epoch || _lease != lease) break;
        final seq = event['seq'] as int;
        if (seq <= _cursor) continue;
        _cursor = seq;
        _event(event);
      }
    } on Object {
      // The existing lease stream can still confirm a late delivery.
    }
  }

  // Only retry allocation, and only after observing the previous task retire.
  // Never DELETE a lease on navigation: another client may be using it.
  Future<Map<String, dynamic>> _allocate(
    Map<String, Object?> body,
    int approval,
  ) async {
    try {
      return await _api.json(_client, 'POST', '/leases', body);
    } on _Failure catch (conflict) {
      final old = _detached;
      if (conflict.status != 409 ||
          conflict.code != 'ACCOUNT_LEASE_LIMIT' ||
          old == null ||
          old.workspace != _selected ||
          old.task == _task)
        rethrow;
      bool current() =>
          mounted &&
          approval == _approvalEpoch &&
          _task == body['taskId'] &&
          _selected == old.workspace &&
          _detached == old;
      for (final delay in [0, 300, 700, 1500, 2500, 3000]) {
        if (delay != 0)
          await Future<void>.delayed(Duration(milliseconds: delay));
        if (!current()) throw conflict;
        Map<String, dynamic> previous;
        try {
          previous = await _api
              .json(_client, 'GET', '/tasks/${old.task}')
              .timeout(const Duration(seconds: 2));
        } on Object {
          throw conflict;
        }
        if (!current() ||
            previous['id'] != old.task ||
            previous['workspaceId'] != old.workspace ||
            previous['events'] is! List)
          throw conflict;
        final active = previous['activeLeaseRef'];
        final events = (previous['events'] as List)
            .cast<Map<String, dynamic>>();
        if (_turnInProgress(events)) throw conflict;
        if (active == null) {
          // JSON omits undefined activeLeaseRef on the gateway. Wait for the
          // journal to record retirement before treating that as a free slot.
          if (previous['active'] == true) throw conflict;
          if (events.isEmpty || events.last['method'] != 'lease.closed')
            continue;
          _detached = null;
          return _api.json(_client, 'POST', '/leases', body);
        }
        if (active != old.lease) throw conflict;
      }
      throw conflict;
    }
  }

  ({String task, String workspace, String lease})? _detached;

  Future<bool> _send({
    bool retryExpiredLease = true,
    String? clientRequestId,
    TurnBatch? inputs,
    String? promptText,
  }) async {
    final text = (promptText ?? _input.text).trim();
    final workspace = _selected;
    final recipient = _recipient;
    if (text.isEmpty ||
        workspace == null ||
        recipient == null ||
        _sending ||
        _busy)
      return false;
    if (utf8.encode(text).length > 60000) {
      setState(() {
        _status = 413;
        _local?.failure = 413;
      });
      return false;
    }
    setState(() {
      _sending = true;
      _status = null;
    });
    final approvalEpoch = _approvalEpoch;
    final presentation = _local;
    String? attemptedLease;
    var retry = false, accepted = false;
    try {
      if (checkSharingOnEverySend) {
        final quote = _managedQuote;
        if (!await _consent(recipient) ||
            !identical(quote, _managedQuote) ||
            workspace != _selected ||
            recipient != _recipient)
          return false;
      }
      if (_task == null) {
        final task = await _api.json(_client, 'POST', '/tasks', {
          'workspaceId': workspace,
        });
        if (!mounted) return false;
        _task = task['id'] as String;
        _drafts.remove('draft.$workspace');
      }
      if (approvalEpoch != _approvalEpoch) return false;
      var lease = _lease;
      if (lease == null) {
        final approvedQuote = _managedQuote;
        // Only a server-scoped approval may survive a lease. The gateway
        // rechecks it against the current account before allocating a runtime.
        final scoped =
            approvedQuote?['consentScope'] is String &&
            (approvedQuote!['consentScope'] as String).isNotEmpty;
        final reuse = scoped && approvedQuote['accepted'] == true;
        if (!checkSharingOnEverySend && !reuse && !await _consent(recipient))
          return false;
        if (!mounted) return false;
        // Reconcile the transcript before opening another runtime. A closed
        // runtime can append its final event after our last SSE cursor; replaying
        // that historical event as live would close the replacement runtime UI.
        final record = await _api.json(_client, 'GET', '/tasks/$_task');
        if (!mounted) return false;
        if (record['id'] != _task || record['workspaceId'] != workspace) {
          throw const _Failure(404);
        }
        final history = (record['events'] as List).cast<Map<String, dynamic>>();
        setState(() {
          _records
            ..clear()
            ..addAll(history);
          _cursor = _lastSequence(history);
        });
        if (approvalEpoch != _approvalEpoch ||
            !identical(approvedQuote, _managedQuote))
          return false;
        final value = await _allocate({
          'workspaceId': workspace,
          'recipient': recipient,
          'taskId': _task,
          if (approvedQuote case final quote?)
            'managedQuote': {
              if (scoped) 'accepted': reuse,
              if (scoped) 'consentScope': quote['consentScope'],
              for (final field in [
                'modelId',
                'policyVersion',
                'priceVersion',
                'maxMicropoints',
                'tokenPricing',
              ])
                if (quote.containsKey(field)) field: quote[field],
            },
        }, approvalEpoch);
        _detached = null;
        lease = value['leaseRef'] as String;
        if (!mounted) {
          unawaited(_release(lease));
          return false;
        }
        setState(() {
          if (scoped && identical(approvedQuote, _managedQuote)) {
            _managedQuote = {...approvedQuote, 'accepted': true};
          }
          _lease = lease;
          _closed = false;
        });
      }
      if (approvalEpoch != _approvalEpoch) {
        if (lease != _lease) unawaited(_release(lease));
        return false;
      }
      final active = lease;
      final newSubscription = _eventsClient == null;
      setState(() => _busy = true);
      final promptCursor = _cursor;
      _local?.afterSeq = promptCursor;
      if (clientRequestId != null) {
        _pendingClientPrompt = (
          id: clientRequestId,
          task: _task!,
          text: text,
          afterSeq: promptCursor,
          view: _viewGeneration,
        );
      }
      attemptedLease = active;
      if (inputs == null) {
        await _postPrompt(active, text);
      } else {
        await inputs.deliver(
          (method, path, data) async {
            final uri = '/leases/$active/attachments$path';
            if (data is! List<int>)
              return _api.json(
                _client,
                method,
                uri,
                data as Map<String, Object?>?,
              );
            final response = await _api._request(
              _client,
              'PUT',
              '/api/openmuse/remote-agent/v1$uri',
              bytes: data,
            );
            final body = await response.stream
                .transform(utf8.decoder)
                .join()
                .timeout(const Duration(seconds: 15));
            if (response.statusCode != 200 || body.length > 1024)
              throw const InputFailure('upload');
            return jsonDecode(body) as Map<String, dynamic>;
          },
          () =>
              mounted &&
              active == _lease &&
              workspace == _selected &&
              recipient == _recipient &&
              approvalEpoch == _approvalEpoch,
          (id) => _postPrompt(active, text, id),
        );
      }
      accepted = true;
      _local = null;
      if (!mounted) return true;
      if (_lease != active) {
        _input.clear();
        return true;
      }
      setState(() {
        if (!_records.any(
          (event) =>
              event['method'] == 'user.text' &&
              (event['seq'] as int? ?? 0) > promptCursor &&
              event['params']['text'] == text,
        )) {
          _records.add({
            'method': 'user.text',
            'pending': true,
            if (inputs != null) 'requestId': inputs.id,
            'params': {'text': text},
          });
        }
        _input.clear();
      });
      if (_eventsClient == null) unawaited(_watch(active, ++_epoch));
      // The prompt is already committed. The sidebar may lag or be offline
      // without delaying the composer or turning success into a failed send.
      if (newSubscription) unawaited(_refreshAfterSend());
      _checkReply(active);
      _jumpToLatest();
    } on Object catch (error) {
      if (!mounted) return false;
      // A matching stream echo is authoritative even if the POST timed out.
      // Never release the composer or replay a journalled prompt on error.
      if (inputs != null) {
        if (!inputs.unknown && _pendingClientPrompt?.id == inputs.id) {
          _pendingClientPrompt = null;
        }
        if (mounted && identical(_local, presentation)) {
          setState(() {
            _local = null;
            _busy = false;
          });
        }
        rethrow;
      }
      final status = error is _Failure ? error.status : 0;
      if (inlineReplies &&
          attemptedLease != null &&
          attemptedLease == _lease &&
          (status == 408 || status == 0 || status >= 500) &&
          presentation?.confirmed != true) {
        await _reconcilePrompt(attemptedLease, _epoch);
        if (!mounted) return false;
      }
      if (presentation?.confirmed == true) {
        if (_lease == attemptedLease &&
            attemptedLease != null &&
            _eventsClient == null) {
          unawaited(_watch(attemptedLease, ++_epoch));
        }
        return true;
      }
      if (!accepted &&
          status == 409 &&
          !(error is _Failure && error.code == 'ACCOUNT_LEASE_LIMIT') &&
          attemptedLease == null &&
          _managedQuote != null) {
        try {
          final latest = await _api.json(_client, 'GET', '/workspaces');
          if (mounted && approvalEpoch == _approvalEpoch) {
            setState(() {
              _recipient = latest['recipient'] as String?;
              _managedQuote = latest['managedQuote'] as Map<String, dynamic>?;
            });
          }
        } on Object {
          // Preserve the current draft and show the conflict through the existing status.
        }
      }
      if (!accepted &&
          retryExpiredLease &&
          attemptedLease != null &&
          (status == 404 || status == 410) &&
          await _isRetiredLease(attemptedLease)) {
        if (!mounted) return false;
        _forgetLease();
        setState(() => _status = null);
        retry = true;
      } else {
        if (!mounted) return false;
        if (status == 404 || status == 410) _forgetLease();
        if (status == 402 &&
            !accepted &&
            presentation != null &&
            identical(_local, presentation) &&
            _task != null &&
            rejectedPrompts != null) {
          await _saveRejection(workspace, _task!, (
            text: presentation.text,
            cursor: _cursor,
          ));
          if (!mounted || !identical(_local, presentation)) return false;
        }
        setState(() {
          _local?.failure = status;
          _quotaError = error is _Failure ? error.code : null;
          _status = status;
          _busy = false;
        });
        // The server can have journalled a turn even when the POST response
        // was lost. Observe the existing lease without posting a second time.
        if (inlineReplies &&
            attemptedLease != null &&
            _lease == attemptedLease &&
            _eventsClient == null) {
          unawaited(_watch(attemptedLease, ++_epoch));
        }
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
    // A rejected prompt was not delivered. Keep its draft and task, and obtain
    // consent for a fresh runtime once; never replay an ambiguous network error.
    if (retry && mounted)
      return _send(
        retryExpiredLease: false,
        clientRequestId: clientRequestId,
        promptText: text,
      );
    return accepted;
  }

  Future<bool> _isRetiredLease(String lease) async {
    final task = _task;
    if (task == null || (_lease != null && _lease != lease)) return false;
    try {
      final record = await _api.json(_client, 'GET', '/tasks/$task');
      return mounted &&
          _task == task &&
          (_lease == null || _lease == lease) &&
          record['id'] == task &&
          record['workspaceId'] == _selected &&
          record['activeLeaseRef'] == null;
    } on Object {
      // A missing/unauthorized task or an unavailable server is not evidence of
      // normal expiry. Preserve the original failure in that case.
      return false;
    }
  }

  Future<void> _watch(String lease, int epoch) async {
    final client = _eventsClient = http.Client();
    var failures = 0;
    try {
      while (mounted && epoch == _epoch) {
        try {
          final response = await _api.open(
            client,
            'GET',
            '/leases/$lease/events',
            query: {'after': '$_cursor'},
          );
          if (response.statusCode != 200) {
            await response.stream.drain<void>();
            throw _Failure(response.statusCode);
          }
          if (mounted && epoch == _epoch && _reconnecting) {
            setState(() => _reconnecting = false);
          }
          await for (final line
              in response.stream
                  .transform(utf8.decoder)
                  .transform(const LineSplitter())
                  .timeout(const Duration(seconds: 32))) {
            if (!mounted || epoch != _epoch) return;
            if (!line.startsWith('data: ')) continue;
            final event = jsonDecode(line.substring(6)) as Map<String, dynamic>;
            final seq = event['seq'] as int;
            if (seq <= _cursor) continue;
            _cursor = seq;
            failures = 0;
            _event(event);
          }
          failures = 0;
        } on Object catch (error) {
          if (!mounted || epoch != _epoch) return;
          final status = error is _Failure ? error.status : 0;
          if (_closing && (status == 404 || status == 410)) return;
          if ((status == 404 || status == 410) &&
              await _isRetiredLease(lease)) {
            if (!mounted || epoch != _epoch || _lease != lease) return;
            _forgetLease();
            setState(() => _status = null);
            return;
          }
          if (!mounted || epoch != _epoch) return;
          if (status == 401 ||
              status == 410 ||
              status == 404 ||
              status == 409 ||
              ++failures >= 4) {
            if (status == 409) unawaited(_release(lease));
            _forgetLease();
            setState(() => _status = status);
            return;
          }
          setState(() => _reconnecting = true);
          await Future<void>.delayed(Duration(milliseconds: 400 * failures));
        }
      }
    } finally {
      client.close();
      if (identical(client, _eventsClient)) _eventsClient = null;
    }
  }

  void _event(Map<String, dynamic> frame) {
    if (!mounted) return;
    setState(() {
      // A successful new turn supersedes an earlier failure replayed from the
      // persistent transcript; keep the old failure in history, not the banner.
      if (frame['method'] == 'user.text' ||
          frame['method'] == 'assistant.text') {
        _status = null;
      }
      if (frame['method'] == 'user.text') {
        if (_local?.matches(frame) == true) {
          _local!.confirmed = true;
          _local = null;
        }
        final pending = _pendingClientPrompt;
        final seq = frame['seq'] as int;
        if (pending != null &&
            pending.task == _task &&
            pending.view == _viewGeneration &&
            seq > pending.afterSeq &&
            frame['params']['text'] == pending.text) {
          _clientRequests[seq] = pending.id;
          _pendingClientPrompt = null;
        }
        _busy = true;
        _records.removeWhere(
          (event) =>
              event['pending'] == true &&
              event['params']['text'] == frame['params']['text'],
        );
      }
      _records.add(frame);
    });
    switch (frame['method']) {
      case 'lease.closed':
        _forgetLease();
      case 'session.idle':
        _replyCheck?.cancel();
        setState(() => _busy = false);
      case 'turn.failed':
        _replyCheck?.cancel();
        setState(() {
          _busy = false;
          _status = 502;
        });
      case 'assistant.text':
        final text = (frame['params'] as Map?)?['text'];
        if (text is! String) return;
        if (text.isEmpty) return;
        _jumpToLatest();
    }
  }

  Future<void> _refreshAfterSend() async {
    try {
      await _loadTasks();
    } on Object {
      // Keep the existing list. Opening the task picker refreshes it again.
    }
  }

  // A half-open event stream can stall until the HTTP timeout. Read the
  // authoritative journal once, never resubmit a potentially billable prompt.
  void _checkReply(String lease) {
    _replyCheck?.cancel();
    final id = _task;
    final epoch = _epoch;
    if (id == null || !_busy) return;
    bool current() =>
        mounted && _epoch == epoch && _lease == lease && _task == id && _busy;
    _replyCheck = Timer(const Duration(seconds: 3), () async {
      if (!current()) return;
      try {
        final detail = await _api.json(_client, 'GET', '/tasks/$id');
        if (!current() ||
            detail['id'] != id ||
            detail['workspaceId'] != _selected ||
            detail['activeLeaseRef'] != lease)
          return;
        for (final event
            in (detail['events'] as List).cast<Map<String, dynamic>>()) {
          if (!current()) break;
          final seq = event['seq'] as int;
          if (seq <= _cursor) continue;
          _cursor = seq;
          _event(event);
        }
      } on Object {
        // SSE and its authenticated reconnect remain the primary transport.
      }
    });
  }

  Future<void> _loadTasks() async {
    final generation = ++_catalogGeneration;
    final data = await _api.json(_client, 'GET', '/tasks');
    if (mounted && generation == _catalogGeneration)
      setState(
        () => _tasks = (data['tasks'] as List).cast<Map<String, dynamic>>(),
      );
  }

  Future<void> _selectTask(
    Map<String, dynamic>? task, {
    String? workspace,
  }) async {
    revokePendingSend();
    if (_sending || _switching) return;
    _replaceView();
    setState(() => _switching = true);
    final scope = _task ?? 'draft.${_selected ?? ''}';
    _drafts[scope] = _input.text;
    try {
      if (_lease != null && _task != null && _selected != null) {
        _detached = (task: _task!, workspace: _selected!, lease: _lease!);
      }
      // Navigation only detaches the observer; it never cancels accepted work.
      _epoch++;
      _eventsClient?.close();
      _eventsClient = null;
      if (!mounted) return;
      final record = task == null
          ? null
          : await _api.json(_client, 'GET', '/tasks/${task['id']}');
      if (!mounted) return;
      final events =
          (record?['events'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      final rejection = await _restoreRejection(
        task?['workspaceId'] as String?,
        task?['id'] as String?,
        events,
      );
      if (!mounted) return;
      setState(() {
        final previousStore = _store;
        _store = DshConversationStore();
        unawaited(previousStore.dispose());
        _task = task?['id'] as String?;
        _selected = workspace ?? task?['workspaceId'] as String? ?? _selected;
        _records.clear();
        _cursor = 0;
        _closed = false;
        _busy = false;
        _local = rejection;
        _status = rejection?.failure;
        _records.addAll(events);
        _cursor = _lastSequence(events);
        _input.text = _drafts[_task ?? 'draft.${_selected ?? ''}'] ?? '';
        _lease = record?['activeLeaseRef'] as String?;
        _busy = _lease != null && _turnInProgress(events);
      });
      final active = _lease;
      if (active != null) unawaited(_watch(active, ++_epoch));
      _jumpToLatest();
    } on Object catch (error) {
      if (mounted)
        setState(() => _status = error is _Failure ? error.status : 0);
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  void _forgetLease() {
    _replyCheck?.cancel();
    _epoch++;
    _eventsClient?.close();
    _eventsClient = null;
    setState(() {
      _lease = null;
      _busy = false;
      _reconnecting = false;
      _closed = true;
    });
  }

  Future<void> _release(String lease) async {
    final client = http.Client();
    try {
      await _api.json(client, 'DELETE', '/leases/$lease');
    } on Object {
      /* The server also expires the lease. */
    } finally {
      client.close();
    }
  }

  Future<void> _stop() async {
    final lease = _lease;
    if (lease == null || _sending) return;
    setState(() {
      _sending = true;
      _closing = true;
      _status = null;
    });
    try {
      await _api.json(_client, 'DELETE', '/leases/$lease');
      if (mounted) _forgetLease();
    } on Object catch (error) {
      if (!mounted) return;
      final status = error is _Failure ? error.status : 0;
      if (status == 404 || status == 410) {
        _forgetLease();
      } else {
        setState(() => _status = status);
        if (_eventsClient == null) unawaited(_watch(lease, ++_epoch));
      }
    } finally {
      if (mounted)
        setState(() {
          _sending = false;
          _closing = false;
        });
    }
  }

  Future<Map<String, dynamic>> preview(String resource) async {
    final task = _task;
    if (task == null) throw const _Failure(404);
    return _api.json(_client, 'GET', '/tasks/$task/resources/$resource');
  }

  String? resourceAt(int seq) {
    for (final record in _records) {
      if (record['seq'] == seq && record['method'] == 'artifact.ready') {
        return record['params']['resourceRef'] as String?;
      }
    }
    return null;
  }

  // The gateway replays the complete append-only task journal. Unlike a
  // lease or a client request id, its user turn survives process restarts.
  static String _inputKey(int turn, String text) =>
      'turn-$turn-${resourceDigest(utf8.encode(text))}';

  String? inputMessageKey(String batch) {
    var turn = 0;
    for (final record in _records) {
      if (record['method'] != 'user.text') continue;
      turn++;
      if ((record['requestId'] ?? _clientRequests[record['seq']]) == batch) {
        return _inputKey(turn, record['params']['text'] as String);
      }
    }
    return null;
  }

  void _projectTranscript() {
    final events = <DshWireEvent>[];
    var turn = 0;
    final local = _local;
    final visible = local == null || _uploadingInputs
        ? _records
        : _records.followedBy([
            {
              'method': 'user.text',
              'params': {'text': local.text},
            },
          ]);
    for (final record in visible) {
      final seq = record['seq'] as int? ?? (_cursor + 1);
      final p =
          (record['params'] as Map?)?.cast<String, Object?>() ??
          <String, Object?>{};
      String? type;
      JsonMap data = {};
      switch (record['method']) {
        case 'user.text':
          turn++;
          type = 'user/message';
          data = {
            'turn': turn,
            'source': {
              'kind': 'user',
              if (inlineReplies &&
                  (record['seq'] != null || record['requestId'] != null))
                'rpcId': _inputKey(turn, p['text'] as String? ?? '')
              else if ((record['requestId'] ?? _clientRequests[seq])
                  case final String id)
                'rpcId': id,
            },
            'content': [
              {'type': 'text', 'text': p['text'] ?? ''},
            ],
          };
        case 'assistant.text':
          type = 'assistant/message';
          data = {
            'turn': turn,
            'message': {
              'content': [
                {'type': 'text', 'text': p['text'] ?? ''},
              ],
            },
          };
        case 'tool.call':
          type = 'tool/call';
          // Preserve the SDK command JSON as arguments, not a second UI grammar.
          data = {
            'turn': turn,
            'callId': p['callId'],
            'name': p['name'],
            'arguments': p['text'] ?? '',
          };
        case 'tool.result':
          type = 'tool/result';
          data = {
            'turn': turn,
            'message': {
              'toolCallId': p['callId'],
              'isError': p['failed'] == true,
              'content': [
                {'type': 'text', 'text': p['text'] ?? ''},
              ],
            },
          };
        case 'artifact.ready':
          final file = TaskArtifact.parse(_task, _selected, p);
          if (file == null) continue;
          type = 'deliverables/presented';
          data = {
            'turn': turn,
            'files': [
              {'path': file.name, 'description': null},
            ],
          };
        case 'session.idle':
          type = 'turn/end';
          data = {
            'turn': turn,
            'reason': {'kind': 'completed'},
          };
        case 'turn.failed':
          type = 'turn/end';
          data = {
            'turn': turn,
            'reason':
                inlineReplies &&
                    identical(record, _records.last) &&
                    local == null
                ? {'kind': 'completed'}
                : {
                    'kind': 'error',
                    'error': {'code': 'TURN_FAILED'},
                  },
          };
      }
      if (type != null)
        events.add(
          DshWireEvent.fromJson({
            'seq': seq,
            'time': 0,
            'type': type,
            'data': data,
          }),
        );
    }
    store.apply(
      DshSnapshotFrame(
        header: {'id': _task ?? 'cloud-draft'},
        cursor: _cursor + 1,
        records: events,
        hasMore: false,
        projections: {
          'values': {
            'title':
                _tasks.where((x) => x['id'] == _task).firstOrNull?['title'] ??
                '',
            'modelSelection': {
              'next': {'provider': _recipient ?? ''},
            },
          },
        },
      ),
    );
    store.setRunning(_busy);
    if (_loading || _switching || _selected == null || _reconnecting)
      store.connecting(_task ?? 'cloud-draft', reconnecting: _reconnecting);
  }

  @override
  void dispose() {
    _disposed = true;
    revokePendingSend();
    _epoch++;
    _taskSyncTimer?.cancel();
    _replyCheck?.cancel();
    _eventsClient?.close();
    _client.close();
    _input.dispose();
    unawaited(store.dispose());
    // Unmounting a view must not cancel server-owned accepted work.
    super.dispose();
  }
}

Future<bool> approveRemoteAgentSend(
  BuildContext context,
  String recipient, {
  String? budgetMicropoints,
  Map<String, dynamic>? tokenPricing,
  String? noticeUrl,
  Future<bool> Function(String? price)? requestSharing,
}) async {
  final s = stringsOf(context);
  if (budgetMicropoints != null &&
      !RegExp(r'^[1-9][0-9]{0,15}$').hasMatch(budgetMicropoints)) {
    return false;
  }
  String? priceNotice;
  if (tokenPricing != null) {
    final input = tokenPricing['inputMicropointsPerToken'];
    final output = tokenPricing['outputMicropointsPerToken'];
    final daily = tokenPricing['freeDailyMicropoints'];
    if (budgetMicropoints != null ||
        input is! int ||
        input <= 0 ||
        output is! int ||
        output <= 0 ||
        daily is! int ||
        daily <= 0 ||
        daily % 1000000 != 0)
      return false;
    priceNotice = s.commonCloudTokenPrice(
      inputRate: input.toString(),
      outputRate: output.toString(),
      daily: (daily ~/ 1000000).toString(),
    );
  }
  final points = budgetMicropoints == null
      ? null
      : _points(budgetMicropoints, roundUp: true);
  if (requestSharing != null) {
    return requestSharing(
      points == null
          ? priceNotice
          : s.commonManagedSessionReserve(points: points),
    );
  }
  return await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: Text(s.commonRemoteAgentConsentTitle()),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(s.commonRemoteAgentConsentMessage(recipient: recipient)),
              if (priceNotice case final text?) ...[
                const SizedBox(height: 12),
                Text(text),
              ],
              if (points case final value?) ...[
                const SizedBox(height: 12),
                Text(s.commonManagedSessionReserve(points: value)),
              ],
              if (noticeUrl case final url?) ...[
                const SizedBox(height: 8),
                SelectableText(url),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(s.commonRemoteAgentDecline()),
            ),
            FilledButton(
              key: const ValueKey('remote-agent-consent'),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(s.commonRemoteAgentAllow()),
            ),
          ],
        ),
      ) ??
      false;
}

/// Small-screen Flutter presentation. Desktop/Web use the native DSH frontend.
final class RemoteAgentConversation extends StatefulWidget {
  const RemoteAgentConversation({
    super.key,
    required this.controller,
    this.showComposer = false,
    this.onEdit,
    this.onRetry,
    this.onOpenArtifact,
  });
  final Future<void> Function(TaskArtifact)? onOpenArtifact;
  final RemoteAgentController controller;
  final bool showComposer;
  final ValueChanged<String>? onEdit;
  final ValueChanged<String>? onRetry;

  @override
  State<RemoteAgentConversation> createState() =>
      _RemoteAgentConversationState();
}

final class _RemoteAgentConversationState
    extends State<RemoteAgentConversation> {
  late final AppLifecycleListener _lifecycle;
  bool _pageVisible = false;
  RemoteAgentController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _updateVisibility);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Retained workspace pages and mobile tabs share this activity signal.
    _pageVisible = TickerMode.valuesOf(context).enabled;
    _updateVisibility(WidgetsBinding.instance.lifecycleState);
  }

  void _updateVisibility(AppLifecycleState? state) =>
      controller.setTaskViewVisible(
        _pageVisible &&
            (state == null ||
                state == AppLifecycleState.resumed ||
                state == AppLifecycleState.inactive),
      );

  @override
  void didUpdateWidget(RemoteAgentConversation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == controller) return;
    oldWidget.controller.setTaskViewVisible(false);
    _updateVisibility(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    controller.setTaskViewVisible(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => Column(
      children: [
        if (controller.loading) const LinearProgressIndicator(),
        if (!controller.hasInlineFailure)
          if (controller.availabilityMessage(stringsOf(context))
              case final message?)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(child: Text(message)),
                  TextButton(
                    onPressed: controller.loading ? null : controller.load,
                    child: Text(stringsOf(context).commonRemoteAgentRetry()),
                  ),
                ],
              ),
            ),
        if (controller.selectedWorkspace == null)
          const Spacer()
        else
          Expanded(
            child: DshConversationSurface(
              store: controller.store,
              compactMessages: controller.inlineReplies,
              submissionRevision: controller.inlineReplies
                  ? controller._submissionRevision
                  : null,
              activeProcessLabel: _phase(controller) == _Phase.working
                  ? const _ProgressLabel(_Phase.working)
                  : null,
              replyFooter: controller.inlineReplies
                  ? _replyFooter(controller, widget.onEdit, widget.onRetry)
                  : null,
              showHeader: false,
              showComposer: widget.showComposer,
              composer: controller.draft,
              composerModelLabel: controller.recipient,
              allowPresentedReveal: false,
              onSend: (text, {mode = 'queue'}) async {
                final sent = await controller.send(
                  text,
                  approve: (recipient) => approveRemoteAgentSend(
                    context,
                    recipient,
                    budgetMicropoints: controller.budgetMicropoints,
                    tokenPricing: controller.tokenPricing,
                    noticeUrl: controller.modelNotice,
                  ),
                );
                if (!sent) throw const DshSendDeclined();
              },
              onCancel: controller.cancel,
              onFallbackRequested: () {},
              onOpenPresentedFile: (seq, index, action) async {
                final artifact = controller.artifactAt(seq);
                if (artifact == null || index != 0 || action != 'open')
                  throw StateError('Unavailable task file');
                final open = widget.onOpenArtifact;
                if (open != null) return open(artifact);
                if (_officeTypes[artifact.mediaType] != 'docx')
                  throw StateError('No resource handler');
                final resource = controller.resourceAt(seq);
                if (resource == null) throw StateError('Missing task resource');
                final task = controller.selectedTask;
                final data = await controller.preview(resource);
                if (!context.mounted || controller.selectedTask != task) return;
                final preview = data['preview'] as Map?;
                await showDialog<void>(
                  context: context,
                  builder: (dialog) => AlertDialog(
                    title: Text(stringsOf(context).commonCloudDocument()),
                    content: SingleChildScrollView(
                      child: SelectableText(
                        (preview?['text'] ??
                                (data['paragraphs'] as List?)?.join('\n\n') ??
                                data['text'] ??
                                '')
                            .toString(),
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialog),
                        child: Text(
                          MaterialLocalizations.of(dialog).closeButtonLabel,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    ),
  );
}
