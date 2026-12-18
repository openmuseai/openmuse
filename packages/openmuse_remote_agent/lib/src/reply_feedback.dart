part of '../openmuse_remote_agent.dart';

final class _LocalTurn {
  _LocalTurn(this.text);
  final String text;
  bool confirmed = false;
  int? afterSeq;
  int? failure;

  bool matches(Map<String, dynamic> frame) =>
      afterSeq != null &&
      frame['method'] == 'user.text' &&
      (frame['seq'] as int) > afterSeq! &&
      frame['params']['text'] == text;
}

enum _Phase { waiting, thinking, working }

_Phase? _phase(RemoteAgentController c) {
  if (!c.inlineReplies) return null;
  if (c._local != null)
    return c._local!.failure == null ? _Phase.waiting : null;
  if (!c.running) return null;
  for (final event in c._records.reversed) {
    switch (event['method']) {
      case 'tool.call':
        return _Phase.working;
      case 'assistant.text':
        if ((event['params']?['text'] as String?)?.isNotEmpty == true)
          return null;
      case 'user.text':
        return _Phase.thinking;
      case 'session.idle':
      case 'turn.failed':
        return null;
    }
  }
  return null;
}

Widget? _replyFooter(
  RemoteAgentController c,
  ValueChanged<String>? edit,
  ValueChanged<String>? retry,
) {
  final local = c._local;
  if (local?.failure != null) {
    return _Issue(
      controller: c,
      status: local!.failure!,
      text: local.text,
      canRetry: local.afterSeq == null,
      edit: edit,
      retry: retry,
    );
  }
  if (local == null && c._records.lastOrNull?['method'] == 'turn.failed') {
    final last = c._records.reversed
        .where((e) => e['method'] == 'user.text')
        .firstOrNull;
    return _Issue(
      controller: c,
      status: 502,
      text: last?['params']?['text'] as String? ?? '',
      canRetry: false,
      edit: edit,
    );
  }
  final phase = _phase(c);
  return phase == null || phase == _Phase.working
      ? null
      : _ProgressLabel(phase);
}

class _ProgressLabel extends StatelessWidget {
  const _ProgressLabel(this.phase);
  final _Phase phase;
  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final color = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xff9cb5ff)
        : const Color(0xff365edc);
    final label = switch (phase) {
      _Phase.waiting => s.commonCloudWaiting(),
      _Phase.thinking => s.commonCloudThinking(),
      _Phase.working => s.commonCloudWorking(),
    };
    return Semantics(
      liveRegion: true,
      label: label,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _Star(color),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
          Text(
            ' ···',
            style: TextStyle(
              letterSpacing: 2,
              color: color,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

class _Star extends StatefulWidget {
  const _Star(this.color);
  final Color color;
  @override
  State<_Star> createState() => _StarState();
}

class _StarState extends State<_Star> with SingleTickerProviderStateMixin {
  late final _rotation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _rotation.reset();
    } else if (!_rotation.isAnimating) {
      _rotation.repeat();
    }
  }

  @override
  void dispose() {
    _rotation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: RotationTransition(
      turns: _rotation,
      child: CustomPaint(
        size: const Size.square(20),
        painter: _SparkPainter(widget.color),
      ),
    ),
  );
}

class _SparkPainter extends CustomPainter {
  const _SparkPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(size.width / 24);
    final path = Path()
      ..moveTo(0, -10)
      ..quadraticBezierTo(1, -1, 10, 0)
      ..quadraticBezierTo(1, 1, 0, 10)
      ..quadraticBezierTo(-1, 1, -10, 0)
      ..quadraticBezierTo(-1, -1, 0, -10)
      ..close();
    final paint = Paint()..color = color;
    canvas.drawPath(path, paint);
    canvas.drawPath(
      path,
      paint
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 1.75,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter oldDelegate) => color != oldDelegate.color;
}

class _Issue extends StatelessWidget {
  const _Issue({
    required this.controller,
    required this.text,
    required this.status,
    required this.canRetry,
    this.edit,
    this.retry,
  });
  final RemoteAgentController controller;
  final String text;
  final int status;
  final bool canRetry;
  final ValueChanged<String>? edit, retry;
  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final colors = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final blue = dark ? const Color(0xffaac1ff) : const Color(0xff244ecf);
    final daily =
        status == 429 && controller._quotaError == 'DAILY_POINTS_LIMIT';
    final credits = status == 402 || daily;
    final label = switch (status) {
      402 => s.commonCloudLowCredits(),
      409 when controller._quotaError == 'ACCOUNT_LEASE_LIMIT' =>
        s.commonCloudPreviousActive(),
      413 => s.commonCloudTooLong(),
      429 when daily => s.commonCloudDailyLimit(),
      429 => s.commonCloudBusy(),
      401 => s.commonRemoteAgentSignIn(),
      403 => s.commonCloudAccessDenied(),
      _ => canRetry ? s.commonCloudNotSent() : s.commonCloudReplyInterrupted(),
    };
    Widget action(String title, VoidCallback pressed, {bool primary = false}) =>
        TextButton(
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: const Size(44, 44),
          ),
          onPressed: pressed,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: primary ? blue.withValues(alpha: .10) : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              title,
              style: TextStyle(
                color: primary ? blue : colors.onSurfaceVariant,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(
          radius: 12,
          backgroundColor: Colors.orange.withValues(alpha: .12),
          child: Icon(
            credits
                ? Icons.account_balance_wallet_outlined
                : Icons.error_outline,
            size: 14,
            color: dark ? Colors.orangeAccent : Colors.deepOrange,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.7,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              Wrap(
                spacing: 6,
                children: [
                  if (credits)
                    action(
                      s.commonCloudViewCredits(),
                      () =>
                          showCloudCredits(context, controller, status: status),
                      primary: true,
                    )
                  else if (canRetry &&
                      status != 413 &&
                      controller.canCompose &&
                      retry != null)
                    action(
                      s.commonRemoteAgentRetry(),
                      () => retry!(text),
                      primary: true,
                    ),
                  if (edit != null && text.isNotEmpty)
                    action(s.commonCloudEditMessage(), () => edit!(text)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

void showCloudCredits(
  BuildContext context,
  RemoteAgentController controller, {
  int? status,
}) {
  final s = stringsOf(context);
  final price = controller.tokenPricing;
  final theme = Theme.of(context);
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(s.commonCloudUsage(), style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            if (status != null)
              Text(
                status == 402
                    ? s.commonCloudInsufficient()
                    : s.commonCloudDailyLimit(),
              ),
            if (price case {
              'inputMicropointsPerToken': final int input,
              'outputMicropointsPerToken': final int output,
              'freeDailyMicropoints': final int daily,
            }) ...[
              const SizedBox(height: 12),
              Text(
                s.commonCloudTokenPrice(
                  inputRate: '$input',
                  outputRate: '$output',
                  daily: '${daily ~/ 1000000}',
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
