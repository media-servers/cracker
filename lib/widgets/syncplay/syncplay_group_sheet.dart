import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/providers/syncplay/syncplay_provider.dart';

Future<void> showSyncPlayGroupSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const SyncPlayGroupSheet(),
  );
}

class SyncPlayGroupSheet extends ConsumerStatefulWidget {
  const SyncPlayGroupSheet({super.key});

  @override
  ConsumerState<SyncPlayGroupSheet> createState() => _SyncPlayGroupSheetState();
}

class _SyncPlayGroupSheetState extends ConsumerState<SyncPlayGroupSheet> {
  final _groupNameCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(syncPlayProvider.notifier).refreshGroups());
  }

  @override
  void dispose() {
    _groupNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _createGroup() async {
    final name = _groupNameCtrl.text.trim();
    if (name.isEmpty) return;
    final ok = await ref.read(syncPlayProvider.notifier).createGroup(name);
    if (ok && mounted) {
      _groupNameCtrl.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(syncPlayProvider);
    final notifier = ref.read(syncPlayProvider.notifier);
    final theme = Theme.of(context);
    final active = state.activeGroup;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.92,
        builder: (ctx, scrollCtrl) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  const Icon(IconsaxPlusLinear.people),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('SyncPlay', style: theme.textTheme.titleLarge),
                  ),
                  if (state.lastPingMs != null)
                    Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text('${state.lastPingMs} ms'),
                    ),
                  IconButton(
                    tooltip: 'Refresh groups',
                    icon: const Icon(IconsaxPlusLinear.refresh),
                    onPressed: notifier.refreshGroups,
                  ),
                ],
              ),
            ),
            if (state.loading) const LinearProgressIndicator(),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                controller: scrollCtrl,
                padding: const EdgeInsets.all(16),
                children: [
                  if (state.error != null) ...[
                    Card(
                      color: theme.colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          state.error!,
                          style: TextStyle(color: theme.colorScheme.onErrorContainer),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (active != null) ...[
                    Card(
                      color: theme.colorScheme.primaryContainer.withAlpha(110),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    active.groupName ?? 'Active Group',
                                    style: theme.textTheme.titleMedium,
                                  ),
                                ),
                                if (active.state?.value != null)
                                  Chip(
                                    visualDensity: VisualDensity.compact,
                                    label: Text(active.state!.value!),
                                  ),
                              ],
                            ),
                            if ((active.participants ?? []).isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                'Participants: ${active.participants!.join(', ')}',
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                            if (state.lastCommand != null) ...[
                              const SizedBox(height: 4),
                              Text(
                                state.lastCommand!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                FilledButton.tonalIcon(
                                  onPressed: notifier.previousItem,
                                  icon: const Icon(IconsaxPlusLinear.previous),
                                  label: const Text('Prev'),
                                ),
                                FilledButton.icon(
                                  onPressed: notifier.unpause,
                                  icon: const Icon(IconsaxPlusLinear.play),
                                  label: const Text('Play'),
                                ),
                                FilledButton.tonalIcon(
                                  onPressed: notifier.pause,
                                  icon: const Icon(IconsaxPlusLinear.pause),
                                  label: const Text('Pause'),
                                ),
                                FilledButton.tonalIcon(
                                  onPressed: notifier.nextItem,
                                  icon: const Icon(IconsaxPlusLinear.next),
                                  label: const Text('Next'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: notifier.stop,
                                  icon: const Icon(IconsaxPlusLinear.stop),
                                  label: const Text('Stop'),
                                ),
                                TextButton.icon(
                                  onPressed: notifier.leaveGroup,
                                  icon: Icon(IconsaxPlusLinear.logout, color: theme.colorScheme.error),
                                  label: Text('Leave', style: TextStyle(color: theme.colorScheme.error)),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  // Create Group
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _groupNameCtrl,
                          decoration: const InputDecoration(
                            labelText: 'New SyncPlay group name',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          onSubmitted: (_) => _createGroup(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: _createGroup,
                        icon: const Icon(IconsaxPlusLinear.add),
                        label: const Text('Create'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text('Available Groups (${state.groups.length})', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  if (state.groups.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: Center(child: Text('No active SyncPlay groups on this server.')),
                    )
                  else
                    ...state.groups.map((group) {
                      final isCurrent = active?.groupId != null && active?.groupId == group.groupId;
                      final count = group.participants?.length ?? 0;
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          leading: Icon(
                            isCurrent ? IconsaxPlusBold.people : IconsaxPlusLinear.people,
                            color: isCurrent ? theme.colorScheme.primary : null,
                          ),
                          title: Text(group.groupName ?? 'SyncPlay Group'),
                          subtitle: Text(
                            '$count participant${count == 1 ? '' : 's'}'
                            '${group.state?.value != null ? ' • ${group.state!.value}' : ''}',
                          ),
                          trailing: isCurrent
                              ? const Chip(label: Text('Joined'))
                              : FilledButton.tonal(
                                  onPressed: () => notifier.joinGroup(group),
                                  child: const Text('Join'),
                                ),
                        ),
                      );
                    }),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
