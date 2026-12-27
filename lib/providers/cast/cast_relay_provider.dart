import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/wrappers/players/local_media_proxy.dart';

class CastRelayState {
  const CastRelayState({
    this.isRunning = false,
    this.loading = false,
    this.relayUrl,
    this.subtitleVttUrl,
    this.upstreamUrl,
    this.error,
    this.contentType = 'video/mp4',
  });

  final bool isRunning;
  final bool loading;
  final String? relayUrl;
  final String? subtitleVttUrl;
  final String? upstreamUrl;
  final String? error;
  final String contentType;

  CastRelayState copyWith({
    bool? isRunning,
    bool? loading,
    String? relayUrl,
    String? subtitleVttUrl,
    String? upstreamUrl,
    String? error,
    bool clearError = false,
    bool clearUrls = false,
    String? contentType,
  }) {
    return CastRelayState(
      isRunning: isRunning ?? this.isRunning,
      loading: loading ?? this.loading,
      relayUrl: clearUrls ? null : (relayUrl ?? this.relayUrl),
      subtitleVttUrl: clearUrls ? null : (subtitleVttUrl ?? this.subtitleVttUrl),
      upstreamUrl: clearUrls ? null : (upstreamUrl ?? this.upstreamUrl),
      error: clearError ? null : (error ?? this.error),
      contentType: contentType ?? this.contentType,
    );
  }
}

final castRelayProvider = StateNotifierProvider<CastRelayNotifier, CastRelayState>((ref) {
  return CastRelayNotifier();
});

/// Serves media fetched over Tailscale/HTTPS from this device's LAN IP via
/// Chudder's [LocalMediaProxy], so Google Cast / DLNA receivers that are not
/// on the tailnet can stream directly from the phone with range-seek support.
class CastRelayNotifier extends StateNotifier<CastRelayState> {
  CastRelayNotifier() : super(const CastRelayState());

  final LocalMediaProxy _proxy = LocalMediaProxy();

  @override
  void dispose() {
    _proxy.stop();
    super.dispose();
  }

  Future<String?> startRelay({
    required String upstreamUrl,
    String? subtitleUpstreamUrl,
    String? rendererHost,
    int? rendererPort,
  }) async {
    final trimmed = upstreamUrl.trim();
    if (trimmed.isEmpty) {
      state = state.copyWith(error: 'Please enter a valid stream URL.');
      return null;
    }
    state = state.copyWith(loading: true, clearError: true);
    _proxy.subtitleUpstreamUrl =
        subtitleUpstreamUrl?.trim().isNotEmpty == true ? subtitleUpstreamUrl!.trim() : null;
    try {
      final url = await _proxy.start(
        trimmed,
        rendererHost: rendererHost?.trim().isNotEmpty == true ? rendererHost!.trim() : null,
        rendererPort: rendererPort,
      );
      if (url == null) {
        state = state.copyWith(
          loading: false,
          error: 'No LAN IP address found. Connect to Wi-Fi on the same network as your Cast receiver.',
        );
        return null;
      }
      final vttUrl = _proxy.subtitleUpstreamUrl != null ? _proxy.vttUrlFor(Uri.parse(url)) : null;
      state = state.copyWith(
        isRunning: true,
        loading: false,
        relayUrl: url,
        subtitleVttUrl: vttUrl,
        upstreamUrl: trimmed,
        contentType: _proxy.contentType,
      );
      return url;
    } catch (e) {
      state = state.copyWith(
        loading: false,
        error: 'Failed to start Cast relay server: $e',
      );
      return null;
    }
  }

  Future<void> stopRelay() async {
    await _proxy.stop();
    state = const CastRelayState();
  }
}
