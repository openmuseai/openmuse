part of 'attachments.dart';

String _size(int n) => n < 1024
    ? '$n B'
    : n < 1048576
    ? '${(n / 1024).toStringAsFixed(1)} KB'
    : '${(n / 1048576).toStringAsFixed(1)} MB';

class InputStrip extends StatelessWidget {
  const InputStrip(this.draft, {super.key});
  final AttachmentDraft draft;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(3, 7, 3, 3),
      child: SizedBox(
        height:
            52 +
            (MediaQuery.textScalerOf(context).scale(14) - 14).clamp(0, 28) *
                3.2,
        child: ListView.separated(
          key: const ValueKey('turn-inputs'),
          scrollDirection: Axis.horizontal,
          itemCount: draft.items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (c, i) {
            final item = draft.items[i], ext = item.source.extension;
            final photo = item.thumbnail;
            final bad = draft.error != null && draft.slot == i;
            final fallback = Icon(
              item.duration == null
                  ? Icons.broken_image_outlined
                  : Icons.movie_outlined,
            );
            return ClipRRect(
              borderRadius: BorderRadius.circular(photo == null ? 10 : 12),
              child: Container(
                width: photo == null ? 194 : 52,
                color: bad
                    ? colors.errorContainer
                    : colors.surfaceContainerHighest.withValues(alpha: .7),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (photo != null)
                      Image.file(
                        File(photo),
                        fit: BoxFit.cover,
                        cacheWidth: 170,
                        errorBuilder: (_, _, _) => fallback,
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.only(left: 10, right: 26),
                        child: Row(
                          children: [
                            Icon(
                              ext == 'pdf'
                                  ? Icons.picture_as_pdf
                                  : Icons.insert_drive_file_rounded,
                              color: ext == 'pdf'
                                  ? const Color(0xffef5759)
                                  : colors.primary,
                              size: 26,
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
                                    style: const TextStyle(fontSize: 14),
                                  ),
                                  Text(
                                    '$ext · ${_size(item.source.length)}',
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
                    if (item.duration != null)
                      Positioned(
                        bottom: 0,
                        right: 0,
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
                    if (draft.busy && draft.slot == i)
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: LinearProgressIndicator(
                          value: draft.progress > 0 ? draft.progress : null,
                        ),
                      ),
                    if (!draft.busy && draft.pending?.unknown != true)
                      Positioned(
                        top: 0,
                        right: 0,
                        child: Semantics(
                          button: true,
                          label: _label(
                            c,
                            '移除 ${item.name}',
                            'Remove ${item.name}',
                          ),
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => draft.remove(item.key),
                            child: const SizedBox.square(
                              dimension: 44,
                              child: Align(
                                alignment: Alignment(.7, -.7),
                                child: CircleAvatar(
                                  radius: 9,
                                  backgroundColor: Colors.black26,
                                  child: Icon(
                                    Icons.close,
                                    size: 13,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
