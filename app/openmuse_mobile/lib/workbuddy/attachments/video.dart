part of 'attachments.dart';

Widget _videoTile(DraftInput item) => _thumbnail(item, Icons.movie_outlined);
Widget _videoPage(DraftInput item) =>
    item.cached == null ? _Unavailable() : _Playback(item.cached!);

class _VideoCard extends StatelessWidget {
  const _VideoCard(this.item, this.views);
  final DraftInput item;
  final AttachmentViews views;
  @override
  Widget build(BuildContext c) => Container(
    width: 272,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Theme.of(c).colorScheme.surfaceContainerHighest,
      borderRadius: const BorderRadius.only(
        topLeft: Radius.circular(22),
        bottomLeft: Radius.circular(22),
        bottomRight: Radius.circular(22),
      ),
    ),
    child: Semantics(
      button: true,
      label: _label(c, '播放视频', 'Play clip'),
      child: GestureDetector(
        onTap: () => views.open(c, item),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: AspectRatio(
            aspectRatio: 1.9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _thumbnail(item, Icons.movie_outlined, width: 740),
                const Center(
                  child: CircleAvatar(
                    radius: 20,
                    backgroundColor: Colors.black45,
                    child: Icon(Icons.play_arrow_rounded, color: Colors.white),
                  ),
                ),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Colors.black87],
                      ),
                    ),
                    padding: const EdgeInsets.fromLTRB(9, 18, 9, 7),
                    child: DefaultTextStyle(
                      style: const TextStyle(fontSize: 12, color: Colors.white),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(_size(item.source.length)),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _Playback extends StatefulWidget {
  const _Playback(this.file);
  final File file;
  @override
  State<_Playback> createState() => _PlaybackState();
}

class _PlaybackState extends State<_Playback> {
  late final player = VideoPlayerController.file(widget.file);
  late final ready = player.initialize().then((_) async {
    if (mounted) await player.play();
  });
  @override
  void dispose() {
    unawaited(player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => FutureBuilder<void>(
    future: ready,
    builder: (context, result) {
      if (result.hasError) return _Unavailable();
      if (result.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: AspectRatio(
                aspectRatio: player.value.aspectRatio,
                child: VideoPlayer(player),
              ),
            ),
            Row(
              children: [
                ValueListenableBuilder(
                  valueListenable: player,
                  builder: (_, v, _) => IconButton(
                    tooltip: v.isPlaying
                        ? _label(c, '暂停', 'Pause')
                        : _label(c, '播放', 'Play'),
                    icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
                    onPressed: v.isPlaying ? player.pause : player.play,
                  ),
                ),
                Expanded(
                  child: VideoProgressIndicator(
                    player,
                    allowScrubbing: true,
                    padding: const EdgeInsets.symmetric(vertical: 20),
                  ),
                ),
                const SizedBox(width: 16),
              ],
            ),
          ],
        ),
      );
    },
  );
}
