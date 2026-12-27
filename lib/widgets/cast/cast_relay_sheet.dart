import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/providers/cast/cast_relay_provider.dart';
import 'package:fladder/providers/video_player_provider.dart';

Future<void> showCastRelaySheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const CastRelaySheet(),
  );
}

class CastRelaySheet extends ConsumerStatefulWidget {
  const CastRelaySheet({super.key});

  @override
  ConsumerState<CastRelaySheet> createState() => _CastRelaySheetState();
}

class _CastRelaySheetState extends ConsumerState<CastRelaySheet> {
  final _urlCtrl = TextEditingController();
  final _hostCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    final activeUrl = ref.read(playBackModel)?.media?.url;
    if (activeUrl != null && activeUrl.isNotEmpty) {
      _urlCtrl.text = activeUrl;
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _hostCtrl.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final url = await ref.read(castRelayProvider.notifier).startRelay(
          upstreamUrl: _urlCtrl.text,
          rendererHost: _hostCtrl.text,
        );
    if (url != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cast relay server started on LAN.')),
      );
    }
  }

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$label copied.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(castRelayProvider);
    final notifier = ref.read(castRelayProvider.notifier);
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom + MediaQuery.paddingOf(context).bottom + 20,
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(IconsaxPlusLinear.mirroring_screen),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Google Cast Relay Server', style: theme.textTheme.titleLarge),
                  ),
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(state.isRunning ? 'Serving' : 'Idle'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Serves your Tailscale/HTTPS Jellyfin stream through this device’s LAN IP over plain HTTP with range-seek support, so Cast & DLNA receivers outside the tailnet can play it.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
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
              TextField(
                controller: _urlCtrl,
                decoration: const InputDecoration(
                  labelText: 'Jellyfin stream URL (pre-filled when playing)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _hostCtrl,
                decoration: const InputDecoration(
                  labelText: 'Receiver IP (optional, picks matching subnet)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 14),
              if (state.isRunning && state.relayUrl != null) ...[
                Card(
                  color: theme.colorScheme.primaryContainer.withAlpha(110),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('LAN Relay URL (${state.contentType})', style: theme.textTheme.labelMedium),
                        const SizedBox(height: 4),
                        SelectableText(
                          state.relayUrl!,
                          style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          children: [
                            FilledButton.tonalIcon(
                              icon: const Icon(IconsaxPlusLinear.copy, size: 16),
                              label: const Text('Copy URL'),
                              onPressed: () => _copy(state.relayUrl!, 'Relay URL'),
                            ),
                            if (state.subtitleVttUrl != null)
                              OutlinedButton.icon(
                                icon: const Icon(IconsaxPlusLinear.subtitle, size: 16),
                                label: const Text('Copy VTT'),
                                onPressed: () => _copy(state.subtitleVttUrl!, 'WebVTT subtitle URL'),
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
                    child: FilledButton.icon(
                      onPressed: state.loading ? null : _start,
                      icon: state.loading
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(IconsaxPlusLinear.play_circle),
                      label: Text(state.isRunning ? 'Update Relay' : 'Start Relay Server'),
                    ),
                  ),
                  if (state.isRunning) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: notifier.stopRelay,
                      icon: Icon(IconsaxPlusLinear.stop_circle, color: theme.colorScheme.error),
                      label: Text('Stop', style: TextStyle(color: theme.colorScheme.error)),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
