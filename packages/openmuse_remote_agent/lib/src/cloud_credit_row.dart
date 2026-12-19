part of '../openmuse_remote_agent.dart';

/// Key by account and service origin. Read only while the account tab is visible.
final class CloudCreditRow extends StatefulWidget {
  const CloudCreditRow({
    super.key,
    required this.endpoint,
    required this.active,
    this.createClient,
  });
  final RemoteAgentEndpoint endpoint;
  final bool active;
  final http.Client Function()? createClient;
  @override
  State<CloudCreditRow> createState() => _CloudCreditRowState();
}

class _CloudCreditRowState extends State<CloudCreditRow>
    with WidgetsBindingObserver {
  late final _wallet = _Wallet(
    widget.endpoint,
    widget.createClient?.call() ?? http.Client(),
  );
  Timer? _timer;
  bool _foreground = true;
  ModalRoute<void>? _route;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sync();
  }

  @override
  void didUpdateWidget(CloudCreditRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active != oldWidget.active) _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  void _sync() {
    _timer?.cancel();
    if (!widget.active || !_foreground) return;
    unawaited(_wallet.refresh());
    _timer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(_wallet.refresh()),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    final route = _route;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
    _wallet.dispose();
    super.dispose();
  }

  Future<void> _show() async {
    if (_wallet.showing) return;
    if (_wallet.balance == null) {
      await _wallet.refresh();
      return;
    }
    _wallet.showing = true;
    if (_wallet.spends.isEmpty) unawaited(_wallet.loadHistory());
    try {
      await showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        builder: (context) {
          if (!mounted) return const SizedBox.shrink();
          _route = ModalRoute.of<void>(context);
          return ListenableBuilder(
            listenable: _wallet,
            builder: (context, _) => mounted
                ? _CreditDetails(wallet: _wallet)
                : const SizedBox.shrink(),
          );
        },
      );
    } finally {
      _wallet.showing = false;
      _route = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final s = stringsOf(context);
    return ListenableBuilder(
      listenable: _wallet,
      builder: (context, _) {
        final amount = _wallet.balance?.available;
        return InkWell(
          onTap: _show,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 44,
                  child: Center(child: _CreditIcon(color: c.primary)),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      Text(
                        s.commonWalletBalance(),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (amount != null)
                        _Amount(amount: amount)
                      else if (_wallet.failed)
                        const Text('--')
                      else
                        Container(
                          width: 64,
                          height: 16,
                          decoration: BoxDecoration(
                            color: c.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                    ],
                  ),
                ),
                if (amount != null) ...[
                  const SizedBox(width: 8),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: c.onSurfaceVariant,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Amount extends StatelessWidget {
  const _Amount({required this.amount, this.large = false});
  final String amount;
  final bool large;
  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        amount == '1'
            ? s.commonWalletOnePoint()
            : s.commonWalletPoints(value: amount),
        maxLines: 1,
        style: TextStyle(
          fontSize: large ? 34 : 18,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

class _CreditIcon extends StatelessWidget {
  const _CreditIcon({required this.color});
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    width: 22,
    height: 22,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(width: 1.8, color: color),
    ),
    child: CustomPaint(
      size: const Size.square(17),
      painter: _SparkPainter(color),
    ),
  );
}

class _CreditDetails extends StatelessWidget {
  const _CreditDetails({required this.wallet});
  final _Wallet wallet;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context),
        c = theme.colorScheme,
        s = stringsOf(context);
    final data = wallet.balance;
    final dates = MaterialLocalizations.of(context);
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .86,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 10),
              height: 4,
              width: 36,
              decoration: BoxDecoration(
                color: c.outlineVariant,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(22, 5, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      s.commonWalletTitle(),
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    onPressed: wallet.loading
                        ? null
                        : () => wallet.refresh(manual: true),
                    icon: const Icon(Icons.refresh_rounded),
                    tooltip: s.commonWalletRefresh(),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                    tooltip: dates.closeButtonTooltip,
                  ),
                ],
              ),
            ),
            if (wallet.loading && data == null)
              const LinearProgressIndicator(minHeight: 2),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (data == null)
                      const Center(child: Text('--'))
                    else ...[
                      Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: c.primary.withValues(alpha: .085),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                _CreditIcon(color: c.primary),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    s.commonWalletAvailable(),
                                    style: TextStyle(
                                      color: c.primary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            _Amount(amount: data.available, large: true),
                            Text(
                              s.commonWalletPricing(),
                              style: theme.textTheme.bodySmall,
                            ),
                            if (data.held != '0' || data.expiry != null)
                              const Divider(height: 24),
                            if (data.held != '0')
                              Text(s.commonWalletHeld(value: data.held)),
                            if (data.expiry case final expiry?)
                              Text(
                                s.commonWalletExpiry(
                                  value: expiry.amount,
                                  date:
                                      '${dates.formatShortDate(expiry.date)} ${TimeOfDay.fromDateTime(expiry.date).format(context)}',
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        s.commonWalletHistory(),
                        style: theme.textTheme.titleMedium,
                      ),
                      for (final entry in wallet.spends)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 17,
                                backgroundColor: c.surfaceContainerHigh,
                                child: Icon(
                                  Icons.cloud_outlined,
                                  size: 18,
                                  color: c.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(dates.formatShortDate(entry.date)),
                              ),
                              Expanded(
                                child: Text(
                                  entry.amount == '1'
                                      ? s.commonWalletOnePoint()
                                      : s.commonWalletPoints(
                                          value: entry.amount,
                                        ),
                                  textAlign: TextAlign.end,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (wallet.fetching)
                        const Center(
                          child: CircularProgressIndicator.adaptive(),
                        )
                      else if (wallet.historyFailed)
                        TextButton(
                          onPressed: wallet.loadHistory,
                          child: const Text('--'),
                        )
                      else if (wallet.hasMore)
                        TextButton(
                          onPressed: wallet.loadHistory,
                          child: Text(s.commonWalletMore()),
                        )
                      else if (wallet.spends.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(22),
                          child: Text(
                            s.commonWalletEmpty(),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      const SizedBox(height: 12),
                      Text(
                        s.commonWalletRegion(),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
