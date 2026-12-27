import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/models/syncplay/syncplay_models.dart';
import 'package:fladder/providers/syncplay/syncplay_provider.dart';
import 'package:fladder/widgets/syncplay/syncplay_group_sheet.dart';

/// Main-screen SyncPlay icon button aligned with Chudder's SyncPlayButton.
class SyncPlayButton extends ConsumerWidget {
  const SyncPlayButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(syncPlayProvider);
    final inGroup = state.isInGroup;
    final theme = Theme.of(context);
    final dotColor = switch (state.groupState) {
      SyncPlayGroupState.playing => Colors.greenAccent,
      SyncPlayGroupState.paused => Colors.amber,
      SyncPlayGroupState.waiting => Colors.orangeAccent,
      _ => theme.colorScheme.primary,
    };

    return IconButton(
      tooltip: inGroup ? 'SyncPlay (${state.groupName ?? 'Active'})' : 'SyncPlay',
      onPressed: () => showSyncPlayGroupSheet(context),
      icon: Stack(
        clipBehavior: Clip.none,
        children: [
          Icon(
            inGroup ? IconsaxPlusBold.people : IconsaxPlusLinear.people,
            color: inGroup ? theme.colorScheme.primary : null,
          ),
          if (inGroup)
            Positioned(
              right: -2,
              top: -2,
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
