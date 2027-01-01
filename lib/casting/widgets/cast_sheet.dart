import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fladder/casting/cast_engine_provider.dart';
import 'package:fladder/casting/models/cast_models.dart';
import 'package:fladder/casting/widgets/dark_remote_screen.dart';
import 'package:fladder/casting/widgets/extended_sources_sheet.dart';
import 'package:fladder/models/item_base_model.dart';
import 'package:fladder/providers/branding_provider.dart';
import 'package:fladder/screens/settings/widgets/branding_settings_section.dart';
import 'package:fladder/widgets/shared/cracker_logo.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/syncplay/syncplay_provider.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/providers/video_player_provider.dart';

Future<void> showGo2TvCastSheet(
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
    backgroundColor: Colors.transparent,
    builder: (_) => Go2TvCastSheet(
      item: item,
      itemId: itemId,
      initialUpstreamUrl: upstreamUrl,
    ),
  );
}

class Go2TvCastSheet extends ConsumerStatefulWidget {
  const Go2TvCastSheet({
    super.key,
    this.item,
    this.itemId,
    this.initialUpstreamUrl,
  });

  final ItemBaseModel? item;
  final String? itemId;
  final String? initialUpstreamUrl;

  @override
  ConsumerState<Go2TvCastSheet> createState() => _Go2TvCastSheetState();
}

class _Go2TvCastSheetState extends ConsumerState<Go2TvCastSheet> with WidgetsBindingObserver {
  bool _batteryBannerDismissed = false;
  String? _resolvedUpstream;
  double? _pendingSeek;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resolvedUpstream = _resolveMediaUrl();
    Future.microtask(() async {
      final notifier = ref.read(castEngineProvider.notifier);
      final runtimeSec = widget.item?.overview.runTime?.inSeconds.toDouble();
      if (runtimeSec != null && runtimeSec > 0) {
        notifier.setFallbackDuration(runtimeSec);
      }
      notifier.checkBatteryOptimization();
      notifier.scanDevices();
      final url = _resolvedUpstream;
      if (url != null && url.isNotEmpty) {
        final activePlayback = ref.read(playBackModel);
        final targetId = widget.item?.id ?? widget.itemId;
        final streams = (activePlayback != null &&
                (targetId == null || activePlayback.item.id == targetId))
            ? (activePlayback.mediaStreams ?? widget.item?.streamModel)
            : widget.item?.streamModel;
        final audioTracks = streams?.audioStreams
                .map((a) => CastTrackOption(index: a.index, label: a.displayTitle, codec: a.codec))
                .toList() ??
            const <CastTrackOption>[];
        final subTracks = streams?.subStreams
                .map(
                  (s) => CastTrackOption(
                    index: s.index,
                    label: s.displayTitle,
                    url: s.url,
                    codec: s.codec,
                    isExternal: s.isExternal,
                    isBitmap: const {
                      'dvdsub',
                      'dvb_subtitle',
                      'vobsub',
                    }.contains(s.codec.toLowerCase()),
                  ),
                )
                .toList() ??
            const <CastTrackOption>[];
        final defaultAudioIdx = (streams?.defaultAudioStreamIndex != null &&
                streams!.defaultAudioStreamIndex! >= 0)
            ? streams.defaultAudioStreamIndex
            : (audioTracks.isNotEmpty ? audioTracks.first.index : null);
        final defaultSubIdx = (streams?.defaultSubStreamIndex != null &&
                streams!.defaultSubStreamIndex! >= 0)
            ? streams.defaultSubStreamIndex
            : null;
        notifier.setQueueItem(
          CastQueueItem(
            id: targetId ?? url,
            title: widget.item?.name ?? 'Cracker Stream',
            upstreamUrl: url,
            audioTracks: audioTracks,
            subtitles: subTracks,
            selectedAudioIndex: defaultAudioIdx,
            selectedSubtitleIndex: defaultSubIdx,
          ),
        );
        await notifier.startServer(
          upstreamUrl: url,
          title: widget.item?.name,
        );
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(castEngineProvider.notifier).checkBatteryOptimization();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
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

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$label copied.')));
    }
  }

  Future<void> _showDiagnosticsDialog(CastEngineNotifier notifier) async {
    final text = await notifier.exportDiagnostics();
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cast Diagnostics'),
        content: SingleChildScrollView(
          child: SelectableText(text, style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              Navigator.pop(ctx);
            },
            child: const Text('Copy'),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  Widget _badge(BuildContext context, String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: fg, fontWeight: FontWeight.w600, fontSize: 10),
      ),
    );
  }

