part of '../openmuse_cloud_workspace_plugin.dart';

/// Keep the tap recognizer and scrolling in Flutter's gesture arena. A hold
/// wins once, on timeout, so pointer-up cannot activate an item underneath.
class _HoldTarget extends StatelessWidget {
  const _HoldTarget({required this.child, required this.onHold});
  final Widget child;
  final ValueChanged<Offset> onHold;

  @override
  Widget build(BuildContext context) {
    void keyboardMenu() {
      final box = context.findRenderObject() as RenderBox;
      onHold(box.localToGlobal(box.size.center(Offset.zero)));
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f10, shift: true):
            keyboardMenu,
        const SingleActivator(LogicalKeyboardKey.contextMenu): keyboardMenu,
      },
      child: Semantics(
        onLongPress: keyboardMenu,
        child: RawGestureDetector(
          excludeFromSemantics: true,
          gestures: {
            _SingleHold: GestureRecognizerFactoryWithHandlers<_SingleHold>(
              _SingleHold.new,
              (g) => g.onLongPressStart = (d) => onHold(d.globalPosition),
            ),
          },
          child: GestureDetector(
            onSecondaryTapUp: (d) => onHold(d.globalPosition),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _SingleHold extends LongPressGestureRecognizer {
  _SingleHold() : super(duration: const Duration(milliseconds: 450)) {
    gestureSettings = const DeviceGestureSettings(touchSlop: 9);
  }
  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (state != GestureRecognizerState.ready) {
      resolve(GestureDisposition.rejected);
      return;
    }
    super.addAllowedPointer(event);
  }
}

typedef _Command = ({
  String title,
  IconData icon,
  VoidCallback run,
  bool danger,
});

class _AnchoredActions extends StatelessWidget {
  const _AnchoredActions(this.point, this.commands);
  final Offset point;
  final List<_Command> commands;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final c = Theme.of(context).colorScheme;
      final media = MediaQuery.of(context);
      final padding = media.padding;
      final w = box.maxWidth;
      final top = padding.top + 8;
      final bottom =
          box.maxHeight - media.viewInsets.bottom - padding.bottom - 8;
      final width = (w - padding.horizontal - 24).clamp(0.0, 214.0);
      final x = (point.dx - width / 2).clamp(
        padding.left + 12,
        w - width - padding.right - 12,
      );
      final h = media.textScaler.scale(16).clamp(24.0, 80.0) + 24;
      final desired = commands.length * h + 12;
      final below = bottom - point.dy - 16, above = point.dy - top - 16;
      final up = below < desired && above > below;
      final height = desired.clamp(
        0.0,
        (up ? above : below).clamp(0.0, double.infinity),
      );
      final y = up ? point.dy - 16 - height : point.dy + 16;
      return Stack(
        children: [
          Positioned(
            left: x,
            top: y,
            width: width,
            height: height,
            child: Material(
              key: const ValueKey('shared-actions'),
              color: c.surface,
              elevation: 9,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  children: [
                    for (final command in commands)
                      SizedBox(
                        height: h,
                        width: double.infinity,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            alignment: Alignment.centerLeft,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            foregroundColor: command.danger
                                ? c.error
                                : c.onSurface,
                          ),
                          icon: Icon(command.icon, size: 20),
                          label: Text(
                            command.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onPressed: () => Navigator.pop(context, command.run),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: point.dx.clamp(x + 17, x + width - 17) - 6,
            top: (up ? y + height : y) - 6,
            child: IgnorePointer(
              child: Transform.rotate(
                angle: .785398,
                child: ColoredBox(
                  color: c.surface,
                  child: const SizedBox.square(dimension: 12),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
