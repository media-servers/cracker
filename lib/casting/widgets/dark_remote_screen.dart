import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fladder/casting/cast_engine_provider.dart';
import 'package:fladder/casting/models/cast_models.dart';

class DarkRemoteView extends StatefulWidget {
  const DarkRemoteView({
    super.key,
    required this.state,
    required this.notifier,
    required this.title,
    this.batteryBanner,
  });

  final CastEngineState state;
  final CastEngineNotifier notifier;
  final String title;
  final Widget? batteryBanner;

  @override
  State<DarkRemoteView> createState() => _DarkRemoteViewState();
}

class _DarkRemoteViewState extends State<DarkRemoteView> {
  double? _pendingSeek;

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

  void _openQueueSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0A0A0A),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final q = widget.state.queue;
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Cast Queue', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
                ),
                if (q.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 24),
                    child: Text('Queue is empty', style: TextStyle(color: Colors.white54)),
                  )
                else
                  Flexible(
                    child: ReorderableListView.builder(
                      shrinkWrap: true,
                      itemCount: q.length,
                      onReorderItem: (o, n) {
                        widget.notifier.reorderQueue(o, o < n ? n + 1 : n);
                        setSheetState(() {});
                      },
                      itemBuilder: (_, i) {
                        final item = q[i];
                        final active = i == widget.state.currentQueueIndex;
                        return ListTile(
                          key: ValueKey('${item.id}_$i'),
                          leading: Icon(
                            active ? Icons.play_arrow_rounded : Icons.drag_handle,
                            color: active ? const Color(0xFF4ADE80) : Colors.white54,
                          ),
                          title: Text(item.title, style: const TextStyle(color: Colors.white), maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: IconButton(
                            icon: const Icon(Icons.close, color: Colors.white54, size: 18),
                            onPressed: () {
                              widget.notifier.removeFromQueue(i);
                              setSheetState(() {});
                            },
                          ),
                          onTap: () {
                            Navigator.pop(ctx);
                            widget.notifier.playQueueIndex(i);
                          },
                        );
                      },
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openTrackPicker() {
    final item = widget.state.currentItem;
    final subs = item?.subtitles ?? const <CastTrackOption>[];
    final audios = item?.audioTracks ?? const <CastTrackOption>[];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0A0A0A),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Subtitles & Audio', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              if (subs.isEmpty && audios.isEmpty)
                const Text(
                  'Subtitles & audio tracks are controlled by your Jellyfin stream or browser player.',
                  style: TextStyle(color: Colors.white60, fontSize: 13),
                ),
              if (subs.isNotEmpty) ...[
                const Text('Subtitles', style: TextStyle(color: Colors.white70, fontSize: 12)),
                ListTile(
                  title: const Text('Off', style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(ctx);
                    widget.notifier.selectSubtitleTrack(null);
                  },
                ),
                ...subs.map((s) => ListTile(
                      title: Text(s.label, style: const TextStyle(color: Colors.white)),
                      trailing: item?.selectedSubtitleIndex == s.index ? const Icon(Icons.check, color: Color(0xFF4ADE80)) : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        widget.notifier.selectSubtitleTrack(s);
                      },
                    )),
              ],
              if (audios.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text('Audio Tracks', style: TextStyle(color: Colors.white70, fontSize: 12)),
                ...audios.map((a) => ListTile(
                      title: Text(a.label, style: const TextStyle(color: Colors.white)),
                      trailing: item?.selectedAudioIndex == a.index ? const Icon(Icons.check, color: Color(0xFF4ADE80)) : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        widget.notifier.selectAudioTrack(a);
                      },
                    )),
              ],
            ],
          ),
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
    final state = widget.state;
    final notifier = widget.notifier;
    final isPlaying = state.playerState == 'PLAYING' || state.playerState == 'BUFFERING';
    final targetName = state.castingToBrowser
        ? 'Laptop / Web Browser'
        : (state.selectedDevice?.name ?? 'Cast Receiver');
    final duration = state.durationSec;
    final position = (_pendingSeek ?? state.positionSec).clamp(0.0, duration > 0 ? duration : 1.0);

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
                  decoration: BoxDecoration(color: const Color(0xFF333333), borderRadius: BorderRadius.circular(2)),
                ),
              ),
              if ((!kIsWeb && Platform.isAndroid) && widget.batteryBanner != null) widget.batteryBanner!,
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
                        Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
                        Text('Connected to $targetName', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 12)),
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
                      state.playerState ?? 'PLAYING',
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
              const SizedBox(height: 14),
              if (duration > 0) ...[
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
                      notifier.seek(v);
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _formatDuration(position),
                        style: const TextStyle(
                          color: Color(0xFF9CA3AF),
                          fontSize: 11,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      Text(
                        _formatDuration(duration),
                        style: const TextStyle(
                          color: Color(0xFF9CA3AF),
                          fontSize: 11,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Back 10s',
                    iconSize: 30,
                    color: Colors.white70,
                    onPressed: () => notifier.skipBy(-10),
                    icon: const Icon(Icons.replay_10_rounded),
                  ),
                  const SizedBox(width: 16),
                  Material(
                    color: const Color(0xFF1A1A1A),
                    shape: const CircleBorder(side: BorderSide(color: Color(0xFF333333))),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: isPlaying ? notifier.pause : notifier.play,
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Icon(isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 36),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  IconButton(
                    tooltip: 'Forward 30s',
                    iconSize: 30,
                    color: Colors.white70,
                    onPressed: () => notifier.skipBy(30),
                    icon: const Icon(Icons.forward_30_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  IconButton(
                    tooltip: state.muted ? 'Unmute' : 'Mute',
                    icon: Icon(state.muted ? Icons.volume_off_rounded : Icons.volume_down_rounded, color: const Color(0xFF9CA3AF), size: 20),
                    onPressed: notifier.toggleMute,
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: const Color(0xFFD1D5DB),
                        inactiveTrackColor: const Color(0xFF262626),
                        thumbColor: Colors.white,
                      ),
                      child: Slider(
                        value: state.muted ? 0 : state.volume,
                        min: 0,
                        max: 1,
                        onChanged: notifier.setVolume,
                      ),
                    ),
                  ),
                  const Icon(Icons.volume_up_rounded, color: Color(0xFF9CA3AF), size: 20),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilterChip(
                    label: const Text('Loop'),
                    selected: state.settings.loopQueue,
                    onSelected: (v) => notifier.updateSettings((s) => s.copyWith(loopQueue: v)),
                  ),
                  FilterChip(
                    label: const Text('Auto-Play'),
                    selected: state.settings.autoPlayNext,
                    onSelected: (v) => notifier.updateSettings((s) => s.copyWith(autoPlayNext: v)),
                  ),
                  ActionChip(
                    avatar: const Icon(IconsaxPlusLinear.subtitle, size: 16),
                    label: const Text('Tracks'),
                    onPressed: _openTrackPicker,
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.queue_music_rounded, size: 16),
                    label: Text('Queue (${state.queue.length})'),
                    onPressed: _openQueueSheet,
                  ),
                ],
              ),
              const SizedBox(height: 12),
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
                      onPressed: notifier.stopAll,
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
                      onPressed: notifier.disconnect,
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
}
