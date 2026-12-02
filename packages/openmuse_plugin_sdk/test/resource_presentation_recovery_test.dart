import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'resource_close_barrier_test.dart' as fixture;

ResourceEditorSession makeSession({
  bool offline = false,
  bool observedVersion = false,
  bool pinned = false,
  ResourceSessionLifetime? lifetime,
}) {
  final base = fixture.session();
  final record = ResourceRecord.fromJson({
    ...base.record.toJson(),
    'readOnly': offline,
  });
  base.dispose();
  return ResourceEditorSession(
    opened: OpenedResource(
      reference: record.reference(pin: observedVersion || pinned),
      content: ResourceContent(record, [], sourceOffline: offline),
      versionPinned: pinned,
    ),
    allowEditing: !offline,
    requestedEditing: true,
    lifetime: lifetime,
    commitContent: (_, _, _) async => record,
    onOpened: (_) {},
    onChanged: (_) {},
  );
}

class CloseOwner {
  CloseOwner() {
    participant = ResourceCloseParticipant(
      prepare: (sessions) async {
        prepared++;
        closing = sessions;
        return Ticket(this);
      },
    );
  }
  late final ResourceCloseParticipant participant;
  Set<ResourceEditorSession> closing = {};
  bool reject = false;
  Completer<void>? commitGate;
  VoidCallback? onCommit;
  int prepared = 0, commits = 0, cancels = 0;
}

class Ticket implements PreparedResourceClose {
  Ticket(this.owner);
  final CloseOwner owner;
  bool active = true;
  @override
  bool get isActive => active;
  @override
  Future<void> checkpoint() async {
    if (owner.reject) throw StateError('checkpoint unavailable');
    for (final s in owner.closing) {
      s.markDirty(false);
    }
  }

  @override
  Future<void> commit() async {
    owner.onCommit?.call();
    await owner.commitGate?.future;
    owner.commits++;
    active = false;
  }

  @override
  void cancel() {
    owner.cancels++;
    active = false;
  }
}

class BoundView extends StatefulWidget {
  const BoundView(this.session, this.owner, {super.key, this.onBound});
  final ResourceEditorSession session;
  final CloseOwner owner;
  final VoidCallback? onBound;
  @override
  State<BoundView> createState() => BoundViewState();
}

class BoundViewState extends State<BoundView> {
  bool bound = false;
  @override
  void initState() {
    super.initState();
    scheduleMicrotask(() {
      if (!mounted || !widget.session.isPresentationActive) return;
      widget.session.closeParticipant = widget.owner.participant;
      widget.session.reportOpened();
      widget.session.reportPresentationReady();
      bound = true;
      widget.onBound?.call();
    });
  }

  @override
  Widget build(BuildContext context) => Text(
    '${widget.session.allowEditing ? 'editable' : 'readonly'}:${identical(ResourceEditorSessionScope.maybeOf(context), widget.session)}',
  );
}

