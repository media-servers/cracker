import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.enums.swagger.dart' as enums;
import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/providers/api_provider.dart';

class AdminState {
  const AdminState({
    this.loading = false,
    this.error,
    this.systemInfo,
    this.sessions = const [],
    this.tasks = const [],
    this.users = const [],
    this.virtualFolders = const [],
    this.serverConfiguration,
    this.activityLog = const [],
    this.plugins = const [],
    this.repositories = const [],
    this.devices = const [],
    this.logFiles = const [],
  });

  final bool loading;
  final String? error;
  final SystemInfo? systemInfo;
  final List<SessionInfoDto> sessions;
  final List<TaskInfo> tasks;
  final List<UserDto> users;
  final List<VirtualFolderInfo> virtualFolders;
  final ServerConfiguration? serverConfiguration;
  final List<ActivityLogEntry> activityLog;
  final List<PluginInfo> plugins;
  final List<RepositoryInfo> repositories;
  final List<DeviceInfoDto> devices;
  final List<LogFile> logFiles;

  AdminState copyWith({
    bool? loading,
    String? error,
    bool clearError = false,
    SystemInfo? systemInfo,
    List<SessionInfoDto>? sessions,
    List<TaskInfo>? tasks,
    List<UserDto>? users,
    List<VirtualFolderInfo>? virtualFolders,
    ServerConfiguration? serverConfiguration,
    List<ActivityLogEntry>? activityLog,
    List<PluginInfo>? plugins,
    List<RepositoryInfo>? repositories,
    List<DeviceInfoDto>? devices,
    List<LogFile>? logFiles,
  }) {
    return AdminState(
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      systemInfo: systemInfo ?? this.systemInfo,
      sessions: sessions ?? this.sessions,
      tasks: tasks ?? this.tasks,
      users: users ?? this.users,
      virtualFolders: virtualFolders ?? this.virtualFolders,
      serverConfiguration: serverConfiguration ?? this.serverConfiguration,
      activityLog: activityLog ?? this.activityLog,
      plugins: plugins ?? this.plugins,
      repositories: repositories ?? this.repositories,
      devices: devices ?? this.devices,
      logFiles: logFiles ?? this.logFiles,
    );
  }
}

final adminProvider = StateNotifierProvider<AdminNotifier, AdminState>((ref) {
  return AdminNotifier(ref);
});

class AdminNotifier extends StateNotifier<AdminState> {
  AdminNotifier(this.ref) : super(const AdminState());

  final Ref ref;

  JellyfinOpenApi get _api => ref.read(jellyApiProvider).api;

  Future<void> refreshOverview() async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final results = await Future.wait([
        _api.systemInfoGet(),
        _api.sessionsGet(),
        _api.scheduledTasksGet(),
      ]);
      final infoRes = results[0];
      final sessionsRes = results[1];
      final tasksRes = results[2];

