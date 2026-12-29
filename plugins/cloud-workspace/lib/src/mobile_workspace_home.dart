part of '../openmuse_cloud_workspace_plugin.dart';

class MobileWorkspaceHome extends StatefulWidget {
  const MobileWorkspaceHome({
    super.key,
    required this.controller,
    required this.onManage,
    required this.onSignIn,
    required this.refresh,
  });
  final CloudWorkspacePluginController controller;
  final VoidCallback onManage, onSignIn;
  final ValueNotifier<int> refresh;
  @override
  State<MobileWorkspaceHome> createState() => _MobileWorkspaceHomeState();
}

class _MobileWorkspaceHomeState extends State<MobileWorkspaceHome> {
  String? selected;
  @override
  void initState() {
    super.initState();
    widget.refresh.addListener(_refresh);
  }

  void _refresh() => unawaited(widget.controller.refresh());
  @override
  void dispose() {
    widget.refresh.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final s = stringsOf(context), c = widget.controller;
      final auth = c.authentication.snapshot, snap = c.snapshot;
      Widget prompt(String title, String action, VoidCallback tap) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.group_outlined, size: 36),
              const SizedBox(height: 12),
              Text(title, textAlign: TextAlign.center),
              TextButton(onPressed: tap, child: Text(action)),
            ],
          ),
        ),
      );
      if (!auth.isAuthenticated)
        return prompt(
          s.resourcecenterSharedWorkspace(),
          s.resourcecenterSharedSignIn(),
          widget.onSignIn,
        );
      if (snap.failureCode == 'CLOUD_UNAVAILABLE') {
        return prompt(
          s.resourcecenterSharedUnavailable(),
          s.resourcecenterRetry(),
          _refresh,
        );
      }
      if (snap.workspaces.isEmpty) {
        if (snap.loading)
          return const Center(child: CircularProgressIndicator());
        if (snap.failureCode != null || snap.failureMessage != null)
          return prompt(
            s.resourcecenterSharedUnavailable(),
            s.resourcecenterRetry(),
            _refresh,
          );
        return prompt(
          s.resourcecenterSharedEmpty(),
          s.resourcecenterManageShared(),
          widget.onManage,
        );
      }
      final current =
          snap.workspaces
              .where((w) => w.workspaceRef == selected)
              .firstOrNull ??
          snap.workspaces.first;
      return _Directory(
        key: ValueKey((auth.identity?.subject, current.workspaceRef)),
        controller: c,
        workspace: current,
        workspaces: snap.workspaces,
        onSelect: (id) => setState(() => selected = id),
        onManage: widget.onManage,
      );
    },
  );
}

bool _editable(CloudWorkspaceRecord w) =>
    w.writable && w.storageState == CloudStorageState.available;

class _Directory extends StatefulWidget {
  const _Directory({
    super.key,
    required this.controller,
    required this.workspace,
    required this.workspaces,
    required this.onSelect,
    required this.onManage,
  });
  final CloudWorkspacePluginController controller;
  final CloudWorkspaceRecord workspace;
  final List<CloudWorkspaceRecord> workspaces;
  final ValueChanged<String> onSelect;
  final VoidCallback onManage;
  @override
  State<_Directory> createState() => _DirectoryState();
}

class _DirectoryState extends State<_Directory> {
  final expanded = <String>{};
  final _searchOverrides = <String, bool>{};
  final _searchFocus = FocusNode();
  final _pointers = <int>{};
  bool _multiTouch = false;
  final search = TextEditingController();
  final picker = MenuController();
  SharedTree? tree;
  String? selected;
  bool failed = false, busy = false;
  int generation = 0;
  Route<dynamic>? dialog;
  OpenMuseStrings get s => stringsOf(context);
  ColorScheme get colors => Theme.of(context).colorScheme;
  AppFlowyCloudWorkspaceService get service => widget.controller.service;
  bool get writable =>
      _editable(widget.workspace) && tree?.root.writable == true;
  String get workspace => widget.workspace.workspaceRef;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(_Directory old) {
    super.didUpdateWidget(old);
    if (old.workspaces != widget.workspaces && !busy) unawaited(_load());
  }

  @override
  void dispose() {
    generation++;
    _searchFocus.dispose();
    search.dispose();
    final route = dialog;
    if (route != null)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    super.dispose();
  }

