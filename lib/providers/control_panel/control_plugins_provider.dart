import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/service_provider.dart';

class ControlPluginsState {
  const ControlPluginsState({
    this.loading = false,
    this.plugins = const [],
    this.error,
  });

  final bool loading;
  final List<PluginInfo> plugins;
  final String? error;

  ControlPluginsState copyWith({
    bool? loading,
    List<PluginInfo>? plugins,
    String? error,
    bool clearError = false,
  }) {
    return ControlPluginsState(
      loading: loading ?? this.loading,
      plugins: plugins ?? this.plugins,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

final controlPluginsProvider =
    StateNotifierProvider.autoDispose<ControlPluginsNotifier, ControlPluginsState>((ref) {
  return ControlPluginsNotifier(ref.read(jellyApiProvider));
});

class ControlPluginsNotifier extends StateNotifier<ControlPluginsState> {
  ControlPluginsNotifier(this._api) : super(const ControlPluginsState());

  final JellyService _api;

  Future<void> refresh() async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final resp = await _api.api.pluginsGet();
      if (!mounted) return;
      state = state.copyWith(
        loading: false,
        plugins: resp.body ?? const [],
      );
    } catch (e) {
      if (!mounted) return;
      state = state.copyWith(
        loading: false,
        error: 'Failed to load plugins: $e',
      );
    }
  }

  Future<bool> deletePlugin(String id) async {
    try {
      await _api.api.pluginsPluginIdDelete(pluginId: id);
      await refresh();
      return true;
    } catch (_) {
      return false;
    }
  }
}
