import 'dart:ui' show lerpDouble;
import 'package:flutter/material.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';

/// Presentation-only expansion. Draft, focus, resources and sessions stay with
/// the caller, so opening menus or changing geometry cannot lose the draft.
final class WorkBuddyComposer extends StatefulWidget {
  const WorkBuddyComposer({
    super.key,
    required this.controller,
    required this.focus,
    required this.voiceMode,
    required this.holding,
    required this.onSubmit,
    required this.onInputModeToggle,
    required this.onVoiceDown,
    required this.onVoiceUp,
    required this.onVoiceMove,
    required this.onModel,
    required this.onAttachment,
    required this.onCancel,
    required this.modelLabel,
    required this.running,
    required this.enabled,
    this.submitEnabled = true,
    this.hasAttachments = false,
    this.onPasteResource,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final bool voiceMode;
  final bool holding;
  final bool hasAttachments;
  final bool running;
  final bool enabled;
  final bool submitEnabled;
  final String modelLabel;
  final VoidCallback onSubmit;
  final VoidCallback onInputModeToggle;
  final VoidCallback onVoiceDown;
  final VoidCallback onVoiceUp;
  final ValueChanged<LongPressMoveUpdateDetails> onVoiceMove;
  final VoidCallback? onModel;
  final VoidCallback onAttachment;
  final Future<void> Function() onCancel;
  final VoidCallback? onPasteResource;

  @override
  State<WorkBuddyComposer> createState() => _WorkBuddyComposerState();
}

final class _WorkBuddyComposerState extends State<WorkBuddyComposer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation;
  bool get _expanded =>
      widget.focus.hasFocus ||
      widget.controller.text.isNotEmpty ||
      widget.hasAttachments ||
      widget.holding ||
      widget.running;

  @override
  void initState() {
    super.initState();
    _animation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      value: _expanded ? 1 : 0,
    );
    widget.focus.addListener(_changed);
    widget.controller.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animation.duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 260);
  }

  @override
  void didUpdateWidget(WorkBuddyComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focus != oldWidget.focus) {
      oldWidget.focus.removeListener(_changed);
      widget.focus.addListener(_changed);
    }
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
    _changed();
  }

  void _changed() {
    if (_expanded) {
      _animation.forward();
    } else {
      _animation.reverse();
    }
    setState(() {});
  }

  @override
  void dispose() {
    widget.focus.removeListener(_changed);
    widget.controller.removeListener(_changed);
    _animation.dispose();
    super.dispose();
  }

  Widget _mode(BuildContext context) => IconButton(
    key: const ValueKey('wb-input-mode-toggle'),
    tooltip: widget.voiceMode
        ? stringsOf(context).mobileSwitchToKeyboard2f4cc281()
        : stringsOf(context).mobileSwitchToDictation740f6546(),
    onPressed: widget.enabled && !widget.holding
        ? widget.onInputModeToggle
        : null,
    icon: Icon(
      widget.voiceMode ? Icons.keyboard_alt_outlined : Icons.mic_none_outlined,
    ),
  );

  Widget _attachment(BuildContext context) => IconButton(
    key: ValueKey(_expanded ? 'wb-plus' : 'wb-plus-collapsed'),
    tooltip: stringsOf(context).mobileAddAFileOrImageBbfddc0f(),
    onPressed: widget.enabled ? widget.onAttachment : null,
    icon: const Icon(Icons.add, size: 26),
  );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _animation,
    builder: (context, _) {
      final progress = const Cubic(.2, .8, .2, 1).transform(_animation.value);
      final toolbar = const Interval(
        80 / 260,
        230 / 260,
      ).transform(_animation.value);
      final colors = Theme.of(context).colorScheme;
      final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
      final expandedHeight = 130 + (textScale - 1).clamp(0, 2) * 64;
      return Padding(
        padding: EdgeInsets.fromLTRB(
          lerpDouble(24, 12, progress)!,
          6,
          lerpDouble(24, 12, progress)!,
          8,
        ),
        child: Container(
          key: const ValueKey('wb-composer-frame'),
          height: lerpDouble(60, expandedHeight, progress),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(lerpDouble(30, 25, progress)!),
            border: Border.all(
              color: widget.holding ? colors.primary : colors.outlineVariant,
            ),
          ),
          child: Column(
            children: [
              Expanded(
                child: Row(
                  children: [
                    ClipRect(
                      child: Align(
                        widthFactor: 1 - progress,
                        child: ExcludeFocus(
                          excluding: _expanded,
                          child: ExcludeSemantics(
                            excluding: _expanded,
                            child: IgnorePointer(
                              ignoring: _expanded,
                              child: _expanded
                                  ? const SizedBox(width: 48)
                                  : _mode(context),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: widget.voiceMode
                          ? GestureDetector(
                              key: const ValueKey('wb-voice-hold'),
                              behavior: HitTestBehavior.opaque,
                              onLongPressStart: widget.enabled
                                  ? (_) => widget.onVoiceDown()
                                  : null,
                              onLongPressMoveUpdate: widget.enabled
                                  ? widget.onVoiceMove
                                  : null,
                              onLongPressEnd: widget.enabled
                                  ? (_) => widget.onVoiceUp()
                                  : null,
                              onLongPressCancel: widget.enabled
                                  ? widget.onVoiceUp
                                  : null,
                              child: Center(
                                child: Text(
                                  widget.holding
                                      ? stringsOf(
                                          context,
                                        ).mobileReleaseToFinishSlideUpToCancel5755f1f0()
                                      : stringsOf(
                                          context,
                                        ).mobileHoldToSpeakF4dcaf7f(),
                                ),
                              ),
                            )
                          : TextField(
                              key: const ValueKey('wb-composer'),
                              controller: widget.controller,
                              focusNode: widget.focus,
                              enabled: widget.enabled,
                              expands: _expanded,
                              minLines: _expanded ? null : 1,
                              maxLines: _expanded ? null : 1,
                              textAlignVertical: _expanded
                                  ? TextAlignVertical.top
                                  : TextAlignVertical.center,
                              textInputAction: TextInputAction.send,
                              style: const TextStyle(fontSize: 16),
                              decoration: InputDecoration(
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 8,
                                ),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                filled: false,
                                hintText: stringsOf(
                                  context,
                                ).mobileMessage97302219(),
                              ),
                              onSubmitted: widget.submitEnabled
                                  ? (_) => widget.onSubmit()
                                  : null,
                              contextMenuBuilder: (context, editable) =>
                                  AdaptiveTextSelectionToolbar.buttonItems(
                                    anchors: editable.contextMenuAnchors,
                                    buttonItems: [
                                      ...editable.contextMenuButtonItems,
                                      if (widget.onPasteResource != null)
                                        ContextMenuButtonItem(
                                          label: stringsOf(
                                            context,
                                          ).resourcecenterPaste(),
                                          onPressed: () {
                                            editable.hideToolbar();
                                            widget.onPasteResource!();
                                          },
                                        ),
                                    ],
                                  ),
                            ),
                    ),
                    ClipRect(
                      child: Align(
                        widthFactor: 1 - progress,
                        child: ExcludeFocus(
                          excluding: _expanded,
                          child: ExcludeSemantics(
                            excluding: _expanded,
                            child: IgnorePointer(
                              ignoring: _expanded,
                              child: _expanded
                                  ? const SizedBox(width: 48)
                                  : _attachment(context),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              ClipRect(
                child: Align(
                  heightFactor: progress,
                  child: ExcludeFocus(
                    excluding: !_expanded,
                    child: ExcludeSemantics(
                      excluding: !_expanded,
                      child: IgnorePointer(
                        ignoring: !_expanded,
                        child: Opacity(
                          opacity: toolbar,
                          child: Transform.translate(
                            offset: Offset(0, (1 - toolbar) * 8),
                            child: SizedBox(
                              height: 48,
                              child: Row(
                                children: [
                                  if (_expanded) _mode(context),
                                  Expanded(
                                    child: TextButton.icon(
                                      key: const ValueKey('wb-model'),
                                      onPressed: widget.enabled
                                          ? widget.onModel
                                          : null,
                                      icon: const Icon(
                                        Icons.auto_awesome_outlined,
                                        size: 18,
                                      ),
                                      label: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              widget.modelLabel,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          const Icon(
                                            Icons.expand_more,
                                            size: 18,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (_expanded) _attachment(context),
                                  if (widget.running)
                                    IconButton.filledTonal(
                                      key: const ValueKey('wb-stop'),
                                      tooltip: stringsOf(
                                        context,
                                      ).mobileStopGenerating21733a02(),
                                      onPressed: widget.onCancel,
                                      icon: const Icon(
                                        Icons.stop_rounded,
                                        size: 20,
                                      ),
                                    )
                                  else
                                    IconButton.filled(
                                      key: const ValueKey('wb-send'),
                                      tooltip: stringsOf(
                                        context,
                                      ).mobileSend8457aed9(),
                                      onPressed:
                                          widget.enabled &&
                                              widget.submitEnabled &&
                                              (widget.controller.text
                                                      .trim()
                                                      .isNotEmpty ||
                                                  widget.hasAttachments)
                                          ? widget.onSubmit
                                          : null,
                                      icon: const Icon(
                                        Icons.arrow_upward_rounded,
                                        size: 20,
                                      ),
                                    ),
                                ],
                              ),
                            ),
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
  );
}
