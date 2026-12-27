import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/jellyfin_websocket_provider.dart';

class SyncPlayState {
  const SyncPlayState({
    this.loading = false,
    this.error,
    this.groups = const [],
    this.activeGroup,
    this.lastPingMs,
    this.lastCommand,
    this.groupState,
    this.isConnected = false,
  });

  final bool loading;
  final String? error;
  final List<GroupInfoDto> groups;
  final GroupInfoDto? activeGroup;
  final int? lastPingMs;
  final String? lastCommand;
  final String? groupState;
  final bool isConnected;

  bool get isInGroup => activeGroup != null;

  SyncPlayState copyWith({
    bool? loading,
    String? error,
    bool clearError = false,
    List<GroupInfoDto>? groups,
    GroupInfoDto? activeGroup,
    bool clearActiveGroup = false,
    int? lastPingMs,
    String? lastCommand,
    String? groupState,
    bool? isConnected,
  }) {
    return SyncPlayState(
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      groups: groups ?? this.groups,
      activeGroup: clearActiveGroup ? null : (activeGroup ?? this.activeGroup),
      lastPingMs: lastPingMs ?? this.lastPingMs,
      lastCommand: lastCommand ?? this.lastCommand,
      groupState: groupState ?? this.groupState,
      isConnected: isConnected ?? this.isConnected,
    );
  }
}

final syncPlayProvider = StateNotifierProvider<SyncPlayNotifier, SyncPlayState>((ref) {
  return SyncPlayNotifier(ref);
});

/// Real-time Jellyfin SyncPlay controller aligned with Chudder / Fladder PR #735.
/// Listens to Jellyfin WebSocket SyncPlayCommand & SyncPlayGroupUpdate events
/// and manages group membership, RTT pings, and playback sync commands.
class SyncPlayNotifier extends StateNotifier<SyncPlayState> {
  SyncPlayNotifier(this.ref) : super(const SyncPlayState()) {
    ref.listen<AsyncValue<JellyfinWebSocketEvent>>(jellyfinWebSocketProvider, (_, next) {
      next.whenData(_handleWebSocketEvent);
    });
  }

  final Ref ref;
  Timer? _pingTimer;
  String? _lastCommandId;

  JellyfinOpenApi get _api => ref.read(jellyApiProvider).api;

  @override
  void dispose() {
    _pingTimer?.cancel();
    super.dispose();
  }

  void _handleWebSocketEvent(JellyfinWebSocketEvent event) {
    if (event is JellyfinWebSocketReconnected) {
      state = state.copyWith(isConnected: true);
      if (state.isInGroup) {
        unawaited(refreshGroups());
        unawaited(ping());
      }
      return;
    }

    if (event is JellyfinSyncPlayGroupUpdate) {
      final type = event.data['Type']?.toString() ?? '';
      switch (type) {
        case 'GroupJoined':
          state = state.copyWith(
            isConnected: true,
            lastCommand: 'Joined SyncPlay group',
            clearError: true,
          );
          _startPingLoop();
          unawaited(refreshGroups());
        case 'GroupLeft':
        case 'NotInGroup':
          _stopPingLoop();
          state = state.copyWith(
            clearActiveGroup: true,
            groupState: 'Idle',
            lastCommand: type == 'GroupLeft' ? 'Left SyncPlay group' : 'Not in a SyncPlay group',
          );
          unawaited(refreshGroups());
        case 'UserJoined':
        case 'UserLeft':
          unawaited(refreshGroups());
        case 'StateUpdate':
          final payload = event.data['Data'];
          final nextState = payload is Map ? payload['State']?.toString() : null;
          state = state.copyWith(
            groupState: nextState ?? state.groupState,
            lastCommand: nextState != null ? 'Group state: $nextState' : state.lastCommand,
          );
        case 'PlayQueue':
          state = state.copyWith(lastCommand: 'Group play queue updated');
        case 'GroupDoesNotExist':
          _stopPingLoop();
          state = state.copyWith(
            clearActiveGroup: true,
            error: 'The SyncPlay group no longer exists.',
          );
        default:
      }
      return;
    }

    if (event is JellyfinSyncPlayCommand) {
      final cmd = event.data['Command']?.toString() ?? '';
      final when = event.data['When']?.toString() ?? '';
      final posTicks = event.data['PositionTicks'] as int?;
      final cmdId = '$cmd@$when@$posTicks';
      // Deduplicate identical commands sent over reconnects
      if (cmdId == _lastCommandId) return;
      _lastCommandId = cmdId;

      final label = switch (cmd) {
        'Unpause' => 'Synced: Play',
        'Pause' => 'Synced: Pause',
        'Stop' => 'Synced: Stop',
        'Seek' => 'Synced: Seek${posTicks != null ? ' (${(posTicks / 10000000).toStringAsFixed(0)}s)' : ''}',
        _ => 'Synced: $cmd',
      };
      state = state.copyWith(
        isConnected: true,
        lastCommand: label,
        clearError: true,
      );
    }
  }

