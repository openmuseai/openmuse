import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

import '../mobile_build_locale.dart';
import 'workbuddy_icons.dart';

enum DiscoveryResult { empty, unavailable, signIn, found }

/// Keeps the guide in the same route as the chooser. A directory update can
/// replace this widget with the live device list while a scan is in flight.
class DesktopDiscoverySheet extends StatefulWidget {
  const DesktopDiscoverySheet({
    super.key,
    required this.onCloud,
    required this.onAccount,
    required this.onRetry,
    required this.onHelp,
    required this.account,
    required this.onGuide,
  });
  final VoidCallback onCloud, onAccount, onHelp, onGuide;
  final Future<DiscoveryResult> Function() onRetry;
  final String? account;

  @override
  State<DesktopDiscoverySheet> createState() => _DesktopDiscoverySheetState();
}

class _DesktopDiscoverySheetState extends State<DesktopDiscoverySheet> {
  bool guide = false, scanning = false;
  DiscoveryResult? result;
  Future<void> _retry() async {
    if (scanning) return;
    setState(() {
      scanning = true;
      result = null;
    });
    var response = DiscoveryResult.unavailable;
    try {
      response = await widget.onRetry();
    } on Exception {
      response = DiscoveryResult.unavailable;
    } finally {
      if (mounted) {
        setState(() {
          scanning = false;
          result = response;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context),
        theme = Theme.of(context),
        c = theme.colorScheme;
    final accent = theme.brightness == Brightness.light
        ? const Color(0xff009f80)
        : const Color(0xff49d7b4);
    final origins = RuntimeConfigScope.maybeOf(context)?.json['origins'];
    final website = origins is Map ? origins['website'] : null;
    final url = website is String
        ? Uri.parse(website).resolve('/download').toString()
        : null;
    final minor = TextStyle(
      color: c.onSurfaceVariant,
      fontSize: 14,
      height: 1.45,
    );
    final strong = TextStyle(
      color: c.onSurface,
      fontWeight: FontWeight.w500,
      fontSize: 16,
      height: 1.42,
    );
    Widget action(String text, VoidCallback tap, {String? id}) => TextButton(
      key: id == null ? null : ValueKey(id),
      onPressed: tap,
      style: TextButton.styleFrom(
        foregroundColor: accent,
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 5),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
      ),
      child: Text(text),
    );
    Widget card(int number, String label, Widget detail) => Container(
      constraints: const BoxConstraints(minHeight: 76),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      padding: const EdgeInsets.fromLTRB(12, 13, 12, 9),
      child: Row(
        children: [
          SizedBox(
            width: 36,
            child: Text(
              '$number',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: c.onSurface.withValues(alpha: .25),
                fontSize: 18,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: strong),
                detail,
              ],
            ),
          ),
        ],
      ),
    );
    final feedback = switch (result) {
      DiscoveryResult.empty => s.mobileDesktopEmpty(),
      DiscoveryResult.signIn => s.mobileDesktopLoginFirst(),
      DiscoveryResult.unavailable => s.mobileDesktopTimeout(),
      _ => null,
    };
    return SafeArea(
      top: false,
      child: AnimatedSize(
        alignment: Alignment.bottomCenter,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 240),
        child: SingleChildScrollView(
          key: ValueKey(guide ? 'wb-pair-guide' : 'wb-unbound'),
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: guide
                  ? 0
                  : MediaQuery.sizeOf(context).width.clamp(280.0, 360.0) - 64,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        guide
                            ? s.mobileDesktopMissing()
                            : s.mobileChooseADevice6d041181(),
                        key: const ValueKey('wb-device-chooser'),
                        style: strong.copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('wb-device-chooser-close'),
                      onPressed: () => Navigator.pop(context),
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).closeButtonTooltip,
                      icon: const WbIcon(WbGlyph.close, size: 20),
                    ),
                  ],
                ),
                if (!guide) ...[
                  const SizedBox(height: 2),
                  Material(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(16),
                    clipBehavior: Clip.antiAlias,
                    child: Semantics(
                      selected: true,
                      button: true,
                      child: InkWell(
                        key: const ValueKey('cloud-device-choice'),
                        onTap: widget.onCloud,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 56),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.cloud_outlined, size: 23),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  s.commonCloudName(),
                                  style: strong.copyWith(fontSize: 17),
                                ),
                              ),
                              Icon(
                                Icons.check_rounded,
                                color: accent,
                                size: 23,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        s.mobileDesktopEmpty(),
                        style: minor.copyWith(fontSize: 15),
                      ),
                      action(s.mobileDesktopRescan(), () {
                        widget.onGuide();
                        setState(() {
                          guide = true;
                        });
                      }, id: 'wb-show-pair-guide'),
                    ],
                  ),
                ] else ...[
                  Text(s.mobileDesktopSteps(), style: minor),
                  const SizedBox(height: 16),
                  card(
                    1,
                    s.mobileDesktopInstall(),
                    url == null
                        ? const SizedBox.shrink()
                        : InkWell(
                            key: const ValueKey('wb-copy-download'),
                            onTap: () async {
                              await Clipboard.setData(ClipboardData(text: url));
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(s.mobileDesktopCopied()),
                                  ),
                                );
                              }
                            },
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 40),
                              child: Row(
                                children: [
                                  Flexible(child: Text(url, style: minor)),
                                  const SizedBox(width: 6),
                                  Icon(
                                    Icons.copy_rounded,
                                    size: 17,
                                    color: accent,
                                    semanticLabel: s.mobileDesktopCopy(),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(height: 8),
                  card(
                    2,
                    s.mobileDesktopSame(),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${s.mobileDesktopAccount()} · ${widget.account ?? s.mobileDesktopGuest()}',
                            style: minor,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Flexible(
                          fit: FlexFit.loose,
                          child: action(
                            widget.account == null
                                ? s.mobileDesktopLogin()
                                : s.mobileDesktopAccountLink(),
                            widget.onAccount,
                            id: 'wb-pair-account',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  card(
                    3,
                    s.mobileDesktopShare(),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(s.mobileDesktopRead(), style: minor),
                        action(
                          s.mobileDesktopHelp(),
                          widget.onHelp,
                          id: 'wb-pair-help',
                        ),
                        Text(s.mobileDesktopHow(), style: minor),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  if (feedback != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          feedback,
                          textAlign: TextAlign.center,
                          style: minor,
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: FilledButton(
                      key: const ValueKey('wb-retry-desktop'),
                      onPressed: scanning ? null : _retry,
                      style: FilledButton.styleFrom(
                        backgroundColor: c.onSurface,
                        foregroundColor: c.surface,
                        minimumSize: const Size(0, 56),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      child: Text(
                        scanning
                            ? s.mobileDesktopChecking()
                            : s.mobileDesktopRescan(),
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