void main() {
  test(
    'live and pinned intent remain presentation-local across metadata, owner observation and commit',
    () async {
      final live = makeSession(offline: true, observedVersion: true);
      final pinned = makeSession(offline: true, pinned: true);
      live.observeDisplayMetadata(
        identity: live.record.identity,
        name: 'Updated label',
      );
      expect(live.opened.versionPinned, isFalse);
      pinned.observeSharedCheckpoint(live);
      expect(pinned.opened.versionPinned, isTrue);
      live.observeSharedCheckpoint(pinned);
      expect(live.opened.versionPinned, isFalse);
      final writable = makeSession(observedVersion: true);
      writable.enterEditing();
      await writable.commit([]);
      expect(writable.opened.reference.version, isNotNull);
      expect(writable.opened.versionPinned, isFalse);
      live.dispose();
      pinned.dispose();
      writable.dispose();
    },
  );
  test(
    'a fixed-version offline presentation cannot request live reauthorization',
    () {
      final pinned = makeSession(offline: true, pinned: true);
      expect(
        () => pinned.configureSourceRecovery(
          reload: () async => makeSession(),
          builder: (_, _) => const SizedBox(),
        ),
        throwsA(
          isA<ResourceFailure>().having(
            (e) => e.code,
            'code',
            'RESOURCE_RECOVERY_UNSUPPORTED',
          ),
        ),
      );
      pinned.dispose();
    },
  );
  test(
    'a fresh fixed-version result is rejected before live authority adoption',
    () async {
      final live = makeSession(offline: true, observedVersion: true);
      final pinned = makeSession(pinned: true);
      live.configureSourceRecovery(
        reload: () async => pinned,
        builder: (_, _) => const SizedBox(),
      );
      expect(await live.recoverOriginalSource(), isFalse);
      expect(identical(live.currentPresentation, live), isTrue);
      expect(pinned.isPresentationActive, isFalse);
      live.dispose();
    },
  );
  testWidgets(
    'fresh admission replaces the view in place, retaining readonly policy and one close owner',
    (t) async {
      final root = makeSession(offline: true),
          next = makeSession(),
          owner = CloseOwner();
      var loads = 0, opened = 0;
      final childKey = GlobalKey<BoundViewState>();
      root.capturePresentationState = () => 'opaque-selection';
      root.configureSourceRecovery(
        reload: () async {
          loads++;
          return next;
        },
        builder: (_, session) =>
            BoundView(session, owner, onBound: () => opened++),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResourceEditorSessionScope(
              session: root,
              child: BoundView(root, owner, key: childKey),
            ),
          ),
        ),
      );
      await t.pump();
      final originalState = childKey.currentState;
      await t.tap(find.byKey(const ValueKey('resource-recover-original')));
      await t.pumpAndSettle();
      expect(loads, 1);
      expect(opened, 1);
      expect(root.currentPresentation, same(next));
      expect(root.allowEditing, isFalse);
      expect(next.allowEditing, isTrue);
      expect(next.initialPresentationState, 'opaque-selection');
      expect(childKey.currentState, same(originalState));
      expect(find.text('editable:true'), findsOneWidget);
      expect(find.text('readonly:true'), findsNothing);
      expect(await root.recoverOriginalSource(), isFalse);
      next.markDirty(true);
      owner.reject = true;
      expect(await root.prepareToClose(), isFalse);
      expect(next.isPresentationActive, isTrue);
      expect(next.dirty, isTrue);
      expect(owner.closing, containsAll([root, next]));
      owner.reject = false;
      expect(await root.prepareToClose(), isTrue);
      expect(await root.finalizeToClose(), isTrue);
      expect(owner.prepared, 2);
      expect(owner.commits, 1);
      await t.pumpWidget(const SizedBox());
      root.dispose();
      await next.released;
    },
  );

  testWidgets(
    'a denied fresh read hides the stale body and never mounts another owner',
    (t) async {
      final root = makeSession(offline: true), owner = CloseOwner();
      var builds = 0;
      root.configureSourceRecovery(
        reload: () async => throw const ResourceFailure('DENIED'),
        builder: (_, session) {
          builds++;
          return BoundView(session, owner);
        },
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResourceEditorSessionScope(
              session: root,
              child: BoundView(root, owner),
            ),
          ),
        ),
      );
      await t.pump();
      final run = root.recoverOriginalSource();
      await t.pumpAndSettle();
      expect(await run, isFalse);
      expect(builds, 0);
      expect(find.text('readonly:true'), findsNothing);
      expect(root.currentPresentation, same(root));
      await t.pumpWidget(const SizedBox());
      root.dispose();
    },
  );

  testWidgets(
    'late original read cannot acquire a presentation after close preparation',
    (t) async {
      final root = makeSession(offline: true),
          next = makeSession(),
          owner = CloseOwner();
      final read = Completer<ResourceEditorSession>();
      var builds = 0;
      root.configureSourceRecovery(
        reload: () => read.future,
        builder: (_, session) {
          builds++;
          return BoundView(session, owner);
        },
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResourceEditorSessionScope(
              session: root,
              child: BoundView(root, owner),
            ),
          ),
        ),
      );
      await t.pump();
      final run = root.recoverOriginalSource();
      expect(await root.prepareToClose(), isTrue);
      read.complete(next);
      await t.pumpAndSettle();
      expect(await run, isFalse);
      expect(builds, 0);
      expect(next.isPresentationActive, isFalse);
      expect(await root.finalizeToClose(), isTrue);
      await t.pumpWidget(const SizedBox());
      root.dispose();
    },
  );

  testWidgets(
    'account retirement rejects a late read without changing old authority',
    (t) async {
      final lifetime = ResourceSessionLifetime();
      final root = makeSession(offline: true, lifetime: lifetime),
          next = makeSession(lifetime: lifetime),
          owner = CloseOwner();
      final read = Completer<ResourceEditorSession>();
      root.configureSourceRecovery(
        reload: () => read.future,
        builder: (_, session) => BoundView(session, owner),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResourceEditorSessionScope(
              session: root,
              child: BoundView(root, owner),
            ),
          ),
        ),
      );
      await t.pump();
      final run = root.recoverOriginalSource();
      lifetime.invalidate();
      read.complete(next);
      await t.pumpAndSettle();
      expect(await run, isFalse);
      expect(root.allowEditing, isFalse);
      expect(next.isPresentationActive, isFalse);
      expect(find.text('readonly:true'), findsNothing);
      await t.pumpWidget(const SizedBox());
      root.dispose();
      lifetime.dispose();
    },
  );

  test(
    'offline provenance is readonly and remains outside record wire encoding',
    () {
      final base = makeSession();
      expect(
        () => ResourceContent(base.record, [], sourceOffline: true),
        throwsA(isA<ResourceFailure>()),
      );
      final offline = makeSession(offline: true);
      expect(offline.opened.sourceOffline, isTrue);
      expect(offline.record.toJson().containsKey('sourceOffline'), isFalse);
      base.dispose();
      offline.dispose();
    },
  );
  testWidgets(
    'parent close includes both recovered child presentations once and survives child checkpoint rejection',
    (t) async {
      final parent = fixture.session(),
          root = makeSession(offline: true),
          next = makeSession();
      final parentRecord = ResourceRecord.fromJson({
        ...parent.record.toJson(),
        'identity': {...parent.record.identity.toJson(), 'resource': 'parent'},
        'descriptor': {
          ...parent.record.descriptor.toJson(),
          'resourceRef': 'parent',
        },
      });
      parent.dispose();
      final container = ResourceEditorSession(
        opened: OpenedResource(
          reference: parentRecord.reference(),
          content: ResourceContent(parentRecord, []),
        ),
        allowEditing: true,
        commitContent: (_, _, _) async => parentRecord,
        onOpened: (_) {},
        onChanged: (_) {},
      );
      final outer = CloseOwner(), inner = CloseOwner();
      container.closeParticipant = outer.participant;
      final remove = container.addDependentSession(root);
      root.configureSourceRecovery(
        reload: () async => next,
        builder: (_, s) => BoundView(s, inner),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResourceEditorSessionScope(
              session: root,
              child: BoundView(root, inner),
            ),
          ),
        ),
      );
      await t.pump();
      final recover = root.recoverOriginalSource();
      await t.pumpAndSettle();
      expect(await recover, isTrue);
      inner.reject = true;
      next.markDirty(true);
      expect(await container.prepareToClose(), isFalse);
      expect(outer.commits, 0);
      expect(inner.commits, 0);
      expect(inner.closing, containsAll([root, next]));
      inner.reject = false;
      expect(await container.prepareToClose(), isTrue);
      expect(await container.finalizeToClose(), isTrue);
      expect(outer.commits, 1);
      expect(inner.commits, 1);
      expect(inner.prepared, 2);
      expect(root.closeFinalized, isTrue);
      expect(next.closeFinalized, isTrue);
      await t.pumpWidget(const SizedBox());
      remove();
      container.dispose();
      root.dispose();
    },
  );
  test(
    'fresh view receives the latest local selection intent after the original read finishes',
    () async {
      final root = makeSession(offline: true), next = makeSession();
      final read = Completer<ResourceEditorSession>();
      var selection = 'before-read';
      Object? accepted;
      next.acceptPresentationState = (state) => accepted = state;
      root.capturePresentationState = () => selection;
      root.configureSourceRecovery(
        reload: () => read.future,
        builder: (_, _) => const SizedBox(),
      );
      next.reportPresentationReady();
      final recovery = root.recoverOriginalSource();
      selection = 'user-moved-during-read';
      read.complete(next);
      expect(await recovery, isTrue);
      expect(next.initialPresentationState, 'user-moved-during-read');
      expect(accepted, 'user-moved-during-read');
      root.dispose();
    },
  );
  testWidgets(
    'final owner commit fences late children and cancellation through every retained presentation alias',
    (t) async {
      final root = makeSession(offline: true), next = makeSession();
      final base = fixture.session();
      final childRecord = ResourceRecord.fromJson({
        ...base.record.toJson(),
        'identity': {
          ...base.record.identity.toJson(),
          'resource': 'late-child',
        },
        'descriptor': {
          ...base.record.descriptor.toJson(),
          'resourceRef': 'late-child',
        },
      });
      base.dispose();
      final child = ResourceEditorSession(
        opened: OpenedResource(
          reference: childRecord.reference(),
          content: ResourceContent(childRecord, []),
        ),
        allowEditing: true,
        commitContent: (_, _, _) async => childRecord,
        onOpened: (_) {},
        onChanged: (_) {},
      );
      final owner = CloseOwner();
      root.configureSourceRecovery(
        reload: () async => next,
        builder: (_, s) => BoundView(s, owner),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResourceEditorSessionScope(
              session: root,
              child: BoundView(root, owner),
            ),
          ),
        ),
      );
      await t.pump();
      final recovery = root.recoverOriginalSource();
      await t.pumpAndSettle();
      expect(await recovery, isTrue);
      expect(await next.prepareToClose(), isTrue);
      final gate = Completer<void>();
      owner.commitGate = gate;
      var childRejected = false, cancelRejected = false;
      VoidCallback? remove;
      owner.onCommit = () {
        try {
          remove = root.addDependentSession(child);
        } on ResourceFailure catch (e) {
          childRejected = e.code == 'RESOURCE_CLOSE_COMMITTING';
        }
        try {
          root.cancelClosePreparation();
        } on ResourceFailure catch (e) {
          cancelRejected = e.code == 'CLOSE_ALREADY_COMMITTING';
        }
      };
      final closing = next.finalizeToClose();
      await t.pump();
      gate.complete();
      final closed = await closing;
      remove?.call();
      await t.pumpWidget(const SizedBox());
      root.dispose();
      child.dispose();
      expect(closed, isTrue);
      expect(childRejected, isTrue);
      expect(cancelRejected, isTrue);
    },
  );
  testWidgets(
    'a later temporary reconnect failure cannot clear an already observed read denial',
    (t) async {
      final root = makeSession(offline: true), owner = CloseOwner();
      var reads = 0;
      root.configureSourceRecovery(
        reload: () async {
          if (reads++ == 0) throw const ResourceFailure('DENIED');
          throw StateError('temporary source unavailable');
        },
        builder: (_, session) => BoundView(session, owner),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResourceEditorSessionScope(
              session: root,
              child: BoundView(root, owner),
            ),
          ),
        ),
      );
      await t.pump();
      final denied = root.recoverOriginalSource();
      await t.pumpAndSettle();
      expect(await denied, isFalse);
      expect(find.text('readonly:true'), findsNothing);
      final retry = root.recoverOriginalSource();
      await t.pumpAndSettle();
      expect(await retry, isFalse);
      expect(find.text('readonly:true'), findsNothing);
      await t.pumpWidget(const SizedBox());
      root.dispose();
    },
  );
}
