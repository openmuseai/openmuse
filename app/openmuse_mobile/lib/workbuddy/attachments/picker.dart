part of 'attachments.dart';

class _FilePicker extends StatefulWidget {
  const _FilePicker(this.resources, this.shared, this.existing);
  final ResourceCenterController? resources;
  final CloudWorkspacePluginController? shared;
  final List<DraftInput> existing;
  @override
  State<_FilePicker> createState() => _PickerState();
}

class _PickerState extends State<_FilePicker> {
  int tab = 0;
  String query = '';
  String? workspace;
  bool review = false;
  final selected = <String, DraftInput>{};
  final waiting = <String>{}, failed = <String>{}, expanded = <String>{};
  final children = <String, List<ResourceDirectoryEntry>>{};
  final _trees = <String, Future<SharedTree>>{};
  final search = TextEditingController();
  String t(String zh, String en) => _label(context, zh, en);
  bool matches(String value) => value.toLowerCase().contains(query);
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> toggle(ResourceIdentity id, [ResourceRecord? record]) async {
    final key = id.key;
    if (selected.containsKey(key)) {
      setState(() => selected.remove(key));
      return;
    }
    if (widget.existing.length + selected.length + waiting.length >= 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('最多添加 10 个附件', 'Select up to 10 files'))),
      );
      return;
    }
    final c = widget.resources!;
    setState(() => waiting.add(key));
    try {
      final input = await DraftInput.resource(
        c,
        record ?? await c.describe(id),
      );
      if (mounted) setState(() => selected[key] = input);
    } catch (_) {
      if (mounted) setState(() => failed.add(key));
    } finally {
      if (mounted) setState(() => waiting.remove(key));
    }
  }

  Widget file(
    String name,
    ResourceIdentity id,
    String subtitle, {
    ResourceRecord? record,
  }) {
    final known = widget.existing.any((item) => item.key == id.key);
    final disabled =
        failed.contains(id.key) ||
        !(widget.resources?.hub.visibleProviders.any(
              (p) => p.available && p.source.key == id.sourceKey,
            ) ??
            false);
    return row(
      name,
      disabled
          ? t('暂时无法读取', 'Unavailable')
          : known
          ? t('已添加', 'Already added')
          : subtitle,
      waiting.contains(id.key)
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              known || selected.containsKey(id.key)
                  ? Icons.check_circle
                  : Icons.radio_button_unchecked,
              color: known || disabled
                  ? Colors.grey
                  : Theme.of(context).colorScheme.primary,
            ),
      disabled || known || waiting.contains(id.key)
          ? null
          : () => toggle(id, record),
      checked: selected.containsKey(id.key),
    );
  }

  Widget row(
    String name,
    String subtitle,
    Widget end,
    VoidCallback? tap, {
    bool folder = false,
    bool checked = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: checked ? colors.primary.withValues(alpha: .08) : colors.surface,
      child: ListTile(
        enabled: tap != null,
        onTap: tap,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        leading: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: .09),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(
            folder ? Icons.folder_outlined : Icons.insert_drive_file_outlined,
            color: colors.primary,
          ),
        ),
        title: Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
        trailing: end,
      ),
    );
  }

  Widget directory(
    ResourceProvider provider,
    String ref,
    String label,
    int depth,
  ) {
    final key = '${provider.source.key}/$ref',
        open = expanded.contains('${provider.source.key}/$ref');
    Future<void> click() async {
      if (open) {
        setState(() => expanded.remove(key));
        return;
      }
      setState(() {
        expanded.add(key);
        waiting.add(key);
        failed.remove(key);
      });
      try {
        final entries = <ResourceDirectoryEntry>[];
        String? cursor;
        final seen = <String>{};
        do {
          final page = await provider.list(
            ref,
            widget.resources!.hub.access('attachment-picker'),
            cursor: cursor,
          );
          if (!mounted) return;
          entries.addAll(page.entries);
          cursor = page.nextCursor;
        } while (cursor != null && seen.add(cursor));
        children[key] = entries;
      } catch (_) {
        failed.add(key);
      } finally {
        if (mounted) setState(() => waiting.remove(key));
      }
    }

    return Column(
      children: [
        row(
          label,
          failed.contains(key)
              ? t('无法读取，轻点重试', 'Unavailable · retry')
              : provider.source.deviceLabel,
          Icon(open ? Icons.expand_less : Icons.expand_more),
          provider.available ? click : null,
          folder: true,
        ),
        if (open && waiting.contains(key)) const LinearProgressIndicator(),
        if (open)
          for (final entry in children[key] ?? <ResourceDirectoryEntry>[])
            if (entry.isDirectory || matches(entry.name))
              Padding(
                padding: EdgeInsets.only(left: depth < 4 ? 14 : 0),
                child: entry.isDirectory
                    ? directory(provider, entry.nodeRef, entry.name, depth + 1)
                    : file(
                        entry.name,
                        entry.resource?.identity ?? entry.deferredIdentity!,
                        label,
                        record: entry.resource,
                      ),
              ),
      ],
    );
  }

  Widget heading(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Text(
      text,
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
    ),
  );
  Iterable<Widget> recent() sync* {
    String last = '';
    for (final entry in widget.resources?.hub.recent ?? <RecentResource>[]) {
      final r = entry.record;
      if (!matches(r.name)) continue;
      final date = DateTime.fromMillisecondsSinceEpoch(entry.openedAtMs);
      final group = DateUtils.isSameDay(date, DateTime.now())
          ? t('今天', 'Today')
          : MaterialLocalizations.of(context).formatShortDate(date);
      if (group != last) {
        yield heading(group);
        last = group;
      }
      yield file(r.name, r.identity, r.sourceLabel, record: r);
    }
    if (last.isEmpty) yield heading(t('暂无匹配文件', 'No matching files'));
  }

  Future<void> _deviceFiles() async {
    final remaining =
        10 - widget.existing.length - selected.length - waiting.length;
    if (remaining <= 0) return;
    setState(() => waiting.add('system-files'));
    try {
      // System document picker supplies per-item storage authorization.
      final files = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: remaining > 1,
        withData: false,
      );
      if (!mounted || files == null) return;
      int skipped = 0;
      for (final file in files.files) {
        if (!mounted) return;
        if (file.path == null ||
            selected.length + widget.existing.length >= 10) {
          skipped++;
          continue;
        }
        try {
          final item = await _pickedInput({
            'id': file.identifier ?? file.path,
            'path': file.path,
            'name': file.name,
          }, document: true);
          if (!mounted) return;
          if (widget.existing.any((x) => x.key == item.key) ||
              selected.containsKey(item.key)) {
            skipped++;
            continue;
          }
          selected[item.key] = item;
        } catch (_) {
          skipped++;
        }
      }
      if (!mounted) return;
      if (skipped > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t(
                '有 $skipped 个文件重复、超限或无法读取',
                '$skipped duplicate, oversized or unreadable files skipped',
              ),
            ),
          ),
        );
      }
      if (selected.isNotEmpty) setState(() => review = true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t('未能读取文件，请重新选择', 'Could not read files. Choose again.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => waiting.remove('system-files'));
    }
  }

  Iterable<Widget> personal() sync* {
    for (final local in [true, false]) {
      yield heading(
        local ? t('本机', 'On this device') : t('远程设备', 'Remote devices'),
      );
      if (local) {
        yield row(
          t('从本机存储选择', 'Choose device files'),
          t('仅授权选中的文件', 'Grant access only to selected files'),
          const Icon(Icons.open_in_new, size: 18),
          waiting.isNotEmpty || selected.length + widget.existing.length >= 10
              ? null
              : _deviceFiles,
          folder: true,
        );
      }
      final sources =
          widget.resources?.hub.visibleProviders
              .where((p) => p.source.local == local)
              .toList() ??
          [];
      if (sources.isEmpty) yield Text(t('暂无可用来源', 'No sources available'));
      for (final p in sources) {
        yield directory(p, 'root', p.source.mountLabel, 0);
      }
    }
  }

  // Cloud tree access does not grant export. Never substitute a public link.
  Widget shared() {
    final c = widget.shared;
    if (c == null || c.snapshot.workspaces.isEmpty) {
      return heading(t('暂无可用协作工作区', 'No shared workspace available'));
    }
    final spaces = c.snapshot.workspaces;
    final current =
        spaces.where((v) => v.workspaceRef == workspace).firstOrNull ??
        spaces.first;
    final id = current.workspaceRef;
    Widget node(SharedNode n, int depth) {
      final key = 'shared/$id/${n.id}';
      if (!n.folder) {
        return matches(n.name)
            ? row(
                n.name,
                t('未获得附件导出授权', 'Attachment export unavailable'),
                const Icon(Icons.lock_outline, size: 18),
                null,
              )
            : const SizedBox.shrink();
      }
      return Column(
        children: [
          row(
            n.name,
            t('共享文件夹', 'Shared folder'),
            Icon(
              expanded.contains(key) ? Icons.expand_less : Icons.expand_more,
            ),
            () => setState(() {
              if (!expanded.remove(key)) expanded.add(key);
            }),
            folder: true,
          ),
          if (expanded.contains(key) || query.isNotEmpty)
            for (final child in n.children)
              Padding(
                padding: EdgeInsets.only(left: depth < 4 ? 14 : 0),
                child: node(child, depth + 1),
              ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButton<String>(
          value: id,
          isExpanded: true,
          items: [
            for (final w in spaces)
              DropdownMenuItem(
                value: w.workspaceRef,
                child: Text(w.title, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) => setState(() => workspace = v),
        ),
        heading(t('共享文件', 'Shared files')),
        FutureBuilder<SharedTree>(
          key: ValueKey(id),
          future: _trees.putIfAbsent(id, () => c.service.sharedTree(id)),
          builder: (_, s) {
            if (s.hasError) return Text(t('无法读取工作区', 'Workspace unavailable'));
            if (!s.hasData) return const LinearProgressIndicator();
            return Column(
              children: [
                for (final n in s.requireData.root.children) node(n, 0),
              ],
            );
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final n = selected.length;
    final tabs = [t('最近', 'Recent'), t('个人空间', 'Personal'), t('协作', 'Shared')];
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            children: [
              Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(t('取消', 'Cancel')),
                  ),
                  Expanded(
                    child: Text(
                      t('选择文件', 'Select files'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                      ),
                    ),
                  ),
                  const SizedBox(width: 68),
                ],
              ),
              if (!review) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (int i = 0; i < 3; i++)
                      TextButton(
                        onPressed: () => setState(() => tab = i),
                        child: Container(
                          padding: const EdgeInsets.only(bottom: 6),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                width: 3,
                                color: tab == i
                                    ? const Color(0xff4c62da)
                                    : Colors.transparent,
                              ),
                            ),
                          ),
                          child: Text(
                            tabs[i],
                            style: TextStyle(
                              fontWeight: tab == i
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    controller: search,
                    onChanged: (v) =>
                        setState(() => query = v.trim().toLowerCase()),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: t('搜索文件', 'Search files'),
                      filled: true,
                      border: OutlineInputBorder(
                        borderSide: BorderSide.none,
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                ),
              ],
              Expanded(
                child: ListView(
                  key: ValueKey((tab, review)),
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (review)
                      for (final item in selected.values)
                        row(
                          item.name,
                          _size(item.source.length),
                          const Icon(Icons.remove_circle_outline),
                          () => setState(() {
                            selected.remove(item.key);
                            if (selected.isEmpty) review = false;
                          }),
                        )
                    else if (tab == 0)
                      ...recent()
                    else if (tab == 1)
                      ...personal()
                    else
                      shared(),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                child: Row(
                  children: [
                    TextButton(
                      onPressed: n == 0
                          ? null
                          : () => setState(() => review = !review),
                      child: Text(
                        review ? t('继续选择', 'Back') : t('已选 $n', 'Selected $n'),
                      ),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: n == 0 || waiting.isNotEmpty
                          ? null
                          : () => Navigator.pop(
                              context,
                              selected.values.toList(),
                            ),
                      child: Text(t('添加', 'Add')),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
