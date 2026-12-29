part of 'appflowy_cloud_workspace_service.dart';

enum SharedMutation { file, folder, rename, trash }

final class SharedTreeChanged implements Exception {
  const SharedTreeChanged();
}

/// Immutable, account-bound projection. A document can have children without
/// being a folder. Only native spaces and explicitly marked pages are folders.
final class SharedNode {
  SharedNode._(
    this.id,
    this.name,
    this.layout,
    this.folder,
    this.writable,
    this.ancestors,
    this.children,
    this._extra,
    this._complete,
  );

  final String id, name;
  final int layout;
  final bool folder, writable, _complete;
  final List<String> ancestors;
  final List<SharedNode> children;
  final Map<String, Object?> _extra;
  bool get atLimit => ancestors.length >= 10;
  bool get canCreate => folder && writable && !atLimit;
  bool get canTrash =>
      writable && _complete && !atLimit && children.every((c) => c.canTrash);
  int get descendants =>
      children.fold(0, (count, c) => count + 1 + c.descendants);
  bool get supported => folder || const {0, 1, 2, 3}.contains(layout);

  bool _sameTarget(SharedNode other) =>
      id == other.id &&
      name == other.name &&
      layout == other.layout &&
      folder == other.folder &&
      ancestors.join('/') == other.ancestors.join('/');
  bool _sameTree(SharedNode other) =>
      _sameTarget(other) &&
      children.length == other.children.length &&
      children.asMap().entries.every(
        (e) => e.value._sameTree(other.children[e.key]),
      );
}

final class SharedTree {
  SharedTree._(this._owner, this._account, this.root, this.nodes);
  final AppFlowyCloudWorkspaceService _owner;
  final (String?, int) _account;
  final SharedNode root;
  final Map<String, SharedNode> nodes;

  bool validName(SharedNode target, SharedMutation action, String input) {
    final name = input.trim();
    if (name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains('\\'))
      return false;
    try {
      _checkedPageTitle(name);
    } on ArgumentError {
      return false;
    }
    final rename = action == SharedMutation.rename;
    final parent = rename ? nodes[target.ancestors.last]! : target;
    return (!rename || name != target.name) &&
        !parent.children.any(
          (n) =>
              (!rename || n.id != target.id) &&
              n.name.trim().toLowerCase() == name.toLowerCase(),
        );
  }
}

extension AppFlowySharedTreeApi on AppFlowyCloudWorkspaceService {
  Future<SharedTree> sharedTree(String workspace) async {
    final account = (accountSubject?.call(), _accountEpoch);
    final result = await _readFolder(_uuid(workspace));
    _checkAccount(account);
    final seen = <String>{}, nodes = <String, SharedNode>{};
    SharedNode visit(
      Map<String, Object?> view,
      List<String> path,
      bool allowed,
    ) {
      final id = _uuid(_requiredString(view, 'view_id'));
      if (!seen.add(id) || seen.length > 10000 || path.length > 10)
        throw _invalid('Invalid shared tree');
      // The sharing endpoint promotes a direct grant to the guest root
      // while retaining the hidden physical parent's ID. Only the visible
      // path is navigable. Keep nested and member edges strictly bound.
      final parent = view['parent_view_id'];
      if (path.isNotEmpty && parent != null && parent != path.last) {
        if (result.role != AppFlowyWorkspaceRole.guest ||
            path.length != 1 ||
            parent is! String ||
            _uuid(parent) == id) {
          throw _invalid('Invalid parent');
        }
      }
      final layout = view['layout'] as int? ?? -1;
      final extra = view['extra'] == null
          ? <String, Object?>{}
          : _object(view['extra'], 'extra');
      final folder =
          path.isEmpty ||
          view['is_space'] == true ||
          (layout == 0 && extra['openmuse_folder'] == true);
      final writable =
          allowed &&
          (view['is_locked'] == null || view['is_locked'] == false) &&
          (path.isEmpty || folder || layout == 0);
      final raw = view['children'];
      if (raw is! List) throw _invalid('Missing children');
      final children = <SharedNode>[];
      for (final child in raw) {
        final data = _object(child, 'view');
        if (data['is_private'] == true) continue;
        children.add(visit(data, [...path, id], writable));
      }
      return nodes[id] = SharedNode._(
        id,
        _optionalString(view, 'name') ?? 'Untitled',
        layout,
        folder,
        writable,
        List.unmodifiable(path),
        List.unmodifiable(children),
        extra,
        children.length == raw.length,
      );
    }

    final root = visit(
      result.folder,
      [],
      result.role != AppFlowyWorkspaceRole.guest,
    );
    return SharedTree._(this, account, root, Map.unmodifiable(nodes));
  }