  void _startPingLoop() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 25), (_) => ping());
  }

  void _stopPingLoop() {
    _pingTimer?.cancel();
    _pingTimer = null;
  }

  Future<void> refreshGroups() async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final res = await _api.syncPlayListGet();
      if (res.isSuccessful) {
        final groups = res.body ?? [];
        final currentId = state.activeGroup?.groupId;
        final updatedActive = currentId == null
            ? null
            : groups.where((g) => g.groupId == currentId).firstOrNull;
        state = state.copyWith(
          loading: false,
          groups: groups,
          activeGroup: updatedActive,
          groupState: updatedActive?.state?.value ?? state.groupState,
          clearActiveGroup: currentId != null && updatedActive == null,
        );
      } else {
        state = state.copyWith(
          loading: false,
          error: 'Could not load SyncPlay groups (${res.statusCode}).',
        );
      }
    } catch (e) {
      state = state.copyWith(loading: false, error: 'SyncPlay error: $e');
    }
  }

  Future<bool> createGroup(String name) async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final res = await _api.syncPlayNewPost(
        body: NewGroupRequestDto(groupName: name.trim()),
      );
      if (res.isSuccessful) {
        state = state.copyWith(
          loading: false,
          activeGroup: res.body,
          groupState: res.body?.state?.value,
          isConnected: true,
          lastCommand: 'Created group "${res.body?.groupName ?? name.trim()}"',
        );
        _startPingLoop();
        unawaited(ping());
        await refreshGroups();
        return true;
      }
      state = state.copyWith(
        loading: false,
        error: 'Failed to create group (${res.statusCode}).',
      );
      return false;
    } catch (e) {
      state = state.copyWith(loading: false, error: 'Failed to create group: $e');
      return false;
    }
  }

  Future<bool> joinGroup(GroupInfoDto group) async {
    final id = group.groupId;
    if (id == null) return false;
    state = state.copyWith(loading: true, clearError: true);
    try {
      final res = await _api.syncPlayJoinPost(
        body: JoinGroupRequestDto(groupId: id),
      );
      if (res.isSuccessful) {
        state = state.copyWith(
          loading: false,
          activeGroup: group,
          groupState: group.state?.value,
          isConnected: true,
          lastCommand: 'Joined "${group.groupName ?? id}"',
        );
        _startPingLoop();
        unawaited(ping());
        await refreshGroups();
        return true;
      }
      state = state.copyWith(
        loading: false,
        error: 'Failed to join group (${res.statusCode}).',
      );
      return false;
    } catch (e) {
      state = state.copyWith(loading: false, error: 'Failed to join group: $e');
      return false;
    }
  }

  Future<bool> leaveGroup() async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final res = await _api.syncPlayLeavePost();
      _stopPingLoop();
      state = state.copyWith(
        loading: false,
        clearActiveGroup: true,
        groupState: 'Idle',
        lastCommand: 'Left SyncPlay group',
      );
      await refreshGroups();
      return res.isSuccessful;
    } catch (e) {
      state = state.copyWith(loading: false, error: 'Failed to leave group: $e');
      return false;
    }
  }

  Future<void> ping() async {
    if (!state.isInGroup) return;
    final sw = Stopwatch()..start();
    try {
      final res = await _api.syncPlayPingPost(
        body: PingRequestDto(ping: state.lastPingMs ?? 0),
      );
      sw.stop();
      if (res.isSuccessful) {
        state = state.copyWith(lastPingMs: sw.elapsedMilliseconds, isConnected: true);
      }
    } catch (_) {}
  }

  Future<bool> pause() => _sendCommand('Paused group', () => _api.syncPlayPausePost());
  Future<bool> unpause() => _sendCommand('Resumed group', () => _api.syncPlayUnpausePost());
  Future<bool> stop() => _sendCommand('Stopped group', () => _api.syncPlayStopPost());

  Future<bool> seek(int positionTicks) => _sendCommand(
        'Seeked group',
        () => _api.syncPlaySeekPost(body: SeekRequestDto(positionTicks: positionTicks)),
      );

  Future<bool> nextItem() => _sendCommand(
        'Skipped to next item',
        () => _api.syncPlayNextItemPost(body: const NextItemRequestDto()),
      );

  Future<bool> previousItem() => _sendCommand(
        'Returned to previous item',
        () => _api.syncPlayPreviousItemPost(body: const PreviousItemRequestDto()),
      );

  Future<bool> reportReady({required int positionTicks, required bool isPlaying}) => _sendCommand(
        'Reported ready',
        () => _api.syncPlayReadyPost(
          body: ReadyRequestDto(
            when: DateTime.now().toUtc(),
            positionTicks: positionTicks,
            isPlaying: isPlaying,
          ),
        ),
      );

  Future<bool> reportBuffering({required int positionTicks, required bool isPlaying}) => _sendCommand(
        'Reported buffering',
        () => _api.syncPlayBufferingPost(
          body: BufferRequestDto(
            when: DateTime.now().toUtc(),
            positionTicks: positionTicks,
            isPlaying: isPlaying,
          ),
        ),
      );

  Future<bool> _sendCommand(String label, Future<dynamic> Function() action) async {
    try {
      final res = await action();
      final ok = (res?.isSuccessful ?? false) as bool;
      if (ok) {
        state = state.copyWith(lastCommand: label, clearError: true);
      } else {
        state = state.copyWith(error: '$label failed.');
      }
      return ok;
    } catch (e) {
      state = state.copyWith(error: '$label failed: $e');
      return false;
    }
  }
}
