import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/models/item_base_model.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/cast/cast_relay_provider.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/providers/video_player_provider.dart';

Future<void> showCastRelaySheet(
  BuildContext context, {
  ItemBaseModel? item,
  String? itemId,
  String? upstreamUrl,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => CastRelaySheet(
      item: item,
      itemId: itemId,
      initialUpstreamUrl: upstreamUrl,
    ),
  );
}

class CastRelaySheet extends ConsumerStatefulWidget {
  const CastRelaySheet({
    super.key,
    this.item,
    this.itemId,
    this.initialUpstreamUrl,
  });

  final ItemBaseModel? item;
  final String? itemId;
  final String? initialUpstreamUrl;

  @override
  ConsumerState<CastRelaySheet> createState() => _CastRelaySheetState();
}

class _CastRelaySheetState extends ConsumerState<CastRelaySheet> {
  final _urlCtrl = TextEditingController();
  final _hostCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    final resolved = _resolveMediaUrl();
    if (resolved != null && resolved.isNotEmpty) {
      _urlCtrl.text = resolved;
    }
    Future.microtask(() async {
      final notifier = ref.read(castRelayProvider.notifier);
      // Always start scanning for nearby Cast receivers automatically.
      notifier.scanReceivers();
      // Auto-start the relay server whenever we have a media URL.
      if (_urlCtrl.text.trim().isNotEmpty) {
        await notifier.startRelay(
          upstreamUrl: _urlCtrl.text.trim(),
          rendererHost: _hostCtrl.text.trim(),
        );
      }
    });
  }

  String? _resolveMediaUrl() {
    if (widget.initialUpstreamUrl?.isNotEmpty == true) {
      return widget.initialUpstreamUrl;
    }
    final activeUrl = ref.read(playBackModel)?.media?.url;
    if (activeUrl != null && activeUrl.isNotEmpty) {
      return activeUrl;
    }
    final id = widget.item?.id ?? widget.itemId;
    if (id == null || id.isEmpty) return null;
    final base = (ref.read(serverUrlProvider) ?? '').replaceAll(RegExp(r'/+$'), '');
    final token = ref.read(userProvider)?.credentials.token ?? '';
    if (base.isEmpty) return null;
    final query = token.isNotEmpty ? '?static=true&api_key=${Uri.encodeQueryComponent(token)}' : '?static=true';
    return '$base/Videos/$id/stream$query';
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
        const SnackBar(content: Text('Cast relay server ready on LAN.')),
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
        child: SingleChildScrollView(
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
                    child: Text(
                      widget.item?.name ?? 'Google Cast Relay Server',
                      style: theme.textTheme.titleLarge,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(state.isRunning ? 'Serving' : 'Idle'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Auto-relays your Tailscale/HTTPS Jellyfin stream over your device’s LAN IP so Cast & DLNA receivers outside the tailnet can play it.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 14),
              // Discovered receivers
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Nearby Cast Receivers (${state.receivers.length})',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  if (state.scanning)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  IconButton(
                    tooltip: 'Rescan LAN',
                    icon: const Icon(IconsaxPlusLinear.refresh, size: 18),
                    onPressed: notifier.scanReceivers,
                  ),
                ],
              ),
              if (state.receivers.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    state.scanning
                        ? 'Scanning local network for Chromecast / Cast receivers...'
                        : 'No receivers found on LAN. Enter an IP below or tap refresh.',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                )
              else
                ...state.receivers.map((receiver) {
                  final selected = state.selectedReceiver?.id == receiver.id;
                  return Card(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      dense: true,
                      leading: Icon(
                        IconsaxPlusLinear.monitor,
                        color: selected ? theme.colorScheme.primary : null,
                      ),
                      title: Text(receiver.name),
                      subtitle: Text([
                        receiver.host,
                        if (receiver.model?.isNotEmpty == true) receiver.model!,
                      ].join(' • ')),
                      trailing: selected
                          ? const Chip(visualDensity: VisualDensity.compact, label: Text('Selected'))
                          : FilledButton.tonal(
                              onPressed: () async {
                                _hostCtrl.text = receiver.host;
                                await notifier.selectReceiver(receiver, upstreamUrl: _urlCtrl.text);
                              },
                              child: const Text('Use'),
                            ),
                    ),
                  );
                }),
              const SizedBox(height: 8),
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
                  labelText: 'Jellyfin stream URL (auto-detected)',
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