  Future<void> _load({bool reconcile = false}) async {
    final token = ++generation;
    setState(() {
      failed = false;
      tree = null;
    });
    try {
      final data = await service.sharedTree(workspace);
      if (!mounted || token != generation) return;
      setState(() {
        tree = data;
        expanded.removeWhere((id) => !data.nodes.containsKey(id));
      });
    } catch (error) {
      if (!mounted || token != generation) return;
      setState(() => failed = true);
      // A removed membership cannot be recovered by retrying the old tree.
      // Reconcile once after an action, never recursively on catalog reload.
      if (reconcile &&
          error is CloudServiceException &&
          error.code == CloudServiceErrorCode.unauthorized) {
        await widget.controller.refresh();
      }
    }
  }

  Future<T?> _show<T>(WidgetBuilder builder, {bool transparent = false}) async {
    final route = DialogRoute<T>(
      context: context,
      builder: builder,
      useSafeArea: !transparent,
      barrierColor: transparent ? Colors.transparent : Colors.black38,
    );
    dialog = route;
    try {
      return await Navigator.of(context).push(route);
    } finally {
      if (dialog == route) dialog = null;
    }
  }

  void _message(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _open(SharedNode n) async {
    if (busy) return;
    final original = tree;
    setState(() => busy = true);
    try {
      final pages = await service.workspacePages(workspace);
      if (!mounted || original != tree) return;
      final page = pages.singleWhere(
        (p) =>
            p.viewId == n.id && p.ancestors.join('/') == n.ancestors.join('/'),
      );
      await widget.controller.openPage(page);
    } catch (error) {
      if (mounted) {
        _message(
          error is CloudServiceException &&
                  error.code == CloudServiceErrorCode.unauthorized
              ? s.resourcecenterSharedChanged()
              : s.resourcecenterSharedOpenError(),
        );
      }
    } finally {
      // Recheck access when returning from the editor or after a stale tap.
      if (mounted && original == tree) await _load(reconcile: true);
      if (mounted) setState(() => busy = false);
    }
  }

  void _toggle(SharedNode n, bool open) => setState(() {
    if (search.text.trim().isNotEmpty) {
      _searchOverrides[n.id] = !open;
    } else if (!expanded.remove(n.id)) {
      expanded.add(n.id);
    }
  });
  String _label(SharedMutation action) => switch (action) {
    SharedMutation.file => s.resourcecenterAddFile(),
    SharedMutation.folder => s.resourcecenterNewFolder(),
    SharedMutation.rename => s.resourcecenterRename(),
    SharedMutation.trash => s.resourcecenterTrash(),
  };
  Future<void> _createAtRoot(SharedNode root) async {
    final parent = await _show<SharedNode>(
      (context) => SimpleDialog(
        title: Text(s.resourcecenterSaveIn()),
        children: [
          for (final n in root.children.where((e) => e.canCreate))
            SimpleDialogOption(
              key: ValueKey('shared-destination-${n.id}'),
              onPressed: () => Navigator.pop(context, n),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.folder_outlined),
                title: Text(n.name),
              ),
            ),
        ],
      ),
    );
    if (mounted && tree?.root == root && parent != null)
      await _edit(parent, SharedMutation.file);
  }

  List<_Command> _createCommands(SharedNode n) => [
    for (final a in [
      if (n != tree?.root || n.children.any((c) => c.canCreate))
        SharedMutation.file,
      SharedMutation.folder,
    ])
      (
        title: _label(a),
        icon: a == SharedMutation.file
            ? Icons.note_add_outlined
            : Icons.create_new_folder_outlined,
        run: () => n == tree?.root && a == SharedMutation.file
            ? _createAtRoot(n)
            : _edit(n, a),
        danger: false,
      ),
  ];
  Future<void> _hold(SharedNode n, Offset pointer, bool open) async {
    if (busy || dialog != null || picker.isOpen) return;
    if (_multiTouch) return;
    final original = tree;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
    final point = overlay.globalToLocal(pointer);
    final commands = <_Command>[
      if (writable && n.writable) ...[
        if (n.canCreate) ..._createCommands(n),
        (
          title: s.resourcecenterRename(),
          icon: Icons.edit_outlined,
          run: () => _edit(n, SharedMutation.rename),
          danger: false,
        ),
        if (n.canTrash)
          (
            title: s.resourcecenterTrash(),
            icon: Icons.delete_outline,
            run: () => _edit(n, SharedMutation.trash),
            danger: true,
          ),
      ] else if (n.folder)
        (
          title: open
              ? s.resourcecenterCollapseFolder()
              : s.resourcecenterExpandFolder(),
          icon: Icons.folder_open_outlined,
          run: () => _toggle(n, open),
          danger: false,
        )
      else
        (
          title: s.resourcecenterOpen(),
          icon: Icons.visibility_outlined,
          run: () => _open(n),
          danger: false,
        ),
    ];
    setState(() => selected = n.id);
    final run = await _show<VoidCallback>(
      (_) => _AnchoredActions(point, commands),
      transparent: true,
    );
    if (!mounted) return;
    setState(() => selected = null);
    if (original == tree) run?.call();
  }

  Future<void> _edit(SharedNode n, SharedMutation action) async {
    final original = tree;
    if (!writable || busy || original == null || !n.writable) return;
    final trash = action == SharedMutation.trash;
    final path = [
      widget.workspace.title,
      for (final id in [...n.ancestors, n.id])
        if (id != workspace) original.nodes[id]!.name,
    ].join(' / ');
    var name = action == SharedMutation.rename ? n.name : '';
    bool invalid = false;
    final title = _label(action);
    final confirmed = await _show<bool>(
      (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          void submit() {
            if (!trash && !original.validName(n, action, name)) {
              update(() => invalid = true);
              return;
            }
            Navigator.pop(ctx, true);
          }

          return AlertDialog(
            scrollable: true,
            title: Text(title),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(path, style: Theme.of(ctx).textTheme.bodyMedium),
                const SizedBox(height: 12),
                if (trash) ...[
                  if (n.folder || n.children.isNotEmpty)
                    Text(
                      '${s.resourcecenterSharedImpact()} · ${n.descendants}',
                    ),
                  Text(s.resourcecenterMemberImpact()),
                ] else ...[
                  TextFormField(
                    key: const ValueKey('shared-name'),
                    initialValue: name,
                    autofocus: true,
                    onChanged: (v) {
                      name = v;
                      if (invalid) update(() => invalid = false);
                    },
                    onFieldSubmitted: (_) => submit(),
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      errorMaxLines: 3,
                      errorText: invalid ? s.resourcecenterBadName() : null,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    s.resourcecenterMemberVisible(),
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                autofocus: trash,
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(s.resourcecenterCancel()),
              ),
              FilledButton(
                key: const ValueKey('shared-confirm'),
                style: trash
                    ? FilledButton.styleFrom(backgroundColor: colors.error)
                    : null,
                onPressed: submit,
                child: Text(trash ? title : s.resourcecenterSave()),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true || !mounted) return;
    bool active() => mounted && original == tree && writable;
    if (!active()) {
      _message(s.resourcecenterSharedChanged());
      return;
    }
    setState(() => busy = true);
    try {
      final updated = await service.mutateShared(
        original,
        n,
        action,
        name: name,
        stillActive: active,
      );
      if (!mounted) return;
      tree = updated;
      expanded.removeWhere((id) => !updated.nodes.containsKey(id));
      if (action == SharedMutation.file || action == SharedMutation.folder) {
        expanded
          ..addAll(n.ancestors)
          ..add(n.id);
        _searchOverrides.clear();
        if (!name.toLowerCase().contains(search.text.trim().toLowerCase()))
          search.clear();
      }
    } catch (error) {
      if (mounted) {
        final changed =
            error is SharedTreeChanged ||
            (error is CloudServiceException &&
                error.code == CloudServiceErrorCode.unauthorized);
        _message(
          changed
              ? s.resourcecenterSharedChanged()
              : s.resourcecenterSharedUnknown(),
        );
      }
    } finally {
      if (mounted) {
        if (tree == original) await _load(reconcile: true);
        if (mounted) setState(() => busy = false);
      }
    }
  }

  Widget _badge(IconData icon, {bool solid = false}) => Container(
    width: 42,
    height: 42,
    decoration: BoxDecoration(
      color: solid ? colors.primary : colors.primary.withValues(alpha: .09),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Icon(
      icon,
      color: solid ? colors.onPrimary : colors.primary,
      size: 22,
    ),
  );

  String _role(bool edit) =>
      edit ? s.resourcecenterCanEdit() : s.resourcecenterReadOnly();
  Widget _workspacePicker() => LayoutBuilder(
    builder: (context, box) {
      final width = Size(box.maxWidth, 0);
      return MenuAnchor(
        controller: picker,
        alignmentOffset: const Offset(0, 6),
        crossAxisUnconstrained: false,
        style: MenuStyle(
          minimumSize: WidgetStatePropertyAll(width),
          maximumSize: WidgetStatePropertyAll(Size(width.width, 320)),
          backgroundColor: WidgetStatePropertyAll(colors.surface),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
        ),
        menuChildren: [
          for (final w in widget.workspaces)
            MenuItemButton(
              key: ValueKey('workspace-${w.workspaceRef}'),
              style: MenuItemButton.styleFrom(
                minimumSize: Size(width.width, 54),
                backgroundColor: w.workspaceRef == workspace
                    ? colors.primary.withValues(alpha: .09)
                    : null,
              ),
              leadingIcon: Icon(
                w.workspaceRef == workspace
                    ? Icons.check_rounded
                    : Icons.group_outlined,
                size: 20,
              ),
              trailingIcon: Text(
                _role(w.workspaceRef == workspace ? writable : _editable(w)),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              onPressed: () => widget.onSelect(w.workspaceRef),
              child: Text(
                w.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        builder: (context, menu, _) => Material(
          color: colors.surface,
          borderRadius: BorderRadius.circular(17),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            key: const ValueKey('shared-picker'),
            minTileHeight: 72,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14),
            horizontalTitleGap: 12,
            leading: _badge(Icons.group_outlined, solid: true),
            title: Text(
              widget.workspace.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '${s.resourcecenterSharedWorkspace()} · ${_role(writable)}',
              style: const TextStyle(fontSize: 13),
            ),
            trailing: Icon(
              menu.isOpen ? Icons.expand_less : Icons.expand_more,
              size: 18,
            ),
            onTap: busy
                ? null
                : () {
                    FocusScope.of(context).unfocus();
                    if (menu.isOpen) {
                      menu.close();
                    } else {
                      menu.open();
                    }
                  },
          ),
        ),
      );
    },
  );

  Widget _creator(SharedNode n) => MenuAnchor(
    menuChildren: [
      for (final cmd in _createCommands(n))
        MenuItemButton(
          leadingIcon: Icon(cmd.icon),
          onPressed: cmd.run,
          child: Text(cmd.title),
        ),
    ],
    builder: (context, menu, _) => TextButton.icon(
      key: ValueKey('shared-create-${n.id}'),
      onPressed: busy
          ? null
          : () {
              if (menu.isOpen) {
                menu.close();
              } else {
                menu.open();
              }
            },
      icon: const Icon(Icons.add, size: 18),
      label: Text(
        n == tree?.root ? s.resourcecenterNew() : s.resourcecenterAddHere(),
      ),
    ),
  );

  Widget _row(SharedNode n, bool open, int level) {
    final active = selected == n.id, folder = n.folder;
    final locked = !writable || !n.writable;
    final details = [
      if (folder) s.resourcecenterSharedFolder(),
      if (locked) s.resourcecenterReadOnly(),
      if (n.atLimit) s.resourcecenterSharedDepth(),
    ].join(' · ');
    final chevron = Icon(
      open ? Icons.expand_less : Icons.expand_more,
      size: 19,
    );
    return Semantics(
      selected: active,
      expanded: folder ? open : null,
      child: Material(
        color: active
            ? colors.primary.withValues(alpha: .13)
            : level > 0
            ? colors.primary.withValues(alpha: .035)
            : colors.surface,
        child: _HoldTarget(
          onHold: (p) => _hold(n, p, open),
          child: InkWell(
            key: ValueKey('shared-node-${n.id}'),
            onTap: busy ? null : () => folder ? _toggle(n, open) : _open(n),
            child: Container(
              constraints: const BoxConstraints(minHeight: 70),
              margin: EdgeInsets.only(left: 14 + level * 16.0),
              decoration: BoxDecoration(
                border: Border(
                  left: level == 0
                      ? BorderSide.none
                      : BorderSide(color: colors.outlineVariant),
                  bottom: BorderSide(
                    color: colors.outlineVariant.withValues(alpha: .6),
                  ),
                ),
              ),
              padding: EdgeInsets.fromLTRB(level == 0 ? 0 : 10, 9, 10, 9),
              child: Row(
                children: [
                  _badge(
                    active
                        ? Icons.check_rounded
                        : folder
                        ? (open
                              ? Icons.folder_open_outlined
                              : Icons.folder_outlined)
                        : n.layout == 0
                        ? Icons.description_outlined
                        : Icons.table_chart_outlined,
                    solid: active,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          n.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (details.isNotEmpty)
                          Text(
                            details,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (folder)
                    chevron
                  else if (n.children.isNotEmpty)
                    IconButton(
                      onPressed: () => _toggle(n, open),
                      icon: chevron,
                      tooltip: open
                          ? s.resourcecenterCollapseFolder()
                          : s.resourcecenterExpandFolder(),
                    )
                  else
                    const Icon(Icons.chevron_right, size: 18),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = tree, query = search.text.trim().toLowerCase();
    final matches = <String>{};
    if (data != null && query.isNotEmpty) {
      for (final n in data.nodes.values) {
        if (n.supported && n.name.toLowerCase().contains(query))
          matches
            ..add(n.id)
            ..addAll(n.ancestors);
      }
    }
    final rows = <WidgetBuilder>[];
    void visit(SharedNode n) {
      if (!n.supported || (query.isNotEmpty && !matches.contains(n.id))) return;
      final level = (n.ancestors.length - 1).clamp(0, 4);
      final open = query.isEmpty
          ? expanded.contains(n.id)
          : _searchOverrides[n.id] ??
                (expanded.contains(n.id) ||
                    n.children.any((c) => matches.contains(c.id)));
      rows.add((_) => _row(n, open, level));
      if (!open) return;
      for (final child in n.children) {
        visit(child);
      }
      if (writable && n.canCreate) {
        rows.add(
          (_) => Padding(
            padding: EdgeInsets.only(left: 26 + level * 16.0),
            child: Align(alignment: Alignment.centerLeft, child: _creator(n)),
          ),
        );
      } else if (n.children.isEmpty) {
        rows.add(
          (_) => Padding(
            padding: const EdgeInsets.all(16),
            child: Text(s.resourcecenterEmptyFolder()),
          ),
        );
      }
    }

    if (data != null)
      for (final n in data.root.children) {
        visit(n);
      }
    return Listener(
      onPointerDown: (e) {
        _pointers.add(e.pointer);
        _multiTouch = _pointers.length > 1;
      },
      onPointerCancel: (e) => _pointers.remove(e.pointer),
      onPointerUp: (e) => _pointers.remove(e.pointer),
      child: PopScope(
        canPop: query.isEmpty,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) setState(search.clear);
        },
        child: RefreshIndicator(
          onRefresh: () async {
            if (!busy) await widget.controller.refresh();
          },
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    children: [
                      TextField(
                        controller: search,
                        focusNode: _searchFocus,
                        onTapOutside: (_) => _searchFocus.unfocus(),
                        onChanged: (_) => setState(_searchOverrides.clear),
                        key: const ValueKey('shared-search'),
                        decoration: InputDecoration(
                          hintText: s.resourcecenterWorkspaceSearch(),
                          filled: true,
                          fillColor: colors.surfaceContainer,
                          prefixIcon: const Icon(Icons.search, size: 21),
                          suffixIcon: query.isEmpty
                              ? null
                              : IconButton(
                                  icon: const Icon(Icons.close),
                                  onPressed: () => setState(search.clear),
                                ),
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 12,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(13),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      _workspacePicker(),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              s.resourcecenterSharedFiles(),
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (writable && data != null && data.root.canCreate)
                            _creator(data.root),
                          IconButton(
                            tooltip: s.resourcecenterManageShared(),
                            icon: const Icon(
                              Icons.manage_accounts_outlined,
                              size: 21,
                            ),
                            onPressed: busy ? null : widget.onManage,
                          ),
                        ],
                      ),
                      if (failed) ...[
                        Text(s.resourcecenterSharedUnavailable()),
                        TextButton(
                          onPressed: _load,
                          child: Text(s.resourcecenterRetry()),
                        ),
                      ] else if (data == null || busy)
                        const LinearProgressIndicator()
                      else if (rows.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            query.isEmpty
                                ? s.resourcecenterEmptyFolder()
                                : s.resourcecenterNoResults(),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 80),
                sliver: SliverList.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, i) => ClipRRect(
                    borderRadius: BorderRadius.vertical(
                      top: i == 0 ? const Radius.circular(17) : Radius.zero,
                      bottom: i == rows.length - 1
                          ? const Radius.circular(17)
                          : Radius.zero,
                    ),
                    child: ColoredBox(
                      color: colors.surface,
                      child: rows[i](context),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