  Widget? _buildBatteryBanner(BuildContext context, CastEngineState state, CastEngineNotifier notifier) {
    if (!(!kIsWeb && Platform.isAndroid) || state.ignoringBatteryOptimizations || _batteryBannerDismissed) {
      return null;
    }
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            Icon(IconsaxPlusLinear.battery_charging, size: 18, color: theme.colorScheme.onSecondaryContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Allow Background Activity so Android keeps casting alive on screen lock.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSecondaryContainer),
              ),
            ),
            TextButton(onPressed: notifier.requestBatteryOptimizationExemption, child: const Text('Allow')),
            IconButton(
              tooltip: 'Dismiss',
              icon: const Icon(Icons.close, size: 16),
              onPressed: () => setState(() => _batteryBannerDismissed = true),
            ),
          ],
        ),
      ),
    );
  }

  String _formatDuration(double seconds) {
    final total = seconds.isFinite && seconds > 0 ? seconds.round() : 0;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(castEngineProvider);
    final notifier = ref.read(castEngineProvider.notifier);
    final syncPlayState = ref.watch(syncPlayProvider);
    final theme = Theme.of(context);
    final title = widget.item?.name ?? 'Cracker Stream';
    final batteryBanner = _buildBatteryBanner(context, state, notifier);

    if (state.casting) {
      return DarkRemoteView(
        state: state,
        notifier: notifier,
        title: title,
        batteryBanner: batteryBanner,
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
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
              ?batteryBanner,
              Row(
                children: [
                  if (ref.watch(brandingProvider.select((b) => b.customLogoPath)) != null)
                    const CrackerLogo(size: 24, borderRadius: 6)
                  else
                    const Icon(IconsaxPlusLinear.mirroring_screen),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(title, style: theme.textTheme.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: 8),
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(state.isRunning ? 'Relay Ready' : 'Idle'),
                  ),
                ],
              ),
              if (syncPlayState.isInGroup) ...[
                const SizedBox(height: 6),
                _badge(
                  context,
                  'SyncPlay Active',
                  theme.colorScheme.primaryContainer,
                  theme.colorScheme.onPrimaryContainer,
                ),
              ],
              const SizedBox(height: 12),
              // Cast to Laptop / Web Browser card
              Card(
                color: theme.colorScheme.surfaceContainerHigh,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(IconsaxPlusLinear.global, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Cast to Laptop / Web Browser',
                              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                          _badge(
                            context,
                            state.browserConnected ? 'Connected' : 'Waiting for browser...',
                            state.browserConnected ? Colors.green.withAlpha(45) : theme.colorScheme.surfaceContainerHighest,
                            state.browserConnected ? Colors.green : theme.colorScheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (state.browserUrl != null ||
                          (state.tailscaleUrl != null && state.tailscaleUrl!.isNotEmpty) ||
                          (state.mdnsUrl != null && state.mdnsUrl!.isNotEmpty)) ...[
                        if (state.browserUrl != null)
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SelectableText(
                                      state.browserUrl!,
                                      style: theme.textTheme.titleSmall?.copyWith(
                                        fontFamily: 'monospace',
                                        fontWeight: FontWeight.w700,
                                        color: theme.colorScheme.primary,
                                      ),
                                    ),
                                    Text(
                                      'LAN / Hotspot',
                                      style: theme.textTheme.labelSmall?.copyWith(
                                        color: theme.colorScheme.onSurfaceVariant.withAlpha(190),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: 'Copy LAN / Hotspot URL',
                                icon: const Icon(IconsaxPlusLinear.copy, size: 18),
                                onPressed: () => _copy(state.browserUrl!, 'LAN / Hotspot URL'),
                              ),
                            ],
                          ),
                        if (state.tailscaleUrl != null && state.tailscaleUrl!.isNotEmpty)
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SelectableText(
                                      state.tailscaleUrl!,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        fontFamily: 'monospace',
                                        fontWeight: FontWeight.w600,
                                        color: theme.colorScheme.secondary,
                                      ),
                                    ),
                                    Text(
                                      'Tailscale',
                                      style: theme.textTheme.labelSmall?.copyWith(
                                        color: theme.colorScheme.onSurfaceVariant.withAlpha(190),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: 'Copy Tailscale URL',
                                icon: const Icon(IconsaxPlusLinear.copy, size: 18),
                                onPressed: () => _copy(state.tailscaleUrl!, 'Tailscale URL'),
                              ),
                            ],
                          ),
                        if (state.mdnsUrl != null && state.mdnsUrl!.isNotEmpty)
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SelectableText(
                                      state.mdnsUrl!,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        fontFamily: 'monospace',
                                        color: theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                    Text(
                                      'Same Wi-Fi / Split DNS .local',
                                      style: theme.textTheme.labelSmall?.copyWith(
                                        color: theme.colorScheme.onSurfaceVariant.withAlpha(180),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: 'Copy .local URL',
                                icon: const Icon(IconsaxPlusLinear.copy, size: 18),
                                onPressed: () => _copy(state.mdnsUrl!, '.local URL'),
                              ),
                            ],
                          ),
                      ] else ...[
                        Text(
                          'Open on any laptop or TV browser on the same Wi-Fi.',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 8),
                        FilledButton.tonalIcon(
                          onPressed: (state.loading || (_resolvedUpstream ?? '').isEmpty)
                              ? null
                              : () => notifier.startServer(upstreamUrl: _resolvedUpstream!, title: title),
                          icon: const Icon(IconsaxPlusLinear.play_circle, size: 18),
                          label: const Text('Generate Browser Link'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if ((state.casting || state.browserConnected) && state.durationSec > 0) ...[
                const SizedBox(height: 12),
                Card(
                  color: theme.colorScheme.surfaceContainerHigh,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Slider(
                          value: (_pendingSeek ?? state.positionSec).clamp(0.0, state.durationSec),
                          min: 0,
                          max: state.durationSec,
                          onChanged: (v) => setState(() => _pendingSeek = v),
                          onChangeEnd: (v) {
                            setState(() => _pendingSeek = null);
                            notifier.seek(v);
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                '${_formatDuration((_pendingSeek ?? state.positionSec).clamp(0.0, state.durationSec))} / ${_formatDuration(state.durationSec)}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: 'Back 10s',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.replay_10_rounded, size: 20),
                                    onPressed: () => notifier.skipBy(-10),
                                  ),
                                  IconButton(
                                    tooltip: 'Forward 30s',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.forward_30_rounded, size: 20),
                                    onPressed: () => notifier.skipBy(30),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if ((state.isRunning || state.casting || state.browserConnected) &&
                  ((state.currentItem?.audioTracks.isNotEmpty ?? false) ||
                      (state.currentItem?.subtitles.isNotEmpty ?? false))) ...[
                const SizedBox(height: 12),
                Card(
                  color: theme.colorScheme.surfaceContainerHigh,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Audio & Subtitles (TV / Relay)',
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 10),
                        if (state.currentItem!.audioTracks.isNotEmpty)
                          DropdownButtonFormField<int>(
                            initialValue: state.currentItem!.audioTracks
                                    .any((a) => a.index == state.currentItem!.selectedAudioIndex)
                                ? state.currentItem!.selectedAudioIndex
                                : state.currentItem!.audioTracks.first.index,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Audio Track',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            items: state.currentItem!.audioTracks
                                .map((a) => DropdownMenuItem<int>(
                                      value: a.index,
                                      child: Text(a.label, overflow: TextOverflow.ellipsis),
                                    ))
                                .toList(),
                            onChanged: (idx) {
                              if (idx == null) return;
                              final track = state.currentItem!.audioTracks.where((a) => a.index == idx).firstOrNull;
                              if (track != null) notifier.selectAudioTrack(track);
                            },
                          ),
                        if (state.currentItem!.audioTracks.isNotEmpty && state.currentItem!.subtitles.isNotEmpty)
                          const SizedBox(height: 10),
                        if (state.currentItem!.subtitles.isNotEmpty)
                          DropdownButtonFormField<int?>(
                            key: ValueKey(state.currentItem!.selectedSubtitleIndex),
                            initialValue: state.currentItem!.subtitles
                                    .any((s) => s.index == state.currentItem!.selectedSubtitleIndex)
                                ? state.currentItem!.selectedSubtitleIndex
                                : null,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Subtitle / CC',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            items: [
                              const DropdownMenuItem<int?>(value: null, child: Text('Off')),
                              ...state.currentItem!.subtitles.map((s) => DropdownMenuItem<int?>(
                                    value: s.index,
                                    child: Text(s.label, overflow: TextOverflow.ellipsis),
                                  )),
                            ],
                            onChanged: (idx) async {
                              if (idx == null) {
                                await notifier.selectSubtitleTrack(null);
                              } else {
                                final track = state.currentItem!.subtitles.where((s) => s.index == idx).firstOrNull;
                                await notifier.selectSubtitleTrack(track);
                              }
                              if (!mounted) return;
                              final warn = ref.read(castEngineProvider).subtitleWarning;
                              if (warn != null && warn.isNotEmpty) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(warn)),
                                );
                              }
                            },
                          ),
                        if (state.currentItem!.subtitles
                                .where((s) => s.index == state.currentItem!.selectedSubtitleIndex)
                                .firstOrNull
                                ?.isBitmap ==
                            true) ...[
                          const SizedBox(height: 8),
                          Text(
                            'Image subtitles (DVD/VobSub) are supported directly on native receivers like Kodi and cannot be rendered in the browser.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.tertiary,
                            ),
                          ),
                        ],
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
                      state.scanning ? 'Scanning Wi-Fi...' : 'Nearby Receivers (${state.devices.length})',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  if (state.scanning)
                    const Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
                  IconButton(
                    tooltip: 'Refresh',
                    icon: const Icon(IconsaxPlusLinear.refresh, size: 18),
                    onPressed: notifier.scanDevices,
                  ),
                ],
              ),
              if (state.devices.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    state.scanning
                        ? 'Scanning Wi-Fi for Google Cast, DLNA & AirPlay...'
                        : 'No receivers found on this Wi-Fi — tap Refresh or use the browser link above.',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                )
              else
                ...state.devices.map((device) {
                  final (bg, fg) = switch (device.protocol) {
                    CastProtocol.googleCast => (theme.colorScheme.primaryContainer, theme.colorScheme.onPrimaryContainer),
                    CastProtocol.dlna => (theme.colorScheme.tertiaryContainer, theme.colorScheme.onTertiaryContainer),
                    CastProtocol.airPlay => (theme.colorScheme.secondaryContainer, theme.colorScheme.onSecondaryContainer),
                    CastProtocol.dial => (theme.colorScheme.surfaceContainerHighest, theme.colorScheme.onSurfaceVariant),
                  };

                  return Card(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      dense: true,
                      leading: Icon(device.supportsOneTapCast ? IconsaxPlusLinear.mirroring_screen : IconsaxPlusLinear.monitor),
                      title: Text(device.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Wrap(
                        spacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _badge(context, device.protocolLabel, bg, fg),
                          Text(device.host, style: theme.textTheme.labelSmall?.copyWith(fontFamily: 'monospace')),
                        ],
                      ),
                      trailing: FilledButton.tonalIcon(
                        icon: Icon(device.supportsOneTapCast ? IconsaxPlusLinear.play : IconsaxPlusLinear.link, size: 16),
                        label: Text(device.supportsOneTapCast ? 'Cast' : 'Try'),
                        onPressed: (state.loading || (_resolvedUpstream ?? '').isEmpty)
                            ? null
                            : () => notifier.castToDevice(device, upstreamUrl: _resolvedUpstream!, title: title),
                      ),
                    ),
                  );
                }),
              if (state.error != null) ...[
                const SizedBox(height: 8),
                Card(
                  color: theme.colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(state.error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onErrorContainer)),
                  ),
                ),
              ],
              const SizedBox(height: 6),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                shape: const Border(),
                collapsedShape: const Border(),
                title: Text('Advanced', style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                children: [
                  Builder(
                    builder: (ctx) {
                      final branding = ref.watch(brandingProvider);
                      final isIos = !kIsWeb && Platform.isIOS;
                      final hostPreview = isIos
                          ? 'http://${branding.relayHostname}.local:<port>'
                          : 'http://${branding.relayHostname}.local';
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Local Relay Hostname'),
                        subtitle: Text(hostPreview),
                        trailing: const Icon(IconsaxPlusLinear.edit_2, size: 18),
                        onTap: () => showRelayHostnameDialog(
                          ctx,
                          branding.relayHostname,
                          ref.read(brandingProvider.notifier),
                        ),
                      );
                    },
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Relaxed Device Discovery'),
                    subtitle: const Text('Include generic UPnP root devices'),
                    value: state.settings.relaxedDiscovery,
                    onChanged: (v) => notifier.updateSettings((s) => s.copyWith(relaxedDiscovery: v)),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Tailscale Peer Casting'),
                    subtitle: const Text('Allow 100.64.0.0/10 Tailscale clients to connect'),
                    value: state.settings.tailscalePeerCasting,
                    onChanged: (v) => notifier.updateSettings((s) => s.copyWith(tailscalePeerCasting: v)),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('AirPlay 2 Discovery'),
                    value: state.settings.airPlayEnabled,
                    onChanged: (v) => notifier.updateSettings((s) => s.copyWith(airPlayEnabled: v)),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('DLNA Gapless Playback'),
                    value: state.settings.gaplessPlayback,
                    onChanged: (v) => notifier.updateSettings((s) => s.copyWith(gaplessPlayback: v)),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Auto-Retry with Transcode'),
                    value: state.settings.autoRetryTranscode,
                    onChanged: (v) => notifier.updateSettings((s) => s.copyWith(autoRetryTranscode: v)),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => showExtendedSourcesSheet(context),
                          icon: const Icon(IconsaxPlusLinear.radio, size: 16),
                          label: const Text('Radio / Magnet / RTMP'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: () => _showDiagnosticsDialog(notifier),
                        icon: const Icon(IconsaxPlusLinear.document_text, size: 16),
                        label: const Text('Diagnostics'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ),
              if (state.isRunning || (!kIsWeb && Platform.isAndroid)) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    if (state.isRunning)
                      OutlinedButton.icon(
                        onPressed: notifier.stopAll,
                        icon: Icon(IconsaxPlusLinear.stop_circle, size: 16, color: theme.colorScheme.error),
                        label: Text('Stop', style: TextStyle(color: theme.colorScheme.error)),
                      ),
                    if (state.isRunning && (!kIsWeb && Platform.isAndroid)) const SizedBox(width: 8),
                    if ((!kIsWeb && Platform.isAndroid))
                      Expanded(
                        child: Align(
                          alignment: state.isRunning ? Alignment.centerRight : Alignment.center,
                          child: TextButton.icon(
                            onPressed: notifier.openSystemCastSettings,
                            icon: Icon(IconsaxPlusLinear.screenmirroring, size: 16, color: theme.colorScheme.onSurfaceVariant),
                            label: Text(
                              'Android Screen Mirroring',
                              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
