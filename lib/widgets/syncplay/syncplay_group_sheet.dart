import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/providers/syncplay/syncplay_provider.dart';

Future<void> showSyncPlayGroupSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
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
    final groups = ref.watch(syncPlayGroupsProvider);
    final loading = ref.watch(syncPlayLoadingProvider);
    final error = ref.watch(syncPlayErrorProvider);
    final pingMs = ref.watch(syncPlayPingMsProvider);
    final notifier = ref.read(syncPlayProvider.notifier);
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.72,
        maxChildSize: 0.94,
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
                  if (pingMs > 0)
                    Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text('$pingMs ms'),
                    ),
                  IconButton(
                    tooltip: 'Refresh groups',
                    icon: const Icon(IconsaxPlusLinear.refresh),
                    onPressed: notifier.refreshGroups,
                  ),
                ],
              ),
            ),
            if (loading) const LinearProgressIndicator(),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                controller: scrollCtrl,
                padding: const EdgeInsets.all(16),
                children: [
                  if (error != null) ...[
                    Card(
                      color: theme.colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          error,
                          style: TextStyle(color: theme.colorScheme.onErrorContainer),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (state.isInGroup) ...[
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
                                    state.groupName ?? 'Active Group',
                                    style: theme.textTheme.titleMedium,
                                  ),
                                ),
                                Chip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(state.groupState.name),
                                ),
                              ],
                            ),
                            if (state.participants.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: state.participants
                                    .map(
                                      (p) => Chip(
                                        visualDensity: VisualDensity.compact,
                                        avatar: const Icon(IconsaxPlusLinear.user, size: 14),
                                        label: Text(p),
                                      ),
                                    )
                                    .toList(),
                              ),
                            ],
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                FilledButton.tonalIcon(
                                  onPressed: notifier.requestPreviousItem,
                                  icon: const Icon(IconsaxPlusLinear.previous),
                                  label: const Text('Prev'),
                                ),
                                FilledButton.icon(
                                  onPressed: notifier.requestPlay,
                                  icon: const Icon(IconsaxPlusLinear.play),
                                  label: const Text('Play'),
                                ),
                                FilledButton.tonalIcon(
                                  onPressed: notifier.requestPause,
                                  icon: const Icon(IconsaxPlusLinear.pause),
                                  label: const Text('Pause'),
                                ),
                                FilledButton.tonalIcon(
                                  onPressed: notifier.requestNextItem,
                                  icon: const Icon(IconsaxPlusLinear.next),
                                  label: const Text('Next'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: notifier.requestStop,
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
                  Text('Available Groups (${groups.length})', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  if (groups.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: Center(child: Text('No active SyncPlay groups on this server.')),
                    )
                  else
                    ...groups.map((group) {
                      final isCurrent = state.groupId != null && state.groupId == group.groupId;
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