  /// Re-read permissions, path and (for trash) the entire confirmed subtree.
  /// The server remains authoritative. Never retry an uncertain POST.
  Future<SharedTree> mutateShared(
    SharedTree tree,
    SharedNode target,
    SharedMutation action, {
    String name = '',
    required bool Function() stillActive,
  }) async {
    final workspace = tree.root.id;
    void guard() {
      _checkAccount(tree._account);
      if (tree._owner != this ||
          !identical(tree.nodes[target.id], target) ||
          !stillActive())
        throw const SharedTreeChanged();
    }

    guard();
    if ((target == tree.root &&
            (action == SharedMutation.rename ||
                action == SharedMutation.trash)) ||
        _documentIntents.containsKey(workspace) ||
        _renameIntents.containsKey((workspace, target.id))) {
      throw const SharedTreeChanged();
    }
    final fresh = await sharedTree(workspace);
    guard();
    final node = fresh.nodes[target.id];
    if (!target.writable ||
        node == null ||
        !node.writable ||
        !node._sameTarget(target) ||
        target.ancestors.any(
          (id) => !tree.nodes[id]!._sameTarget(fresh.nodes[id]!),
        ))
      throw const SharedTreeChanged();
    if (action != SharedMutation.trash && !fresh.validName(node, action, name))
      throw const SharedTreeChanged();
    final base = '/api/workspace/$workspace/page-view';
    var affected = node.id;
    switch (action) {
      case SharedMutation.trash:
        if (node == fresh.root ||
            !node.canTrash ||
            !target.canTrash ||
            !node._sameTree(target))
          throw const SharedTreeChanged();
        await _envelope(
          'POST',
          '$base/${node.id}/move-to-trash',
          timeout: pageRenameTimeout,
        );
      case SharedMutation.rename:
        if (node == fresh.root) throw const SharedTreeChanged();
        await _envelope(
          'POST',
          '$base/${node.id}/update-name',
          body: {'name': name.trim()},
          timeout: pageRenameTimeout,
        );
      case SharedMutation.folder:
      case SharedMutation.file:
        if (!node.canCreate) throw const SharedTreeChanged();
        final id = const Uuid().v4();
        affected = id;
        // The Folder projection omits ordinary pages directly under the
        // workspace. Its only valid direct children are native spaces.
        if (node == fresh.root) {
          if (action != SharedMutation.folder) throw const SharedTreeChanged();
          final space = _object(
            await _envelope(
              'POST',
              '/api/workspace/$workspace/space',
              body: {
                'space_permission': 0,
                'name': name.trim(),
                'space_icon': '',
                'space_icon_color': '',
                'view_id': id,
              },
              timeout: documentCreationTimeout,
            ),
            'space',
          );
          guard();
          if (space['view_id'] != id)
            throw _invalid('Unexpected created space');
          break;
        }
        final created = await createDocumentPage(
          workspace,
          node.id,
          name,
          documentId: id,
        );
        guard();
        if (created != id) throw _invalid('Unexpected created view');
        if (action == SharedMutation.folder) {
          // update-extra takes a JSON string, and replaces the original extra.
          final after = await sharedTree(workspace);
          guard();
          final page = after.nodes[id];
          if (page == null ||
              !page.writable ||
              page.layout != 0 ||
              page.folder ||
              page.ancestors.last != node.id ||
              page.name != name.trim())
            throw _invalid('Unconfirmed folder');
          await _envelope(
            'POST',
            '$base/$id/update-extra',
            body: {
              'extra': jsonEncode({...page._extra, 'openmuse_folder': true}),
            },
            timeout: pageRenameTimeout,
          );
        }
    }
    guard();
    final observed = await sharedTree(workspace);
    guard();
    final item = observed.nodes[affected];
    final confirmed = switch (action) {
      SharedMutation.trash =>
        item == null && observed.nodes.containsKey(node.ancestors.last),
      SharedMutation.rename =>
        item != null &&
            item.name == name.trim() &&
            item.ancestors.join('/') == node.ancestors.join('/'),
      SharedMutation.file || SharedMutation.folder =>
        item != null &&
            item.name == name.trim() &&
            item.ancestors.last == node.id &&
            item.folder == (action == SharedMutation.folder),
    };
    if (!confirmed) throw _invalid('Unconfirmed shared change');
    return observed;
  }
}
