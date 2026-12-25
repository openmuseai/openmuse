part of 'attachments.dart';

String _size(int n) => n < 1024
    ? '$n B'
    : n < 1048576
    ? '${(n / 1024).toStringAsFixed(1)} KB'
    : '${(n / 1048576).toStringAsFixed(1)} MB';

class InputStrip extends StatelessWidget {
  const InputStrip(
    this.draft, {
    super.key,
    this.onRetry,
    this.views = const AttachmentViews(null),
  });
  final AttachmentDraft draft;
  final VoidCallback? onRetry;
  final AttachmentViews views;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(3, 7, 3, 3),
    child: _Rail(draft.items, views, draft: draft, onRetry: onRetry),
  );
}

class _Rail extends StatelessWidget {
  const _Rail(this.files, this.views, {this.draft, this.onRetry});
  final List<DraftInput> files;
  final AttachmentViews views;
  final AttachmentDraft? draft;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) {
    final sent = draft == null;
    final side =
        (sent ? 72.0 : 52.0) +
        (MediaQuery.textScalerOf(context).scale(14) - 14).clamp(0, 28) * 2;
    return SizedBox(
      height: side,
      child: SingleChildScrollView(
        key: sent ? null : const ValueKey('turn-inputs'),
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final (i, item) in files.indexed) ...[
              if (i > 0) SizedBox(width: sent ? 8 : 6),
              _chip(context, item, i, side),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chip(BuildContext c, DraftInput item, int i, double side) {
    final renderer = views.forFile(item);
    final sent = draft == null;
    final busy = draft?.busy == true;
    final failed = draft?.error != null && draft?.slot == i;
    final label = failed
        ? _label(c, '重试上传', 'Retry')
        : busy
        ? _label(c, '上传中', 'Uploading')
        : _label(c, '预览', 'Preview');
    final colors = Theme.of(c).colorScheme;
    final media = renderer.media;
    final status = failed
        ? const CircleAvatar(
            radius: 13,
            backgroundColor: Color(0xffce363c),
            child: Icon(Icons.refresh, size: 19, color: Colors.white),
          )
        : busy
        ? const SizedBox.square(
            dimension: 21,
            child: CircularProgressIndicator(
              strokeWidth: 2.3,
              color: Colors.white,
            ),
          )
        : null;
    final placeholder = renderer.placeholder(item);
    final action = busy
        ? null
        : failed
        ? onRetry
        : () => views.open(c, item);
    return Container(
      width: media
          ? side
          : sent
          ? 216
          : 196,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: sent
            ? colors.surface
            : colors.surfaceContainerHighest.withValues(alpha: .65),
        borderRadius: BorderRadius.circular(sent || media ? 12 : 10),
        border: sent && !media
            ? Border.all(color: colors.outlineVariant)
            : null,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Semantics(
            container: true,
            button: action != null,
            label: '$label ${item.name} ${_size(item.source.length)}',
            child: GestureDetector(
              onTap: action,
              behavior: HitTestBehavior.opaque,
              child: ExcludeSemantics(
                child: media
                    ? Stack(
                        fit: StackFit.expand,
                        children: [
                          placeholder,
                          if (status != null)
                            ColoredBox(
                              color: Colors.black38,
                              child: Center(child: status),
                            )
                          else if (item.duration != null)
                            Positioned(
                              right: 3,
                              bottom: 2,
                              child: ColoredBox(
                                color: Colors.black54,
                                child: Text(
                                  item.duration!,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      )
                    : Padding(
                        padding: EdgeInsets.only(
                          left: sent ? 16 : 10,
                          right: sent ? 12 : 26,
                        ),
                        child: Row(
                          children: [
                            SizedBox.square(
                              dimension: 27,
                              child: Center(
                                child: busy
                                    ? CircularProgressIndicator(
                                        strokeWidth: 2.3,
                                        color: colors.onSurfaceVariant,
                                      )
                                    : status ?? placeholder,
                              ),
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: sent
                                          ? FontWeight.w500
                                          : FontWeight.normal,
                                    ),
                                  ),
                                  Text(
                                    '${item.source.extension.toUpperCase()} · ${_size(item.source.length)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ),
          if (!sent && !busy && draft!.pending?.unknown != true)
            Positioned(
              top: 0,
              right: 0,
              child: Semantics(
                container: true,
                button: true,
                label: _label(c, '移除 ${item.name}', 'Remove ${item.name}'),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => draft!.remove(item.key),
                  child: const SizedBox.square(
                    dimension: 24,
                    child: Align(
                      alignment: Alignment(.3, -.3),
                      child: CircleAvatar(
                        radius: 9,
                        backgroundColor: Colors.black38,
                        child: Icon(Icons.close, size: 13, color: Colors.white),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
