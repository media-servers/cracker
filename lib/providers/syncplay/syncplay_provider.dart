import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/models/syncplay/syncplay_models.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/jellyfin_websocket_provider.dart';
import 'package:fladder/providers/syncplay/handlers/syncplay_command_handler.dart';
import 'package:fladder/providers/syncplay/syncplay_log.dart' as sp_log;
import 'package:fladder/providers/syncplay/time_sync_service.dart';
import 'package:fladder/providers/video_player_provider.dart';

final syncPlayGroupsProvider = StateProvider<List<GroupInfoDto>>((ref) => const []);
final syncPlayLoadingProvider = StateProvider<bool>((ref) => false);
final syncPlayErrorProvider = StateProvider<String?>((ref) => null);
final syncPlayPingMsProvider = StateProvider<int>((ref) => 0);

final syncPlayProvider = StateNotifierProvider<SyncPlayNotifier, SyncPlayState>((ref) {
  return SyncPlayNotifier(ref);
});

/// Strictly aligned with Chudder's SyncPlay architecture: uses Chudder's exact
/// [SyncPlayState], [TimeSyncService], and [SyncPlayCommandHandler].
class SyncPlayNotifier extends StateNotifier<SyncPlayState> {
  SyncPlayNotifier(this.ref) : super(SyncPlayState()) {
    _timeSync = TimeSyncService(_api);
    _timeSync.needsFastSync = () => state.isInGroup && state.groupState == SyncPlayGroupState.playing;
    _timeSync.onMeasurement = () {
      if (!mounted) return;
      ref.read(syncPlayPingMsProvider.notifier).state = _timeSync.ping.inMilliseconds;
    };

    _commandHandler = SyncPlayCommandHandler(
      timeSync: () => _timeSync,
      onStateUpdate: (updater) {
        if (mounted) state = updater(state);
      },
      onGroupStopped: () {
        if (mounted) {
          state = state.copyWith(groupState: SyncPlayGroupState.idle, stateReason: 'Stopped');
        }
      },
    )
      ..onPlay = (() async => ref.read(videoPlayerProvider).play())
      ..onPause = (() async => ref.read(videoPlayerProvider).pause())
      ..onStop = (() async => ref.read(videoPlayerProvider).stop())
      ..onSeek = ((ticks) async => ref.read(videoPlayerProvider).seek(Duration(microseconds: ticks ~/ 10)))
      ..getPositionTicks = (() => ref.read(mediaPlaybackProvider).position.inMicroseconds * 10)
      ..isBuffering = (() => ref.read(mediaPlaybackProvider).buffering)
      ..isPlaying = (() => ref.read(mediaPlaybackProvider).playing);

    ref.listen<AsyncValue<JellyfinWebSocketEvent>>(jellyfinWebSocketProvider, (_, next) {
      next.whenData(_handleWebSocketEvent);
    });
  }

  final Ref ref;
  late final TimeSyncService _timeSync;
  late final SyncPlayCommandHandler _commandHandler;

  JellyfinOpenApi get _api => ref.read(jellyApiProvider).api;

  @override
  void dispose() {
    _commandHandler.dispose();
    _timeSync.dispose();
    super.dispose();
  }

  void _handleWebSocketEvent(JellyfinWebSocketEvent event) {
    if (event is JellyfinWebSocketReconnected) {
      state = state.copyWith(isConnected: true);
      if (state.isInGroup) {
        _timeSync.start();
        unawaited(refreshGroups());
      }
      return;
    }

    if (event is JellyfinSyncPlayGroupUpdate) {
      final type = event.data['Type']?.toString() ?? '';
      sp_log.log('SyncPlay group update: $type');
      switch (type) {
        case 'GroupJoined':
          state = state.copyWith(isConnected: true, isInGroup: true);
          _timeSync.start();
          unawaited(refreshGroups());
        case 'GroupLeft':
        case 'NotInGroup':
          _timeSync.stop();
          state = state.copyWith(
            isInGroup: false,
            groupId: null,
            groupName: null,
            groupState: SyncPlayGroupState.idle,
            participants: const [],
          );
          unawaited(refreshGroups());
        case 'UserJoined':
        case 'UserLeft':
          unawaited(refreshGroups());
        case 'StateUpdate':
          final payload = event.data['Data'];
          final nextRaw = payload is Map ? payload['State']?.toString() : null;
          final nextState = _parseGroupState(nextRaw);
          if (nextState != null) {
            state = state.copyWith(groupState: nextState);
          }
        case 'GroupDoesNotExist':
          _timeSync.stop();
          ref.read(syncPlayErrorProvider.notifier).state = 'The SyncPlay group no longer exists.';
          state = state.copyWith(
            isInGroup: false,
            groupId: null,
            groupName: null,
            groupState: SyncPlayGroupState.idle,
            participants: const [],
          );
        default:
      }
      return;
    }

    if (event is JellyfinSyncPlayCommand) {
      _commandHandler.handleCommand(event.data, state);
    }
  }

