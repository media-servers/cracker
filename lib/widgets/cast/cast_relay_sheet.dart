import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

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
    backgroundColor: Colors.transparent,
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

class _CastRelaySheetState extends ConsumerState<CastRelaySheet> with WidgetsBindingObserver {
  final _urlCtrl = TextEditingController();
  final _hostCtrl = TextEditingController();
  bool _batteryBannerDismissed = false;
  double? _pendingSeek;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final resolved = _resolveMediaUrl();
    if (resolved != null && resolved.isNotEmpty) {
      _urlCtrl.text = resolved;
    }
    Future.microtask(() async {
      final notifier = ref.read(castRelayProvider.notifier);
      notifier.checkBatteryOptimization();
      notifier.scanReceivers();
      if (_urlCtrl.text.trim().isNotEmpty) {
        await notifier.startRelay(
          upstreamUrl: _urlCtrl.text.trim(),
          title: widget.item?.name,
          rendererHost: _hostCtrl.text.trim(),
        );
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(castRelayProvider.notifier).checkBatteryOptimization();
    }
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
    WidgetsBinding.instance.removeObserver(this);
    _urlCtrl.dispose();
    _hostCtrl.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final url = await ref.read(castRelayProvider.notifier).startRelay(
          upstreamUrl: _urlCtrl.text,
          title: widget.item?.name,
          rendererHost: _hostCtrl.text,
        );
    if (url != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cast relay ready on LAN.')),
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

  void _openBlackoutScreen() {
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black,
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (dialogCtx, _, _) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.of(dialogCtx).pop(),
          child: const Material(
            color: Colors.black,
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Tap anywhere to wake remote',
                  style: TextStyle(color: Color(0xFF262626), fontSize: 13),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  String _formatDuration(double seconds) {
    final total = seconds.isFinite && seconds > 0 ? seconds.round() : 0;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
  }

  Widget _badge(BuildContext context, String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w600,
              fontSize: 10,
            ),
      ),
    );
  }

  Widget _buildBatteryBanner(BuildContext context, CastRelayNotifier notifier) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Row(
          children: [
            Icon(IconsaxPlusLinear.battery_charging, size: 18, color: theme.colorScheme.onSecondaryContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Allow Background Activity so Android keeps the relay alive when your screen locks.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSecondaryContainer),
              ),
            ),
            TextButton(
              onPressed: notifier.requestBatteryOptimizationExemption,
              child: const Text('Allow'),
            ),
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

  Widget _buildDarkRemote(BuildContext context, CastRelayState state, CastRelayNotifier notifier, String title) {
    final isPlaying = state.castPlayerState == 'PLAYING' || state.castPlayerState == 'BUFFERING';
    final targetName = state.castingToBrowser
        ? 'Laptop / Web Browser'
        : (state.selectedReceiver?.name ?? 'Cast Receiver');
    final duration = state.browserDurationSec;
    final position = (_pendingSeek ?? state.browserPositionSec).clamp(0.0, duration > 0 ? duration : 1.0);
    final canSeek = state.castingToBrowser && duration > 0;
    final canVolume = state.castingToBrowser || state.selectedReceiver?.kind == CastReceiverKind.googleCast;

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF000000),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom + MediaQuery.paddingOf(context).bottom + 20,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF333333),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              if (Platform.isAndroid && !state.ignoringBatteryOptimizations && !_batteryBannerDismissed)
                _buildBatteryBanner(context, notifier),
              Row(
                children: [
                  Icon(
                    state.castingToBrowser ? IconsaxPlusLinear.global : IconsaxPlusLinear.mirroring_screen,
                    color: Colors.white70,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                        Text(
                          'Connected to $targetName',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFF141414),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: const Color(0xFF2B2B2B)),
                    ),
                    child: Text(
                      state.castPlayerState ?? 'PLAYING',
                      style: const TextStyle(color: Color(0xFF4ADE80), fontSize: 11, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFF0D0D0D),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF1F1F1F)),
                ),
                child: const Row(
                  children: [
                    Icon(IconsaxPlusLinear.shield_tick, color: Color(0xFF4ADE80), size: 16),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Background relay active — safe to lock phone',
                        style: TextStyle(color: Color(0xFFB3B3B3), fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              if (canSeek) ...[
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: Colors.white,
                    inactiveTrackColor: const Color(0xFF2A2A2A),
                    thumbColor: Colors.white,
                    overlayColor: Colors.white24,
                  ),
                  child: Slider(
                    value: position,
                    min: 0,
                    max: duration,
                    onChanged: (v) => setState(() => _pendingSeek = v),
                    onChangeEnd: (v) {
                      setState(() => _pendingSeek = null);
                      notifier.castSeek(v);
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_formatDuration(position), style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 11)),
                      Text(_formatDuration(duration), style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 11)),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (state.castingToBrowser)
                    IconButton(
                      tooltip: 'Back 15s',
                      iconSize: 28,
                      color: Colors.white70,
                      onPressed: () => notifier.castSeek(state.browserPositionSec - 15),
                      icon: const Icon(Icons.replay_10),
                    ),
                  const SizedBox(width: 12),
                  Material(
                    color: const Color(0xFF1A1A1A),
                    shape: const CircleBorder(side: BorderSide(color: Color(0xFF333333))),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: isPlaying ? notifier.castPause : notifier.castPlay,
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Icon(
                          isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: 36,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (state.castingToBrowser)
                    IconButton(
                      tooltip: 'Forward 15s',
                      iconSize: 28,
                      color: Colors.white70,
                      onPressed: () => notifier.castSeek(state.browserPositionSec + 15),
                      icon: const Icon(Icons.forward_10),
                    ),
                ],
              ),
              if (canVolume) ...[
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Icon(Icons.volume_down_rounded, color: Color(0xFF9CA3AF), size: 20),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: const Color(0xFFD1D5DB),
                          inactiveTrackColor: const Color(0xFF262626),
                          thumbColor: Colors.white,
                        ),
                        child: Slider(
                          value: state.browserVolume,
                          min: 0,
                          max: 1,
                          onChanged: notifier.castSetVolume,
                        ),
                      ),
                    ),
                    const Icon(Icons.volume_up_rounded, color: Color(0xFF9CA3AF), size: 20),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Color(0xFF2F2F2F)),
                  backgroundColor: const Color(0xFF0A0A0A),
                ),
                onPressed: _openBlackoutScreen,
                icon: const Icon(Icons.brightness_2_outlined, size: 18),
                label: const Text('Dim / Blackout Screen'),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Color(0xFF2A2A2A)),
                      ),
                      onPressed: notifier.castStop,
                      icon: const Icon(IconsaxPlusLinear.stop, size: 18),
                      label: const Text('Stop'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFF87171),
                        side: const BorderSide(color: Color(0xFF451A1A)),
                      ),
                      onPressed: notifier.castDisconnect,
                      icon: const Icon(IconsaxPlusLinear.close_circle, size: 18),
                      label: const Text('Disconnect'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(castRelayProvider);
    final notifier = ref.read(castRelayProvider.notifier);
    final theme = Theme.of(context);
    final title = widget.item?.name ?? 'Cracker Stream';

    if (state.casting) {
      return _buildDarkRemote(context, state, notifier, title);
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
              if (Platform.isAndroid && !state.ignoringBatteryOptimizations && !_batteryBannerDismissed)
                _buildBatteryBanner(context, notifier),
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
                    label: Text(state.isRunning ? 'Relay Ready' : 'Idle'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // Cast to Laptop / Web Browser card (zero third-party apps)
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
                            state.browserConnected
                                ? Colors.green.withAlpha(45)
                                : theme.colorScheme.surfaceContainerHighest,
                            state.browserConnected ? Colors.green : theme.colorScheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (state.browserUrl != null && state.browserCode != null) ...[
                        Row(
                          children: [
                            Expanded(
                              child: SelectableText(
                                state.browserUrl!,
                                style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Copy browser URL',
                              icon: const Icon(IconsaxPlusLinear.copy, size: 18),
                              onPressed: () => _copy(state.browserUrl!, 'Browser URL'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                'Code: ${state.browserCode!}',
                                style: theme.textTheme.labelLarge?.copyWith(
                                  fontFamily: 'monospace',
                                  fontWeight: FontWeight.w700,
                                  color: theme.colorScheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            TextButton.icon(
                              onPressed: () => _copy(state.browserCode!, '6-digit code'),
                              icon: const Icon(IconsaxPlusLinear.copy, size: 16),
                              label: const Text('Copy code'),
                            ),
                          ],
                        ),
                      ] else ...[
                        Text(
                          'Open a zero-install dark web player on any laptop or TV browser on the same Wi-Fi.',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 8),
                        FilledButton.tonalIcon(
                          onPressed: state.loading
                              ? null
                              : () => notifier.startBrowserCast(
                                    upstreamUrl: _urlCtrl.text,
                                    title: title,
                                  ),
                          icon: const Icon(IconsaxPlusLinear.play_circle, size: 18),
                          label: const Text('Generate Browser Link'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      state.scanning
                          ? 'Scanning Wi-Fi...'
                          : 'Nearby Receivers (${state.receivers.length})',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  if (state.scanning)
                    const Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  IconButton(
                    tooltip: 'Refresh',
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
                        ? 'Scanning Wi-Fi for Google Cast, Fire TV & DLNA...'
                        : 'No receivers found on this Wi-Fi — tap Refresh or use the browser link above.',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                )
              else
                ...state.receivers.map((receiver) {
                  final selected = state.selectedReceiver?.id == receiver.id;
                  final (badgeLabel, modeHint, badgeBg, badgeFg) = switch (receiver.kind) {
                    CastReceiverKind.googleCast => (
                        'Google Cast',
                        'One-Tap',
                        theme.colorScheme.primaryContainer,
                        theme.colorScheme.onPrimaryContainer,
                      ),
                    CastReceiverKind.dlna => (
                        'DLNA / Fire TV',
                        'One-Tap',
                        theme.colorScheme.tertiaryContainer,
                        theme.colorScheme.onTertiaryContainer,
                      ),
                    CastReceiverKind.dial => (
                        'Mirror Only',
                        'paused on lock',
                        theme.colorScheme.surfaceContainerHighest,
                        theme.colorScheme.onSurfaceVariant,
                      ),
                  };

                  return Card(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      dense: true,
                      leading: Icon(
                        receiver.supportsOneTapCast ? IconsaxPlusLinear.mirroring_screen : IconsaxPlusLinear.monitor,
                        color: selected ? theme.colorScheme.primary : null,
                      ),
                      title: Text(receiver.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 2),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _badge(context, badgeLabel, badgeBg, badgeFg),
                              Text(
                                modeHint,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              Text(
                                receiver.host,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontFamily: 'monospace',
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      trailing: FilledButton.tonalIcon(
                        icon: Icon(
                          receiver.supportsOneTapCast ? IconsaxPlusLinear.play : IconsaxPlusLinear.link,
                          size: 16,
                        ),
                        label: Text(receiver.supportsOneTapCast ? 'Cast' : 'Try'),
                        onPressed: state.loading
                            ? null
                            : () async {
                                _hostCtrl.text = receiver.host;
                                await notifier.castToReceiver(
                                  receiver,
                                  upstreamUrl: _urlCtrl.text,
                                  title: title,
                                );
                              },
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
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(IconsaxPlusLinear.warning_2, size: 18, color: theme.colorScheme.onErrorContainer),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            state.error!,
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onErrorContainer),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(top: 6, bottom: 8),
                shape: const Border(),
                collapsedShape: const Border(),
                title: Text(
                  'Advanced',
                  style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                children: [
                  Text(
                    'Direct LAN relay from this phone (works while Tailscale VPN stays connected for upstream media).',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 10),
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
                  const SizedBox(height: 10),
                  if (state.isRunning && state.relayUrl != null) ...[
                    Card(
                      color: theme.colorScheme.surfaceContainerHighest,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Direct LAN Stream URL (${state.contentType})', style: theme.textTheme.labelMedium),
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
                    const SizedBox(height: 10),
                  ],
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.tonalIcon(
                      onPressed: state.loading ? null : _start,
                      icon: state.loading
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(IconsaxPlusLinear.play_circle),
                      label: Text(state.isRunning ? 'Update Relay' : 'Start Relay Server'),
                    ),
                  ),
                ],
              ),
              if (state.isRunning || Platform.isAndroid) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    if (state.isRunning)
                      OutlinedButton.icon(
                        onPressed: notifier.stopRelay,
                        icon: Icon(IconsaxPlusLinear.stop_circle, size: 16, color: theme.colorScheme.error),
                        label: Text('Stop', style: TextStyle(color: theme.colorScheme.error)),
                      ),
                    if (state.isRunning && Platform.isAndroid) const SizedBox(width: 8),
                    if (Platform.isAndroid)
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