      state = state.copyWith(
        loading: false,
        systemInfo: infoRes.isSuccessful ? infoRes.body as SystemInfo? : state.systemInfo,
        sessions: sessionsRes.isSuccessful ? (sessionsRes.body as List<SessionInfoDto>? ?? []) : state.sessions,
        tasks: tasksRes.isSuccessful ? (tasksRes.body as List<TaskInfo>? ?? []) : state.tasks,
      );
    } catch (e) {
      state = state.copyWith(loading: false, error: 'Failed to load admin overview: $e');
    }
  }

  Future<void> refreshUsers() async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final results = await Future.wait([
        _api.usersGet(),
        _api.libraryVirtualFoldersGet(),
      ]);
      final usersRes = results[0];
      final foldersRes = results[1];
      state = state.copyWith(
        loading: false,
        users: usersRes.isSuccessful ? (usersRes.body as List<UserDto>? ?? []) : state.users,
        virtualFolders:
            foldersRes.isSuccessful ? (foldersRes.body as List<VirtualFolderInfo>? ?? []) : state.virtualFolders,
      );
    } catch (e) {
      state = state.copyWith(loading: false, error: 'Failed to load users: $e');
    }
  }

  Future<void> refreshSettings() async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final results = await Future.wait([
        _api.libraryVirtualFoldersGet(),
        _api.systemConfigurationGet(),
        _api.systemActivityLogEntriesGet(limit: 40),
        _api.pluginsGet(),
        _api.repositoriesGet(),
        _api.devicesGet(),
        _api.systemLogsGet(),
      ]);
      final foldersRes = results[0];
      final configRes = results[1];
      final activityRes = results[2];
      final pluginsRes = results[3];
      final reposRes = results[4];
      final devicesRes = results[5];
      final logsRes = results[6];
      final activityBody = activityRes.isSuccessful ? activityRes.body as ActivityLogEntryQueryResult? : null;
      final devicesBody = devicesRes.isSuccessful ? devicesRes.body as DeviceInfoDtoQueryResult? : null;

      state = state.copyWith(
        loading: false,
        virtualFolders:
            foldersRes.isSuccessful ? (foldersRes.body as List<VirtualFolderInfo>? ?? []) : state.virtualFolders,
        serverConfiguration:
            configRes.isSuccessful ? configRes.body as ServerConfiguration? : state.serverConfiguration,
        activityLog: activityBody?.items ?? state.activityLog,
        plugins: pluginsRes.isSuccessful ? (pluginsRes.body as List<PluginInfo>? ?? []) : state.plugins,
        repositories: reposRes.isSuccessful ? (reposRes.body as List<RepositoryInfo>? ?? []) : state.repositories,
        devices: devicesBody?.items ?? state.devices,
        logFiles: logsRes.isSuccessful ? (logsRes.body as List<LogFile>? ?? []) : state.logFiles,
      );
    } catch (e) {
      state = state.copyWith(loading: false, error: 'Failed to load server settings: $e');
    }
  }

  Future<bool> stopSession(String sessionId) async {
    try {
      final res = await _api.sessionsSessionIdPlayingCommandPost(
        sessionId: sessionId,
        command: enums.SessionsSessionIdPlayingCommandPostCommand.stop,
      );
      await refreshOverview();
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> sendSessionMessage(String sessionId, {required String header, required String text}) async {
    try {
      final res = await _api.sessionsSessionIdMessagePost(
        sessionId: sessionId,
        body: MessageCommand(
          header: header.trim().isEmpty ? 'Cracker Admin' : header.trim(),
          text: text.trim(),
          timeoutMs: 8000,
        ),
      );
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> runTask(String taskId) async {
    try {
      final res = await _api.scheduledTasksRunningTaskIdPost(taskId: taskId);
      await refreshOverview();
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> stopTask(String taskId) async {
    try {
      final res = await _api.scheduledTasksRunningTaskIdDelete(taskId: taskId);
      await refreshOverview();
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> scanAllLibraries() async {
    try {
      final res = await _api.libraryRefreshPost();
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> refreshLibrary(String itemId) async {
    try {
      final res = await _api.itemsItemIdRefreshPost(
        itemId: itemId,
        metadataRefreshMode: enums.ItemsItemIdRefreshPostMetadataRefreshMode.$default,
        imageRefreshMode: enums.ItemsItemIdRefreshPostImageRefreshMode.$default,
      );
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> restartServer() async {
    try {
      final res = await _api.systemRestartPost();
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> shutdownServer() async {
    try {
      final res = await _api.systemShutdownPost();
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> createUser({required String name, String? password}) async {
    try {
      final res = await _api.usersNewPost(
        body: CreateUserByName(
          name: name.trim(),
          password: password?.isEmpty == true ? null : password,
        ),
      );
      if (res.isSuccessful) {
        await refreshUsers();
      }
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> deleteUser(String userId) async {
    try {
      final res = await _api.usersUserIdDelete(userId: userId);
      if (res.isSuccessful) {
        await refreshUsers();
      }
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> updateUserPolicy(String userId, UserPolicy policy) async {
    try {
      final res = await _api.usersUserIdPolicyPost(userId: userId, body: policy);
      if (res.isSuccessful) {
        await refreshUsers();
      }
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> updateServerConfiguration(ServerConfiguration config) async {
    try {
      final res = await _api.systemConfigurationPost(body: config);
      if (res.isSuccessful) {
        state = state.copyWith(serverConfiguration: config);
      }
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> enablePlugin(String pluginId, String version) async {
    try {
      final res = await _api.pluginsPluginIdVersionEnablePost(pluginId: pluginId, version: version);
      if (res.isSuccessful) await refreshSettings();
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> disablePlugin(String pluginId, String version) async {
    try {
      final res = await _api.pluginsPluginIdVersionDisablePost(pluginId: pluginId, version: version);
      if (res.isSuccessful) await refreshSettings();
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<bool> deletePlugin(String pluginId) async {
    try {
      final res = await _api.pluginsPluginIdDelete(pluginId: pluginId);
      if (res.isSuccessful) await refreshSettings();
      return res.isSuccessful;
    } catch (_) {
      return false;
    }
  }

  Future<String?> fetchLogFile(String name) async {
    try {
      final res = await _api.systemLogsLogGet(name: name);
      if (res.isSuccessful) return res.body;
    } catch (_) {}
    return null;
  }
}
