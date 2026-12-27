import 'dart:io';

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
      notifier.scanReceivers();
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
    final title = widget.item?.name ?? 'Cracker Stream';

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
                      widget.item?.name ?? 'Cast to Device',
                      style: theme.textTheme.titleLarge,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(state.casting ? (state.castPlayerState ?? 'Casting') : (state.isRunning ? 'Relay Ready' : 'Idle')),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Tap Cast on any Google Cast / Android TV device to start playback directly through this phone’s LAN relay.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              if (state.casting && state.selectedReceiver != null) ...[
                const SizedBox(height: 12),
                Card(
                  color: theme.colorScheme.primaryContainer.withAlpha(140),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Casting to ${state.selectedReceiver!.name}',
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            FilledButton.icon(
                              onPressed: notifier.castPlay,
                              icon: const Icon(IconsaxPlusLinear.play, size: 18),
                              label: const Text('Play'),
                            ),
                            FilledButton.tonalIcon(
                              onPressed: notifier.castPause,
                              icon: const Icon(IconsaxPlusLinear.pause, size: 18),
                              label: const Text('Pause'),
                            ),
                            OutlinedButton.icon(
                              onPressed: notifier.castStop,
                              icon: const Icon(IconsaxPlusLinear.stop, size: 18),
                              label: const Text('Stop'),
                            ),
                            TextButton.icon(
                              onPressed: notifier.castDisconnect,
                              icon: Icon(IconsaxPlusLinear.close_circle, size: 18, color: theme.colorScheme.error),
                              label: Text('Disconnect', style: TextStyle(color: theme.colorScheme.error)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Nearby Receivers (${state.receivers.length})',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  if (state.scanning)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  if (Platform.isAndroid)
                    IconButton(
                      tooltip: 'Mirror via Android Cast / Miracast',
                      icon: const Icon(IconsaxPlusLinear.screenmirroring, size: 18),
                      onPressed: notifier.openSystemCastSettings,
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
                        ? 'Scanning LAN for Google Cast, DIAL / Fire TV & DLNA receivers...'
                        : 'No receivers found on LAN. Make sure the TV/Fire TV is on the same Wi-Fi, or enter its IP below.',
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
                        receiver.supportsOneTapCast ? IconsaxPlusLinear.mirroring_screen : IconsaxPlusLinear.monitor,
                        color: selected ? theme.colorScheme.primary : null,
                      ),
                      title: Text(receiver.name),
                      subtitle: Text([
                        receiver.kindLabel,
                        receiver.host,
                        if (receiver.manufacturer?.isNotEmpty == true) receiver.manufacturer!,
                        if (receiver.model?.isNotEmpty == true && receiver.model != receiver.kindLabel) receiver.model!,
                      ].join(' • ')),
                      trailing: FilledButton.tonalIcon(
                        icon: Icon(
                          receiver.supportsOneTapCast ? IconsaxPlusLinear.play : IconsaxPlusLinear.link,
                          size: 16,
                        ),
                        label: Text(receiver.supportsOneTapCast ? (selected && state.casting ? 'Recast' : 'Cast') : 'Relay'),
                        onPressed: state.loading
                            ? null
                            : () async {
                                _hostCtrl.text = receiver.host;
                                final ok = await notifier.castToReceiver(
                                  receiver,
                                  upstreamUrl: _urlCtrl.text,
                                  title: title,
                                );
                                if (ok && mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        receiver.supportsOneTapCast
                                            ? 'Casting to ${receiver.name}...'
                                            : 'Relay bound for ${receiver.name}. Copy URL below.',
                                      ),
                                    ),
                                  );
                                }
                              },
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
                  color: theme.colorScheme.surfaceContainerHighest,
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