  SyncPlayGroupState? _parseGroupState(String? raw) {
    return switch (raw?.toLowerCase()) {
      'idle' => SyncPlayGroupState.idle,
      'waiting' => SyncPlayGroupState.waiting,
      'paused' => SyncPlayGroupState.paused,
      'playing' => SyncPlayGroupState.playing,
      _ => null,
    };
  }

  Future<void> refreshGroups() async {
    ref.read(syncPlayLoadingProvider.notifier).state = true;
    ref.read(syncPlayErrorProvider.notifier).state = null;
    try {
      final res = await _api.syncPlayListGet();
      if (res.isSuccessful) {
        final groups = res.body ?? const <GroupInfoDto>[];
        ref.read(syncPlayGroupsProvider.notifier).state = groups;
        final currentId = state.groupId;
        final updated = currentId == null ? null : groups.where((g) => g.groupId == currentId).firstOrNull;
        state = state.copyWith(
          isConnected: true,
          isInGroup: updated != null,
          groupId: updated?.groupId,
          groupName: updated?.groupName,
          groupState: _parseGroupState(updated?.state?.value) ?? state.groupState,
          participants: updated?.participants ?? (currentId == null ? const [] : state.participants),
        );
      } else {
        ref.read(syncPlayErrorProvider.notifier).state = 'Failed to load SyncPlay groups (${res.statusCode}).';
      }
    } catch (e) {
      ref.read(syncPlayErrorProvider.notifier).state = 'SyncPlay error: $e';
    } finally {
      ref.read(syncPlayLoadingProvider.notifier).state = false;
    }
  }

  Future<bool> createGroup(String groupName) async {
    ref.read(syncPlayLoadingProvider.notifier).state = true;
    ref.read(syncPlayErrorProvider.notifier).state = null;
    try {
      final res = await _api.syncPlayNewPost(body: NewGroupRequestDto(groupName: groupName.trim()));
      if (res.isSuccessful && res.body != null) {
        final dto = res.body!;
        state = state.copyWith(
          isConnected: true,
          isInGroup: true,
          groupId: dto.groupId,
          groupName: dto.groupName ?? groupName.trim(),
          groupState: _parseGroupState(dto.state?.value) ?? SyncPlayGroupState.idle,
          participants: dto.participants ?? const [],
        );
        _timeSync.start();
        await refreshGroups();
        return true;
      }
      ref.read(syncPlayErrorProvider.notifier).state = 'Failed to create group (${res.statusCode}).';
      return false;
    } catch (e) {
      ref.read(syncPlayErrorProvider.notifier).state = 'Failed to create group: $e';
      return false;
    } finally {
      ref.read(syncPlayLoadingProvider.notifier).state = false;
    }
  }

  Future<bool> joinGroup(GroupInfoDto group) async {
    final id = group.groupId;
    if (id == null) return false;
    ref.read(syncPlayLoadingProvider.notifier).state = true;
    ref.read(syncPlayErrorProvider.notifier).state = null;
    try {
      final res = await _api.syncPlayJoinPost(body: JoinGroupRequestDto(groupId: id));
      if (res.isSuccessful) {
        state = state.copyWith(
          isConnected: true,
          isInGroup: true,
          groupId: id,
          groupName: group.groupName ?? 'SyncPlay Group',
          groupState: _parseGroupState(group.state?.value) ?? SyncPlayGroupState.idle,
          participants: group.participants ?? const [],
        );
        _timeSync.start();
        await refreshGroups();
        return true;
      }
      ref.read(syncPlayErrorProvider.notifier).state = 'Failed to join group (${res.statusCode}).';
      return false;
    } catch (e) {
      ref.read(syncPlayErrorProvider.notifier).state = 'Failed to join group: $e';
      return false;
    } finally {
      ref.read(syncPlayLoadingProvider.notifier).state = false;
    }
  }

  Future<void> leaveGroup() async {
    ref.read(syncPlayLoadingProvider.notifier).state = true;
    ref.read(syncPlayErrorProvider.notifier).state = null;
    try {
      await _api.syncPlayLeavePost();
    } catch (_) {}
    _timeSync.stop();
    state = state.copyWith(
      isInGroup: false,
      groupId: null,
      groupName: null,
      groupState: SyncPlayGroupState.idle,
      participants: const [],
    );
    await refreshGroups();
  }

  Future<void> requestPlay() async => _api.syncPlayUnpausePost();
  Future<void> requestPause() async => _api.syncPlayPausePost();
  Future<void> requestStop() async => _api.syncPlayStopPost();
  Future<void> requestSeek(int positionTicks) async =>
      _api.syncPlaySeekPost(body: SeekRequestDto(positionTicks: positionTicks));
  Future<void> requestNextItem() async => _api.syncPlayNextItemPost(body: const NextItemRequestDto());
  Future<void> requestPreviousItem() async => _api.syncPlayPreviousItemPost(body: const PreviousItemRequestDto());
}
