part of 'resource_capabilities.dart';

/// A presentation replacement does not create a new content owner or mutate
/// an older readonly presentation's authority. The original owner adapter
/// performs the transactional authority transfer when the fresh view binds.
final class _ResourcePresentationRecovery {
  _ResourcePresentationRecovery(this.root, this.reload, this.builder)
    : current = root,
      members = [root];
  final ResourceEditorSession root;
  final Future<ResourceEditorSession> Function() reload;
  final Widget Function(BuildContext, ResourceEditorSession) builder;
  final List<ResourceEditorSession> members;
  ResourceEditorSession current;
  ResourceEditorSession? pending;
  Future<bool>? _running;
  bool closing = false, denied = false;
  int _generation = 0;
  Object? failure;

  bool get available =>
      root.isPresentationActive &&
      !closing &&
      identical(current, root) &&
      members.length < 8;
  void changed() {
    root._notifyPresentationChange();
  }

  void beginClose() {
    closing = true;
    _generation++;
    // A bound lease belongs to the close forest, including on failure. An
    // unbound pending view is cancelled before it can acquire an owner.
    final next = pending;
    if (next != null &&
        next.closeParticipant == null &&
        next.releaseForClose == null &&
        !next._reported) {
      pending = null;
      members.remove(next);
      next.dispose();
    }
  }

  void cancelClose() {
    closing = false;
  }

  Future<bool> recover() => _running ??= _recover().whenComplete(() {
    _running = null;
    changed();
  });
  Future<bool> _recover() async {
    if (!available) return false;
    final generation = ++_generation;
    failure = null;
    changed();
    ResourceEditorSession? next;
    try {
      next = await reload();
      if (generation != _generation ||
          !available ||
          !identical(next.lifetime, root.lifetime) ||
          next.ownershipScope != root.ownershipScope ||
          !next.isPresentationActive ||
          !next.allowEditing ||
          next.opened.sourceOffline ||
          next.opened.versionPinned ||
          next.opened.fromSnapshot) {
        next.dispose();
        return false;
      }
      next._recovery = this;
      members.add(next);
      next.addListener(changed);
      pending = next;
      changed();
      final ready = await next.presentationReady;
      if (!ready) throw const ResourceFailure('RESOURCE_PRESENTATION_FAILED');
      if (generation != _generation ||
          closing ||
          !root.isPresentationActive ||
          !next.isPresentationActive)
        return false;
      // Capture at activation, after both the source read and owner binding.
      // Local selection changes made while either operation awaited must win.
      final state = current.capturePresentationState?.call();
      next.initialPresentationState = state;
      next.acceptPresentationState?.call(state);
      current = next;
      pending = null;
      denied = false;
      changed();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (identical(current, next) && next!.isPresentationActive && !closing)
          unawaited(next.onPlacementRestored?.call() ?? Future.value());
      });
      return true;
    } on Object catch (error) {
      if (generation != _generation || !root.isPresentationActive) return false;
      failure = error;
      denied =
          denied ||
          error is ResourceFailure &&
              {
                'DENIED',
                'NOT_FOUND',
                'RESOURCE_SESSION_CLOSED',
              }.contains(error.code);
      // Never drop a bound retryable lease on an unsuccessful presentation.
      // It remains offstage and participates in the containing close barrier.
      if (next != null &&
          next.closeParticipant == null &&
          next.releaseForClose == null &&
          !next._reported) {
        next.removeListener(changed);
        members.remove(next);
        next.dispose();
      }
      pending = null;
      changed();
      return false;
    }
  }

  void disposePresentations() {
    closing = true;
    _generation++;
    for (final member in members.toList()) {
      if (identical(member, root)) continue;
      member.removeListener(changed);
      member.dispose();
    }
  }
}

final class _ResourceRecoverySurface extends StatefulWidget {
  const _ResourceRecoverySurface({
    required this.session,
    required this.initialChild,
    this.builder,
  });
  final ResourceEditorSession session;
  final Widget initialChild;
  final Widget Function(BuildContext, ResourceEditorSession)? builder;
  @override
  State<_ResourceRecoverySurface> createState() =>
      _ResourceRecoverySurfaceState();
}

final class _ResourceRecoverySurfaceState
    extends State<_ResourceRecoverySurface> {
  @override
  void initState() {
    super.initState();
    _listen(widget.session, true);
  }

  void _listen(ResourceEditorSession session, bool add) {
    if (add) {
      session.addListener(_changed);
      session.lifetime?.addListener(_changed);
    } else {
      session.removeListener(_changed);
      session.lifetime?.removeListener(_changed);
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_ResourceRecoverySurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      _listen(oldWidget.session, false);
      _listen(widget.session, true);
    }
  }

  @override
  void dispose() {
    _listen(widget.session, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final recovery = widget.session._recovery;
    if (recovery == null || !identical(recovery.root, widget.session))
      return widget.initialChild;
    final inaccessible = !widget.session.isActive || recovery.denied;
    final busy = recovery._running != null;
    return Column(
      children: [
        if (identical(recovery.current, recovery.root))
          Material(
            color: Theme.of(context).colorScheme.surfaceContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        inaccessible
                            ? '当前资源不可访问'
                            : recovery.failure != null
                            ? '暂时无法恢复编辑，请检查连接后重试'
                            : busy
                            ? '正在重新读取资源…'
                            : '正在查看离线副本，重新连接后可恢复编辑',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: const ValueKey('resource-recover-original'),
                    onPressed: recovery.available && !busy
                        ? () {
                            unawaited(recovery.recover());
                          }
                        : null,
                    child: Text(busy ? '连接中' : '重新连接'),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              for (final member in recovery.members)
                Offstage(
                  key: ObjectKey(member),
                  offstage:
                      inaccessible || !identical(member, recovery.current),
                  child: ExcludeFocus(
                    excluding:
                        inaccessible || !identical(member, recovery.current),
                    child: TickerMode(
                      enabled:
                          !inaccessible && identical(member, recovery.current),
                      child: ResourceEditorSessionScope._raw(
                        session: member,
                        child: identical(member, widget.session)
                            ? widget.initialChild
                            : Builder(
                                builder: (context) =>
                                    (widget.builder ?? recovery.builder)(
                                      context,
                                      member,
                                    ),
                              ),
                      ),
                    ),
                  ),
                ),
              if (inaccessible) const Center(child: Text('当前资源不可访问')),
            ],
          ),
        ),
      ],
    );
  }
}
