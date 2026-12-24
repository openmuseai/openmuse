import 'package:flutter/material.dart';
import '../mobile_build_locale.dart';
import 'workbuddy_icons.dart';

const _surface = RoundedRectangleBorder(
  borderRadius: BorderRadius.vertical(top: Radius.circular(25)),
);

Future<T?> showTaskSheet<T>(BuildContext context, WidgetBuilder builder) {
  FocusScope.of(context).unfocus();
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    barrierColor: const Color(0x50000000),
    shape: _surface,
    clipBehavior: Clip.antiAlias,
    showDragHandle: false,
    sheetAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 260),
    ),
    builder: builder,
  );
}

final class _TaskSheetFrame extends StatelessWidget {
  const _TaskSheetFrame({
    required this.title,
    required this.id,
    required this.child,
  });
  final String title, id;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .82,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 11, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  key: ValueKey('$id-handle'),
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: c.onSurfaceVariant.withValues(alpha: .3),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        title,
                        key: ValueKey(id),
                        style: TextStyle(
                          color: c.onSurface,
                          fontSize: 19,
                          height: 1.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  SizedBox.square(
                    dimension: 44,
                    child: IconButton(
                      key: ValueKey('$id-close'),
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).closeButtonTooltip,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const WbIcon(WbGlyph.close, size: 20),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

final class TaskRunSettingsSheet extends StatelessWidget {
  const TaskRunSettingsSheet({
    super.key,
    required this.deviceName,
    required this.cloud,
    required this.workspaceName,
    required this.showWorkspace,
    required this.permissionLabel,
    required this.onDevice,
    required this.onWorkspace,
    required this.onPermission,
    this.sharingControl,
    this.sharingFirst = false,
    this.onUsage,
  });
  final String deviceName, workspaceName, permissionLabel;
  final bool showWorkspace, cloud;
  final Widget? sharingControl;
  final bool sharingFirst;
  final VoidCallback? onUsage;
  final VoidCallback onDevice, onWorkspace, onPermission;

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context), c = Theme.of(context).colorScheme;
    Widget group(List<Widget> rows) => Material(
      color: c.surface,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(17),
      child: Column(mainAxisSize: MainAxisSize.min, children: rows),
    );
    Widget option(
      String id,
      String label,
      String value,
      VoidCallback tap, {
      Widget? icon,
    }) => InkWell(
      key: ValueKey(id),
      onTap: tap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 60),
        padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 13),
        child: DefaultTextStyle.merge(
          style: TextStyle(fontSize: 14, height: 1.45, color: c.onSurface),
          child: LayoutBuilder(
            builder: (ctx, bounds) => Row(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: bounds.maxWidth * .46),
                  child: Text(label),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (icon != null) ...[icon, const SizedBox(width: 12)],
                      Flexible(
                        child: Text(
                          value,
                          textAlign: TextAlign.end,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                WbIcon(WbGlyph.chevron, size: 15, color: c.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
    return _TaskSheetFrame(
      id: 'wb-run-settings',
      title: s.commonTaskRunSettings(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (sharingFirst && sharingControl != null) ...[
            group([sharingControl!]),
            const SizedBox(height: 16),
          ],
          group([
            option(
              'wb-pick-device',
              s.mobileDevice37d06f01(),
              deviceName,
              onDevice,
              icon: cloud
                  ? const Icon(Icons.cloud_outlined, size: 20)
                  : const WbIcon(WbGlyph.desktop, size: 20),
            ),
            if (cloud && onUsage != null) ...[
              Divider(height: 1, thickness: 1, color: c.outlineVariant),
              option(
                'wb-cloud-usage',
                s.commonCloudUsage(),
                '',
                onUsage!,
                icon: const Icon(
                  Icons.account_balance_wallet_outlined,
                  size: 20,
                ),
              ),
            ],
          ]),
          if (showWorkspace && !cloud) ...[
            const SizedBox(height: 24),
            group([
              option(
                'wb-pick-workspace',
                s.mobileWorkspaceCbc7c9de(),
                workspaceName,
                onWorkspace,
              ),
              Divider(height: 1, thickness: 1, color: c.outlineVariant),
              option(
                'wb-pick-permission',
                s.commonPermissionMode(),
                permissionLabel,
                onPermission,
              ),
            ]),
          ],
          if (!sharingFirst && sharingControl != null) ...[
            const SizedBox(height: 16),
            group([sharingControl!]),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

final class TaskDeviceChoice {
  const TaskDeviceChoice({
    required this.id,
    required this.name,
    this.cloud = false,
    this.online = true,
  });
  final String id, name;
  final bool cloud, online;
}

final class TaskDevicesSheet extends StatelessWidget {
  const TaskDevicesSheet({
    super.key,
    required this.choices,
    required this.selected,
    required this.onPick,
    required this.onConnect,
  });
  final List<TaskDeviceChoice> choices;
  final String selected;
  final ValueChanged<String> onPick;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context), c = Theme.of(context).colorScheme;
    final hasDesktop = choices.any((choice) => !choice.cloud);
    return _TaskSheetFrame(
      id: 'wb-device-chooser',
      title: s.mobileChooseADevice6d041181(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final choice in choices) ...[
            if (choice != choices.first)
              Divider(height: 1, thickness: 1, color: c.outlineVariant),
            Semantics(
              selected: choice.id == selected,
              button: true,
              enabled: choice.online,
              child: InkWell(
                key: ValueKey(
                  choice.cloud
                      ? 'cloud-device-choice'
                      : 'wb-device-select-${choice.id}',
                ),
                onTap: choice.online ? () => onPick(choice.id) : null,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 65),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 15,
                  ),
                  child: Opacity(
                    opacity: choice.online ? 1 : .45,
                    child: Row(
                      children: [
                        if (choice.cloud)
                          Icon(
                            Icons.cloud_outlined,
                            size: 22,
                            color: c.onSurface,
                          )
                        else
                          const WbIcon(WbGlyph.desktop, size: 22),
                        const SizedBox(width: 13),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                choice.name,
                                style: TextStyle(
                                  fontWeight: FontWeight.w500,
                                  fontSize: 15,
                                  color: c.onSurface,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (!choice.online)
                                Text(
                                  s.mobileOffline054e29cd(),
                                  style: TextStyle(
                                    fontSize: 11,
                                    height: 1.8,
                                    color: c.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (choice.id == selected) ...[
                          const SizedBox(width: 13),
                          Icon(
                            Icons.check_rounded,
                            key: const ValueKey('wb-selected-device'),
                            size: 20,
                            color: c.primary,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (!hasDesktop)
            TextButton(
              onPressed: onConnect,
              child: Text(s.mobileConnectDesktopA9885c8c()),
            ),
        ],
      ),
    );
  }
}
