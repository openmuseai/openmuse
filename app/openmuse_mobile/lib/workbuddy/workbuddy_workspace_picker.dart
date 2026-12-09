import 'package:flutter/material.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'workbuddy_models.dart';

final class WorkBuddyWorkspacePicker extends StatelessWidget {
  const WorkBuddyWorkspacePicker({
    super.key,
    required this.workspaces,
    required this.selected,
  });
  final List<WbWorkspace> workspaces;
  final String selected;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .7,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text(
              stringsOf(context).mobileChooseAWorkspace017a91b6(),
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                if (workspaces.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      stringsOf(
                        context,
                      ).mobileNoWorkspacesAreAvailableOnThisDevice08eae7ea(),
                    ),
                  ),
                for (final workspace in workspaces)
                  ListTile(
                    key: ValueKey('workspace-${workspace.id}'),
                    title: Text(workspace.name),
                    trailing: workspace.id == selected
                        ? const Icon(Icons.check, size: 20)
                        : null,
                    onTap: () => Navigator.pop(context, workspace.id),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
