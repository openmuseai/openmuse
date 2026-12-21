import 'package:flutter/material.dart';
import 'package:muse_dsh_conversation_protocol/muse_dsh_conversation_protocol.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';

/// A single searchable panel. Provider names are headings, never navigation.
/// Values and ordering come directly from the connected runtime's catalogue.
final class WorkBuddyModelPicker extends StatefulWidget {
  const WorkBuddyModelPicker({
    super.key,
    required this.models,
    required this.provider,
    required this.model,
  });

  final List<DshNativeModelOption> models;
  final String? provider;
  final String? model;

  @override
  State<WorkBuddyModelPicker> createState() => _WorkBuddyModelPickerState();
}

final class _WorkBuddyModelPickerState extends State<WorkBuddyModelPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final groups = <String, List<DshNativeModelOption>>{};
    for (final model in widget.models) {
      if (_query.isNotEmpty &&
          !'${model.providerName} ${model.provider} ${model.name} ${model.id}'
              .toLowerCase()
              .contains(_query)) {
        continue;
      }
      (groups[model.provider] ??= []).add(model);
    }
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 410,
              maxHeight: MediaQuery.sizeOf(context).height * .68,
            ),
            child: Material(
              key: const ValueKey('wb-model-panel'),
              color: colors.surfaceContainerHigh,
              elevation: 12,
              shadowColor: colors.shadow.withValues(alpha: .18),
              shape: RoundedRectangleBorder(
                side: BorderSide(color: colors.outlineVariant),
                borderRadius: BorderRadius.circular(24),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
                    child: TextField(
                      key: const ValueKey('wb-model-search'),
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: stringsOf(context).commonSearchModels(),
                        border: InputBorder.none,
                        suffixIcon: IconButton(
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).closeButtonTooltip,
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ),
                      onChanged: (value) =>
                          setState(() => _query = value.trim().toLowerCase()),
                    ),
                  ),
                  Flexible(
                    child: groups.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              stringsOf(context).commonNoMatchingModels(),
                            ),
                          )
                        : ListView(
                            shrinkWrap: true,
                            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                            children: [
                              for (final group in groups.entries) ...[
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    12,
                                    12,
                                    12,
                                    4,
                                  ),
                                  child: Text(
                                    group.value.first.providerName,
                                    key: ValueKey(
                                      'wb-model-provider-${group.key}',
                                    ),
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelLarge
                                        ?.copyWith(
                                          color: colors.onSurfaceVariant,
                                        ),
                                  ),
                                ),
                                for (final option in group.value)
                                  ListTile(
                                    key: ValueKey(
                                      'wb-model-${option.provider}-${option.id}',
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(18),
                                    ),
                                    title: Text(option.name),
                                    trailing:
                                        option.provider == widget.provider &&
                                            option.id == widget.model
                                        ? const Icon(Icons.check, size: 20)
                                        : null,
                                    onTap: () => Navigator.pop(context, option),
                                  ),
                              ],
                            ],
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
}
