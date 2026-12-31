import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/casting/models/cast_models.dart';
import 'package:fladder/casting/protocols/airplay_client.dart';
import 'package:fladder/casting/protocols/dlna_av_transport.dart';
import 'package:fladder/providers/branding_provider.dart';
import 'package:fladder/providers/cast/cast_v2_client.dart';
import 'package:fladder/providers/syncplay/syncplay_provider.dart';
import 'package:fladder/wrappers/players/local_media_proxy.dart';

class CastEngineState {
  const CastEngineState({
    this.isRunning = false,
    this.loading = false,
    this.casting = false,
    this.scanning = false,
    this.relayUrl,
    this.subtitleVttUrl,
    this.upstreamUrl,
    this.browserUrl,
    this.browserCode,
    this.mdnsUrl,
    this.browserConnected = false,
    this.castingToBrowser = false,
    this.positionSec = 0,
    this.durationSec = 0,
    this.volume = 1.0,
    this.muted = false,
    this.buffering = false,
    this.ignoringBatteryOptimizations = true,
    this.error,
    this.contentType = 'video/mp4',
    this.boundIp,
    this.boundPort,
    this.devices = const [],
    this.selectedDevice,
    this.playerState,
    this.settings = const CastSettings(),
    this.queue = const [],
    this.currentQueueIndex = 0,
    this.radioFavorites = const [
      RadioStation(name: 'SomaFM Groove Salad', streamUrl: 'https://ice1.somafm.com/groovesalad-128-mp3', genre: 'Ambient'),
      RadioStation(name: 'Radio Paradise Main', streamUrl: 'https://stream.radioparadise.com/aac-320', genre: 'Eclectic'),
    ],
    this.torrentState = const TorrentStreamState(),
    this.rtmpIngestUrl,
    this.diagnosticsSummary,
  });

  final bool isRunning;
  final bool loading;
  final bool casting;
  final bool scanning;
  final String? relayUrl;
  final String? subtitleVttUrl;
  final String? upstreamUrl;
  final String? browserUrl;
  final String? browserCode;
  final String? mdnsUrl;
  final bool browserConnected;
  final bool castingToBrowser;
  final double positionSec;
  final double durationSec;
  final double volume;
  final bool muted;
  final bool buffering;
  final bool ignoringBatteryOptimizations;
  final String? error;
  final String contentType;
  final String? boundIp;
  final int? boundPort;
  final List<CastDevice> devices;
  final CastDevice? selectedDevice;
  final String? playerState;
  final CastSettings settings;
  final List<CastQueueItem> queue;
  final int currentQueueIndex;
  final List<RadioStation> radioFavorites;
  final TorrentStreamState torrentState;
  final String? rtmpIngestUrl;
  final String? diagnosticsSummary;

  CastQueueItem? get currentItem =>
      (currentQueueIndex >= 0 && currentQueueIndex < queue.length) ? queue[currentQueueIndex] : null;

  CastEngineState copyWith({
    bool? isRunning,
    bool? loading,
    bool? casting,
    bool? scanning,
    String? relayUrl,
    String? subtitleVttUrl,
    String? upstreamUrl,
    String? browserUrl,
    String? browserCode,
    String? mdnsUrl,
    bool? browserConnected,
    bool? castingToBrowser,
    double? positionSec,
    double? durationSec,
    double? volume,
    bool? muted,
    bool? buffering,
    bool? ignoringBatteryOptimizations,
    String? error,
    bool clearError = false,
    bool clearUrls = false,
    String? contentType,
    String? boundIp,
    int? boundPort,
    List<CastDevice>? devices,
    CastDevice? selectedDevice,
    bool clearSelected = false,
    String? playerState,
    bool clearCastState = false,
    CastSettings? settings,
    List<CastQueueItem>? queue,
    int? currentQueueIndex,
    List<RadioStation>? radioFavorites,
    TorrentStreamState? torrentState,
    String? rtmpIngestUrl,
    String? diagnosticsSummary,
  }) {
    return CastEngineState(
      isRunning: isRunning ?? this.isRunning,
      loading: loading ?? this.loading,
      casting: casting ?? this.casting,
      scanning: scanning ?? this.scanning,
      relayUrl: clearUrls ? null : (relayUrl ?? this.relayUrl),
      subtitleVttUrl: clearUrls ? null : (subtitleVttUrl ?? this.subtitleVttUrl),
      upstreamUrl: clearUrls ? null : (upstreamUrl ?? this.upstreamUrl),
      browserUrl: clearUrls ? null : (browserUrl ?? this.browserUrl),
      browserCode: clearUrls ? null : (browserCode ?? this.browserCode),
      mdnsUrl: clearUrls ? null : (mdnsUrl ?? this.mdnsUrl),
      browserConnected: browserConnected ?? this.browserConnected,
      castingToBrowser: castingToBrowser ?? this.castingToBrowser,
      positionSec: positionSec ?? this.positionSec,
      durationSec: durationSec ?? this.durationSec,
      volume: volume ?? this.volume,
      muted: muted ?? this.muted,
      buffering: buffering ?? this.buffering,
      ignoringBatteryOptimizations: ignoringBatteryOptimizations ?? this.ignoringBatteryOptimizations,
      error: clearError ? null : (error ?? this.error),
      contentType: contentType ?? this.contentType,
      boundIp: clearUrls ? null : (boundIp ?? this.boundIp),
      boundPort: clearUrls ? null : (boundPort ?? this.boundPort),
      devices: devices ?? this.devices,
      selectedDevice: clearSelected ? null : (selectedDevice ?? this.selectedDevice),
      playerState: clearCastState ? null : (playerState ?? this.playerState),
      settings: settings ?? this.settings,
      queue: queue ?? this.queue,
      currentQueueIndex: currentQueueIndex ?? this.currentQueueIndex,
      radioFavorites: radioFavorites ?? this.radioFavorites,
      torrentState: torrentState ?? this.torrentState,
      rtmpIngestUrl: rtmpIngestUrl ?? this.rtmpIngestUrl,
      diagnosticsSummary: diagnosticsSummary ?? this.diagnosticsSummary,
    );
  }
}

final castEngineProvider = StateNotifierProvider<CastEngineNotifier, CastEngineState>((ref) {
  return CastEngineNotifier(ref);
});

class CastEngineNotifier extends StateNotifier<CastEngineState> {
  CastEngineNotifier(this.ref) : super(const CastEngineState()) {
    _castClient.onPlayerStateChanged = (ps) {
      if (mounted) state = state.copyWith(playerState: ps);
    };
    _castClient.onPositionUpdated = (pos, dur) {
      if (!mounted) return;
      final resolvedDur = dur > 0 ? dur : (_fallbackDurationSec > 0 ? _fallbackDurationSec : state.durationSec);
      state = state.copyWith(
        positionSec: pos >= 0 ? pos : state.positionSec,
        durationSec: resolvedDur,
      );
    };
    _castClient.onDisconnected = () {
      _stopPositionPolling();
      if (mounted) {
        state = state.copyWith(casting: false, clearCastState: true);
        unawaited(_stopForegroundService());
      }
    };

    if (!(!kIsWeb && Platform.isAndroid) && !(!kIsWeb && Platform.isIOS)) {
      _desktopFallbackProxy.onBrowserConnectedChanged = _handleBrowserConnected;
      _desktopFallbackProxy.onBrowserState = _handleBrowserStateMap;
    } else {
      _channel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'onCastNotificationAction':
            final action = call.arguments as String?;
            if (action == 'play') await play();
            if (action == 'pause') await pause();
            if (action == 'stop') await stopAll();
            break;
          case 'onBrowserConnectedChanged':
            _handleBrowserConnected(call.arguments == true);
            break;
          case 'onBrowserState':
            final raw = call.arguments as String?;
            if (raw != null) {
              try {
                final map = jsonDecode(raw);
                if (map is Map<String, dynamic>) _handleBrowserStateMap(map);
              } catch (_) {}
            }
            break;
          case 'onSyncAction':
            final raw = call.arguments as String?;
            if (raw != null) {
              try {
                final map = jsonDecode(raw);
                if (map is Map<String, dynamic>) {
                  final type = map['type']?.toString();
                  final posSec = (map['positionSec'] as num?)?.toDouble() ?? state.positionSec;
                  if (ref.read(syncPlayProvider).isInGroup) {
                    final sp = ref.read(syncPlayProvider.notifier);
                    if (type == 'play') {
                      unawaited(sp.requestPlay());
                    } else if (type == 'pause') {
                      unawaited(sp.requestPause());
                    } else if (type == 'seek') {
                      unawaited(sp.requestSeek((posSec * 10000000).round()));
                    }
                  }
                }
              } catch (_) {}
            }
            break;
        }
      });
      if ((!kIsWeb && Platform.isAndroid)) {
        unawaited(checkBatteryOptimization());
      }
    }
  }

  final Ref ref;

  Future<void> _pushSyncState({required bool playing, required double positionSec}) async {
    if ((!(!kIsWeb && Platform.isAndroid) && !(!kIsWeb && Platform.isIOS)) || !state.isRunning) return;
    try {
      await _channel.invokeMethod('updateSyncState', {
        'playing': playing,
        'positionSec': positionSec,
      });
    } catch (_) {}
  }

  Future<void> syncFromGroup({required String command, double? positionSec}) async {
    if (!state.casting && !state.browserConnected && !state.isRunning) return;
    final targetPos = positionSec ?? state.positionSec;
    switch (command) {
      case 'play':
        if (state.playerState != 'PLAYING') {
          await play();
        }
        if (positionSec != null && (state.positionSec - positionSec).abs() > 2.5) {
          await seek(positionSec);
        }
        await _pushSyncState(playing: true, positionSec: targetPos);
        break;
      case 'pause':
        if (state.playerState != 'PAUSED') {
          await pause();
        }
        if (positionSec != null && (state.positionSec - positionSec).abs() > 2.5) {
          await seek(positionSec);
        }
        await _pushSyncState(playing: false, positionSec: targetPos);
        break;
      case 'seek':
        if (positionSec != null && (state.positionSec - positionSec).abs() > 2.5) {
          await seek(positionSec);
        }
        await _pushSyncState(playing: state.playerState == 'PLAYING', positionSec: targetPos);
        break;
      case 'stop':
        await pause();
        await _pushSyncState(playing: false, positionSec: 0);
        break;
    }
  }

  static const MethodChannel _channel = MethodChannel('com.cheesy.cracker/cast_discovery');
  static const List<String> ssdpTargets = [
    'urn:dial-multiscreen-org:service:dial:1',
    'urn:dial-multiscreen-org:device:dial:1',
    'urn:schemas-upnp-org:device:MediaRenderer:1',
    'ssdp:all',
  ];

  final CastV2Client _castClient = CastV2Client();
  final DlnaAvTransportClient _dlnaClient = DlnaAvTransportClient();
  final AirPlayClient _airPlayClient = AirPlayClient();
  final LocalMediaProxy _desktopFallbackProxy = LocalMediaProxy();

  String _activeTitle = 'Cracker Cast';
  double _fallbackDurationSec = 0;
  bool? _lastBrowserPlaying;
  Timer? _torrentTimer;
  Timer? _pollTimer;

  void setFallbackDuration(double seconds) {
    if (seconds > 0) {
      _fallbackDurationSec = seconds;
      if (mounted && state.durationSec <= 0) {
        state = state.copyWith(durationSec: seconds);
      }
    }
  }

  void _startPositionPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) async {
      if (!mounted || !state.casting || state.castingToBrowser) return;
      try {
        if (_dlnaClient.isConnected) {
          final info = await _dlnaClient.getPositionInfo();
          if (info != null && mounted) {
            final dur = info.durationSec > 0
                ? info.durationSec
                : (_fallbackDurationSec > 0 ? _fallbackDurationSec : state.durationSec);
            state = state.copyWith(
              positionSec: info.positionSec,
              durationSec: dur,
            );
          }
        } else if (_castClient.isConnected) {
          await _castClient.getStatus();
        } else if (_airPlayClient.isConnected) {
          final scrub = await _airPlayClient.getScrub();
          if (scrub != null && mounted) {
            final dur = scrub.durationSec > 0
                ? scrub.durationSec
                : (_fallbackDurationSec > 0 ? _fallbackDurationSec : state.durationSec);
            state = state.copyWith(
              positionSec: scrub.positionSec,
              durationSec: dur,
            );
          }
        }
      } catch (_) {}
    });
  }

  void _stopPositionPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _handleBrowserConnected(bool connected) {
    if (!mounted) return;
    if (connected) {
      state = state.copyWith(
        browserConnected: true,
        casting: true,
        castingToBrowser: true,
        playerState: 'PLAYING',
        clearError: true,
      );
      unawaited(_startForegroundService(title: _activeTitle, isPlaying: true));
    } else {
      final wasBrowser = state.castingToBrowser;
      state = state.copyWith(
        browserConnected: false,
        castingToBrowser: false,
        casting: wasBrowser ? false : state.casting,
        clearCastState: wasBrowser,
        buffering: false,
      );
      if (wasBrowser && !state.casting) {
        unawaited(_stopForegroundService());
      }
    }
  }

  void _handleBrowserStateMap(Map<String, dynamic> payload) {
    if (!mounted) return;
    final isPlaying = payload['isPlaying'] == true;
    final buffering = payload['buffering'] == true;
    final pos = (payload['position'] as num?)?.toDouble() ?? state.positionSec;
    final reportedDur = (payload['duration'] as num?)?.toDouble() ?? 0.0;
    final dur = _fallbackDurationSec > 0
        ? _fallbackDurationSec
        : (reportedDur > state.durationSec ? reportedDur : state.durationSec);
    final vol = (payload['volume'] as num?)?.toDouble() ?? state.volume;
    final muted = payload['muted'] == true;
    final nextState = buffering ? 'BUFFERING' : (isPlaying ? 'PLAYING' : 'PAUSED');
    final changed = _lastBrowserPlaying != isPlaying;
    _lastBrowserPlaying = isPlaying;

    state = state.copyWith(
      positionSec: pos,
      durationSec: dur,
      volume: vol.clamp(0.0, 1.0),
      muted: muted,
      buffering: buffering,
      playerState: state.castingToBrowser ? nextState : state.playerState,
    );
    if (state.castingToBrowser && changed) {
      unawaited(_updateForegroundService(isPlaying: isPlaying));
    }
    if (dur > 0 && pos >= dur - 0.5 && !isPlaying && state.settings.autoPlayNext) {
      unawaited(_advanceQueueOnEnded());
    }
  }

  /// Parses an SSDP response into a [CastDevice]. When [relaxed] is false,
  /// only standard MediaRenderer / DIAL / Fire TV responses are accepted.
  static CastDevice? parseSsdpResponse(
    String text, {
    String? remoteAddress,
    bool relaxed = false,
  }) {
    String? header(String name) {
      final match = RegExp('^$name:\\s*(.+)\$', multiLine: true, caseSensitive: false).firstMatch(text);
      return match?.group(1)?.trim();
    }

    final loc = header('LOCATION');
    final srv = header('SERVER') ?? '';
    final st = header('ST') ?? header('NT') ?? '';
    final usn = header('USN') ?? '';

    final uri = loc != null ? Uri.tryParse(loc) : null;
    final host = (uri != null && uri.host.isNotEmpty) ? uri.host : (remoteAddress ?? '');
    if (host.isEmpty) return null;

    final combined = '$st $usn $srv'.toLowerCase();
    if (combined.contains('internetgatewaydevice') ||
        combined.contains('wandevice') ||
        combined.contains('wanconnectiondevice') ||
        combined.contains('wanipconnection') ||
        combined.contains('wanpppconnection') ||
        combined.contains('layer3forwarding')) {
      return null;
    }

    final isDial = combined.contains('dial-multiscreen-org') ||
        combined.contains('dial:1') ||
        combined.contains('fire') ||
        combined.contains('amazon') ||
        combined.contains('aft');

    final isMediaRenderer = combined.contains('mediarenderer') ||
        combined.contains('avtransport') ||
        combined.contains('renderingcontrol') ||
        (relaxed && combined.contains('upnp:rootdevice'));

    if (!isDial && !isMediaRenderer) {
      if (!relaxed || loc == null || loc.isEmpty) return null;
    }

    final port = (uri != null && uri.hasPort) ? uri.port : (isDial ? 8008 : 80);
    final serverToken = srv.isNotEmpty ? srv.split(' ').first : '';
    final defaultName = isDial
        ? (combined.contains('amazon') || combined.contains('fire') || combined.contains('aft')
            ? 'Amazon Fire TV ($host)'
            : 'DIAL Device ($host)')
        : '${serverToken.isNotEmpty ? serverToken : 'DLNA Renderer'} ($host)';

    return CastDevice(
      name: defaultName,
      host: host,
      port: port,
      model: isDial ? 'DIAL / Fire TV' : 'DLNA / UPnP',
      manufacturer: (combined.contains('amazon') || combined.contains('fire') || combined.contains('aft'))
          ? 'Amazon'
          : null,
      protocol: isDial ? CastProtocol.dial : CastProtocol.dlna,
      locationUrl: loc,
      searchTarget: st.isNotEmpty ? st : null,
    );
  }

  void updateSettings(CastSettings Function(CastSettings current) update) {
    state = state.copyWith(settings: update(state.settings));
  }

  Future<bool> checkBatteryOptimization() async {
    if (!(!kIsWeb && Platform.isAndroid)) return true;
    try {
      final res = await _channel.invokeMethod<bool>('isIgnoringBatteryOptimizations');
      final ok = res ?? true;
      if (mounted) state = state.copyWith(ignoringBatteryOptimizations: ok);
      return ok;
    } catch (_) {
      return true;
    }
  }

  Future<void> requestBatteryOptimizationExemption() async {
    if (!(!kIsWeb && Platform.isAndroid)) return;
    try {
      await _channel.invokeMethod<bool>('requestIgnoreBatteryOptimizations');
    } catch (e) {
      debugPrint('[Go2Tv] requestIgnoreBatteryOptimizations failed: $e');
    }
  }

  Future<bool> openSystemCastSettings() async {
    if (!(!kIsWeb && Platform.isAndroid)) return false;
    try {
      return (await _channel.invokeMethod<bool>('openCastSettings')) == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> scanDevices({Duration timeout = const Duration(seconds: 5)}) async {
    if (state.scanning) {
      debugPrint('[Go2Tv] scanDevices() skipped: discovery already in flight');
      return;
    }
    state = state.copyWith(scanning: true);
    final found = <String, CastDevice>{};
    final enrichedUrls = <String>{};

    void publish() {
      if (!mounted) return;
      final list = found.values.toList()
        ..sort((a, b) => a.protocol == b.protocol
            ? a.name.compareTo(b.name)
            : a.protocol.index.compareTo(b.protocol.index));
      state = state.copyWith(devices: list);
    }

    if ((!kIsWeb && Platform.isAndroid) || (!kIsWeb && Platform.isIOS)) {
      final timeoutMs = timeout.inMilliseconds;
      final ssdpFuture = (!kIsWeb && Platform.isAndroid)
          ? _channel.invokeListMethod<dynamic>('scanSsdpOnWifi', {
              'targets': ssdpTargets,
              'timeoutMs': timeoutMs,
            }).then((items) {
        if (items == null) return;
        for (final item in items) {
          if (item is! Map) continue;
          final raw = item['raw'] as String? ?? '';
          final remoteIp = item['remoteAddress'] as String? ?? '';
          if (raw.isEmpty) continue;
          final dev = parseSsdpResponse(
            raw,
            remoteAddress: remoteIp,
            relaxed: state.settings.relaxedDiscovery,
          );
          if (dev == null) continue;
          found[dev.id] = dev;
          publish();
          final loc = dev.locationUrl;
          if (loc != null && loc.isNotEmpty && enrichedUrls.add(loc)) {
            unawaited(_enrichFromLocationXml(dev, (updated) {
              found.remove(dev.id);
              found[updated.id] = updated;
              publish();
            }));
          }
        }
      }).catchError((Object e) {
        debugPrint('[Go2Tv] SSDP scan error: $e');
      })
          : Future<void>.value();

      final castFuture = _channel.invokeListMethod<dynamic>('scanNsdOnWifi', {
        'timeoutMs': timeoutMs,
        'serviceType': '_googlecast._tcp.',
      }).then((items) {
        if (items == null) return;
        for (final item in items) {
          if (item is! Map) continue;
          final host = (item['host'] as String?)?.trim() ?? '';
          if (host.isEmpty) continue;
          final port = (item['port'] as num?)?.toInt() ?? 8009;
          final name = (item['name'] as String?)?.trim();
          final model = (item['model'] as String?)?.trim();
          final dev = CastDevice(
            name: (name != null && name.isNotEmpty) ? name : 'Google Cast ($host)',
            host: host,
            port: port,
            model: model,
            protocol: CastProtocol.googleCast,
          );
          found[dev.id] = dev;
          publish();
        }
      }).catchError((Object e) {
        debugPrint('[Go2Tv] NSD Chromecast scan error: $e');
      });

      final airPlayFuture = state.settings.airPlayEnabled
          ? _channel.invokeListMethod<dynamic>('scanNsdOnWifi', {
              'timeoutMs': timeoutMs,
              'serviceType': '_airplay._tcp.',
            }).then((items) {
              if (items == null) return;
              for (final item in items) {
                if (item is! Map) continue;
                final host = (item['host'] as String?)?.trim() ?? '';
                if (host.isEmpty) continue;
                final port = (item['port'] as num?)?.toInt() ?? 7000;
                final name = (item['name'] as String?)?.trim();
                final model = (item['model'] as String?)?.trim();
                final dev = CastDevice(
                  name: (name != null && name.isNotEmpty) ? name : 'AirPlay ($host)',
                  host: host,
                  port: port,
                  model: model,
                  protocol: CastProtocol.airPlay,
                  requiresPairing: !_airPlayClient.hasCredentials(host),
                );
                found[dev.id] = dev;
                publish();
              }
            }).catchError((Object e) {
              debugPrint('[Go2Tv] NSD AirPlay scan error: $e');
            })
          : Future<void>.value();

      await Future.wait([ssdpFuture, castFuture, airPlayFuture]);
    }
    if (mounted) state = state.copyWith(scanning: false);
  }

  Future<void> _enrichFromLocationXml(
    CastDevice device,
    void Function(CastDevice updated) onUpdated,
  ) async {
    final loc = device.locationUrl;
    if (loc == null || loc.isEmpty) return;
    final uri = Uri.tryParse(loc);
    if (uri == null) return;

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final req = await client.getUrl(uri);
      final resp = await req.close().timeout(const Duration(seconds: 2));
      if (resp.statusCode != HttpStatus.ok) return;
      final xml = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 2));
      String? tag(String name) =>
          RegExp('<(?:[\\w-]+:)?$name[^>]*>([^<]+)</(?:[\\w-]+:)?$name>', caseSensitive: false)
              .firstMatch(xml)
              ?.group(1)
              ?.trim();

      final friendlyName = tag('friendlyName');
      final manufacturer = tag('manufacturer');
      final modelName = tag('modelName');
      final hasAvTransport = xml.toLowerCase().contains('avtransport:1');

      onUpdated(device.copyWith(
        name: (friendlyName != null && friendlyName.isNotEmpty) ? friendlyName : device.name,
        manufacturer: (manufacturer != null && manufacturer.isNotEmpty) ? manufacturer : device.manufacturer,
        model: (modelName != null && modelName.isNotEmpty) ? modelName : device.model,
        protocol: hasAvTransport ? CastProtocol.dlna : device.protocol,
      ));
    } catch (_) {
    } finally {
      client.close(force: true);
    }
  }

  Future<String?> startServer({
    required String upstreamUrl,
    String? title,
    String? subtitleUpstreamUrl,
    String? artUpstreamUrl,
    CastTranscodeMode? overrideMode,
  }) async {
    final trimmed = upstreamUrl.trim();
    if (trimmed.isEmpty) {
      state = state.copyWith(error: 'No stream URL available for casting.');
      return null;
    }
    if (title != null && title.trim().isNotEmpty) {
      _activeTitle = title.trim();
    }
    final mode = overrideMode ?? state.settings.transcodeMode;
    final currentItem = state.currentItem;
    final selectedAudio = currentItem?.audioTracks
        .where((t) => t.index == currentItem.selectedAudioIndex)
        .firstOrNull ??
        currentItem?.audioTracks.firstOrNull;
    final audioPos = (currentItem != null && selectedAudio != null)
        ? currentItem.audioTracks.indexWhere((t) => t.index == selectedAudio.index)
        : 0;
    final audioCodec = _inferAudioCodec(selectedAudio);
    final selectedSub = (currentItem?.selectedSubtitleIndex != null && currentItem!.selectedSubtitleIndex! >= 0)
        ? currentItem.subtitles.where((s) => s.index == currentItem.selectedSubtitleIndex).firstOrNull
        : null;
    final subIndex = selectedSub?.index ?? currentItem?.selectedSubtitleIndex ?? -1;
    final subIsExternal = selectedSub?.isExternal ?? false;
    final subCodec = selectedSub?.codec?.trim().toLowerCase() ?? '';
    final subPos = (currentItem != null && selectedSub != null && !subIsExternal)
        ? currentItem.subtitles.where((s) => !s.isExternal).toList().indexWhere((s) => s.index == selectedSub.index)
        : 0;
    final isBitmapSub = _isBitmapSubtitle(selectedSub);
    final burnInSub = isBitmapSub || state.settings.burnInSubtitles;
    final effectiveUpstream = _buildMuxedRelayUrl(
      _applyTranscodeMode(trimmed, mode),
      audioTrack: selectedAudio,
      audioIndex: currentItem?.selectedAudioIndex,
      subtitleIndex: (!kIsWeb && Platform.isAndroid) ? null : currentItem?.selectedSubtitleIndex,
    );
    final hasBurnedSub = kIsWeb || !Platform.isAndroid
        ? (currentItem?.selectedSubtitleIndex != null && currentItem!.selectedSubtitleIndex! >= 0)
        : false;
    final effectiveSubUrl = hasBurnedSub ? null : (selectedSub?.url ?? subtitleUpstreamUrl);

    state = state.copyWith(loading: true, clearError: true);

    try {
      if ((!kIsWeb && Platform.isAndroid) || (!kIsWeb && Platform.isIOS)) {
        final branding = ref.read(brandingProvider);
        final totalDur = _fallbackDurationSec > 0 ? _fallbackDurationSec : state.durationSec;
        final res = await _channel.invokeMapMethod<String, dynamic>('startGo2TvServer', {
          'upstreamUrl': effectiveUpstream,
          'title': _activeTitle,
          'subtitleUpstreamUrl': effectiveSubUrl,
          'artUpstreamUrl': artUpstreamUrl,
          'allowTailscalePeers': state.settings.tailscalePeerCasting,
          'mdnsHostname': branding.relayHostname,
          'customLogoPath': branding.customLogoPath,
          'audioCodec': audioCodec,
          'audioStreamPos': audioPos < 0 ? 0 : audioPos,
          'startSec': state.positionSec,
          'totalDurationSec': totalDur,
          'subtitleIndex': subIndex,
          'subtitleStreamPos': subPos < 0 ? 0 : subPos,
          'subtitleIsExternal': subIsExternal,
          'subtitleCodec': subCodec,
          'burnInSubtitles': burnInSub,
        });
        if (res == null) {
          state = state.copyWith(loading: false, error: 'Failed to start native Go2Tv HTTP server.');
          return null;
        }
        final mediaUrl = res['mediaUrl'] as String?;
        final vttUrl = res['vttUrl'] as String?;
        final browserUrl = res['browserUrl'] as String?;
        final browserCode = res['browserCode'] as String?;
        final mdnsUrl = res['mdnsUrl'] as String?;
        final contentType = (res['contentType'] as String?) ?? 'video/mp4';
        final boundIp = res['boundIp'] as String?;
        final boundPort = (res['boundPort'] as num?)?.toInt();

        state = state.copyWith(
          isRunning: true,
          loading: false,
          relayUrl: mediaUrl,
          subtitleVttUrl: vttUrl,
          upstreamUrl: trimmed,
          browserUrl: browserUrl,
          browserCode: browserCode,
          mdnsUrl: mdnsUrl,
          contentType: contentType,
          boundIp: boundIp,
          boundPort: boundPort,
        );
        if (state.casting) {
          unawaited(_startForegroundService(title: _activeTitle, isPlaying: state.playerState != 'PAUSED'));
        }
        return mediaUrl;
      }

      // Non-Android fallback (unit tests / desktop)
      _desktopFallbackProxy.setBrowserTitle(_activeTitle);
      _desktopFallbackProxy.subtitleUpstreamUrl = subtitleUpstreamUrl;
      _desktopFallbackProxy.artUpstreamUrl = artUpstreamUrl;
      final url = await _desktopFallbackProxy.start(effectiveUpstream);
      if (url == null) {
        state = state.copyWith(loading: false, error: 'No LAN IP address found.');
        return null;
      }
      final uri = Uri.parse(url);
      state = state.copyWith(
        isRunning: true,
        loading: false,
        relayUrl: url,
        subtitleVttUrl: subtitleUpstreamUrl != null ? _desktopFallbackProxy.vttUrlFor(uri) : null,
        upstreamUrl: trimmed,
        browserUrl: _desktopFallbackProxy.browserUrl,
        browserCode: _desktopFallbackProxy.browserCode,
        contentType: _desktopFallbackProxy.contentType,
        boundIp: uri.host,
        boundPort: uri.port,
      );
      return url;
    } on PlatformException catch (e) {
      if (!state.casting) unawaited(_stopForegroundService());
      state = state.copyWith(loading: false, error: e.message ?? 'Native Cast server error.');
      return null;
    } catch (e) {
      if (!state.casting) unawaited(_stopForegroundService());
      state = state.copyWith(loading: false, error: 'Cast server failed: $e');
      return null;
    }
  }

  Future<bool> castToDevice(
    CastDevice device, {
    required String upstreamUrl,
    String title = 'Cracker Stream',
    String? subtitleUpstreamUrl,
    String? artUpstreamUrl,
    double resumePositionSec = 0,
  }) async {
    _activeTitle = title.trim().isNotEmpty ? title.trim() : 'Cracker Cast';
    if (state.queue.isEmpty) {
      state = state.copyWith(
        queue: [
          CastQueueItem(
            id: upstreamUrl,
            title: _activeTitle,
            upstreamUrl: upstreamUrl,
            subtitleUrl: subtitleUpstreamUrl,
            artUrl: artUpstreamUrl,
            resumePositionSec: resumePositionSec,
          ),
        ],
        currentQueueIndex: 0,
      );
    }

    state = state.copyWith(
      selectedDevice: device,
      castingToBrowser: false,
      loading: true,
      clearError: true,
    );

    final ok = await _castOnce(
      device,
      upstreamUrl: upstreamUrl,
      title: _activeTitle,
      subtitleUpstreamUrl: subtitleUpstreamUrl,
      artUpstreamUrl: artUpstreamUrl,
      resumePositionSec: resumePositionSec,
      overrideMode: null,
    );
    if (ok) return true;

    // Auto-retry once with H.264/HLS transcode if enabled
    if (state.settings.autoRetryTranscode &&
        state.settings.transcodeMode != CastTranscodeMode.transcodeH264 &&
        device.supportsOneTapCast) {
      debugPrint('[Go2Tv] Direct play failed on ${device.name}; auto-retrying with transcode...');
      return _castOnce(
        device,
        upstreamUrl: upstreamUrl,
        title: _activeTitle,
        subtitleUpstreamUrl: subtitleUpstreamUrl,
        artUpstreamUrl: artUpstreamUrl,
        resumePositionSec: resumePositionSec,
        overrideMode: CastTranscodeMode.transcodeH264,
      );
    }
    return false;
  }

  Future<bool> _castOnce(
    CastDevice device, {
    required String upstreamUrl,
    required String title,
    String? subtitleUpstreamUrl,
    String? artUpstreamUrl,
    double resumePositionSec = 0,
    CastTranscodeMode? overrideMode,
  }) async {
    final relayUrl = await startServer(
      upstreamUrl: upstreamUrl,
      title: title,
      subtitleUpstreamUrl: subtitleUpstreamUrl,
      artUpstreamUrl: artUpstreamUrl,
      overrideMode: overrideMode,
    );
    if (relayUrl == null) return false;

    if (device.protocol == CastProtocol.googleCast) {
      _dlnaClient.disconnect();
      _airPlayClient.disconnect();
      try {
        await _castClient.connect(device.host, port: device.port);
        await _castClient.loadMedia(
          mediaUrl: relayUrl,
          contentType: state.contentType,
          title: title,
          subtitleVttUrl: state.subtitleVttUrl,
        );
        if (resumePositionSec > 1) {
          await _castClient.seek(resumePositionSec);
        }
        state = state.copyWith(
          loading: false,
          casting: true,
          castingToBrowser: false,
          playerState: 'PLAYING',
          positionSec: resumePositionSec,
          durationSec: _fallbackDurationSec > 0 ? _fallbackDurationSec : state.durationSec,
        );
        _startPositionPolling();
        unawaited(_startForegroundService(title: title, isPlaying: true));
        return true;
      } catch (e) {
        state = state.copyWith(loading: false, casting: false, error: 'Google Cast error (${device.name}): $e');
        return false;
      }
    }

    if (device.protocol == CastProtocol.airPlay) {
      await _castClient.disconnect();
      _dlnaClient.disconnect();
      try {
        await _airPlayClient.playUrl(
          host: device.host,
          port: device.port,
          mediaUrl: relayUrl,
          startPosition: resumePositionSec,
        );
        state = state.copyWith(
          loading: false,
          casting: true,
          castingToBrowser: false,
          playerState: 'PLAYING',
          positionSec: resumePositionSec,
          durationSec: _fallbackDurationSec > 0 ? _fallbackDurationSec : state.durationSec,
        );
        _startPositionPolling();
        unawaited(_startForegroundService(title: title, isPlaying: true));
        return true;
      } catch (e) {
        state = state.copyWith(loading: false, casting: false, error: 'AirPlay 2 error (${device.name}): $e');
        return false;
      }
    }

    final loc = device.locationUrl;
    if (loc != null && loc.isNotEmpty) {
      try {
        final services = await _dlnaClient.resolveServices(loc);
        final ctrl = services.avTransportUrl;
        if (ctrl != null) {
          await _castClient.disconnect();
          _airPlayClient.disconnect();
          await _dlnaClient.loadAndPlay(
            controlUrl: ctrl,
            renderingControlUrl: services.renderingControlUrl,
            mediaUrl: relayUrl,
            title: title,
            contentType: state.contentType,
          );
          if (resumePositionSec > 1) {
            await _dlnaClient.seek(resumePositionSec);
          }
          if (state.settings.gaplessPlayback && state.currentQueueIndex + 1 < state.queue.length) {
            final nextItem = state.queue[state.currentQueueIndex + 1];
            unawaited(_dlnaClient.setNextUri(
              mediaUrl: nextItem.upstreamUrl,
              title: nextItem.title,
              contentType: state.contentType,
            ));
          }
          state = state.copyWith(
            loading: false,
            casting: true,
            castingToBrowser: false,
            playerState: 'PLAYING',
            positionSec: resumePositionSec,
            durationSec: _fallbackDurationSec > 0 ? _fallbackDurationSec : state.durationSec,
          );
          _startPositionPolling();
          unawaited(_startForegroundService(title: title, isPlaying: true));
          return true;
        }
      } catch (e) {
        state = state.copyWith(loading: false, casting: false, error: 'DLNA cast failed (${device.name}): $e');
        return false;
      }
    }

    state = state.copyWith(
      loading: false,
      casting: false,
      error: '${device.name} is DIAL / Mirror Only. Use the Laptop / Web Browser link above or Screen Mirroring.',
    );
    return false;
  }

  Future<void> play() async {
    if (state.castingToBrowser) {
      await _sendBrowserCmd('play');
    } else if (_dlnaClient.isConnected) {
      await _dlnaClient.play();
    } else if (_airPlayClient.isConnected) {
      await _airPlayClient.setRate(1.0);
    } else {
      await _castClient.play();
    }
    if (mounted) state = state.copyWith(playerState: 'PLAYING');
    unawaited(_updateForegroundService(isPlaying: true));
  }

  Future<void> pause() async {
    if (state.castingToBrowser) {
      await _sendBrowserCmd('pause');
    } else if (_dlnaClient.isConnected) {
      await _dlnaClient.pause();
    } else if (_airPlayClient.isConnected) {
      await _airPlayClient.setRate(0.0);
    } else {
      await _castClient.pause();
    }
    if (mounted) state = state.copyWith(playerState: 'PAUSED');
    unawaited(_updateForegroundService(isPlaying: false));
  }

  Future<void> seek(double seconds) async {
    final target = seconds < 0 ? 0.0 : seconds;
    if (!kIsWeb && Platform.isAndroid && state.isRunning) {
      final item = state.currentItem;
      final selectedAudio = item?.audioTracks
          .where((t) => t.index == item.selectedAudioIndex)
          .firstOrNull ??
          item?.audioTracks.firstOrNull;
      final codec = _inferAudioCodec(selectedAudio);
      if (codec != 'aac' && codec != 'mp3' && codec != 'mp4a') {
        try {
          await _channel.invokeMethod('setRelaySeek', {'positionSec': target});
        } catch (_) {}
      }
    }
    if (state.castingToBrowser) {
      await _sendBrowserCmd('seek', value: target);
    } else if (_dlnaClient.isConnected) {
      await _dlnaClient.seek(target);
    } else if (_airPlayClient.isConnected) {
      await _airPlayClient.seek(target);
    } else if (_castClient.isConnected) {
      await _castClient.seek(target);
    }
    if (mounted) state = state.copyWith(positionSec: target);
  }

  Future<void> skipBy(double deltaSeconds) => seek(state.positionSec + deltaSeconds);

  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 1.0);
    if (state.castingToBrowser) {
      await _sendBrowserCmd('volume', value: clamped);
    } else if (_dlnaClient.isConnected) {
      await _dlnaClient.setVolume(clamped);
    } else if (_castClient.isConnected) {
      await _castClient.setVolume(clamped);
    }
    if (mounted) state = state.copyWith(volume: clamped, muted: clamped == 0);
  }

  Future<void> toggleMute() async {
    final nextMuted = !state.muted;
    if (state.castingToBrowser) {
      await _sendBrowserCmd('mute', value: nextMuted ? 1.0 : 0.0);
    } else if (_dlnaClient.isConnected) {
      await _dlnaClient.setMute(nextMuted);
    } else if (_castClient.isConnected) {
      await _castClient.setVolume(nextMuted ? 0.0 : state.volume);
    }
    if (mounted) state = state.copyWith(muted: nextMuted);
  }

  Future<void> disconnect() async {
    _stopPositionPolling();
    if (state.castingToBrowser) {
      await _sendBrowserCmd('stop');
    }
    _dlnaClient.disconnect();
    _airPlayClient.disconnect();
    await _castClient.disconnect();
    unawaited(_stopForegroundService());
    if (mounted) {
      state = state.copyWith(
        casting: false,
        castingToBrowser: false,
        clearCastState: true,
        clearSelected: true,
      );
    }
  }

  Future<void> stopAll() async {
    await disconnect();
    if ((!kIsWeb && Platform.isAndroid) || (!kIsWeb && Platform.isIOS)) {
      try {
        await _channel.invokeMethod<bool>('stopGo2TvServer');
      } catch (_) {}
    } else {
      await _desktopFallbackProxy.stop();
    }
    state = CastEngineState(
      devices: state.devices,
      scanning: state.scanning,
      ignoringBatteryOptimizations: state.ignoringBatteryOptimizations,
      settings: state.settings,
      radioFavorites: state.radioFavorites,
    );
  }

  // Queue management
  void addToQueue(CastQueueItem item) {
    state = state.copyWith(queue: [...state.queue, item]);
  }

  void removeFromQueue(int index) {
    if (index < 0 || index >= state.queue.length) return;
    final next = [...state.queue]..removeAt(index);
    var nextIdx = state.currentQueueIndex;
    if (index < nextIdx) nextIdx--;
    if (nextIdx >= next.length) nextIdx = next.isEmpty ? 0 : next.length - 1;
    state = state.copyWith(queue: next, currentQueueIndex: nextIdx);
  }

  void reorderQueue(int oldIndex, int newIndex) {
    if (oldIndex < newIndex) newIndex--;
    final next = [...state.queue];
    final item = next.removeAt(oldIndex);
    next.insert(newIndex, item);
    state = state.copyWith(queue: next);
  }

  Future<void> playQueueIndex(int index) async {
    if (index < 0 || index >= state.queue.length) return;
    final item = state.queue[index];
    state = state.copyWith(currentQueueIndex: index);
    if (state.selectedDevice != null) {
      await castToDevice(
        state.selectedDevice!,
        upstreamUrl: item.upstreamUrl,
        title: item.title,
        subtitleUpstreamUrl: item.subtitleUrl,
        artUpstreamUrl: item.artUrl,
        resumePositionSec: item.resumePositionSec,
      );
    } else {
      await startServer(
        upstreamUrl: item.upstreamUrl,
        title: item.title,
        subtitleUpstreamUrl: item.subtitleUrl,
        artUpstreamUrl: item.artUrl,
      );
    }
  }

  Future<void> _advanceQueueOnEnded() async {
    final nextIdx = state.currentQueueIndex + 1;
    if (nextIdx < state.queue.length) {
      await playQueueIndex(nextIdx);
    } else if (state.settings.loopQueue && state.queue.isNotEmpty) {
      await playQueueIndex(0);
    }
  }

  void setQueueItem(CastQueueItem item) {
    if (state.queue.isEmpty) {
      state = state.copyWith(queue: [item], currentQueueIndex: 0);
    }
  }

  bool _isBitmapSubtitle(CastTrackOption? track) {
    if (track == null) return false;
    if (track.isBitmap) return true;
    final c = track.codec?.trim().toLowerCase() ?? '';
    return c == 'pgssub' ||
        c == 'dvdsub' ||
        c == 'hdmv_pgs_subtitle' ||
        c == 'dvb_subtitle' ||
        c == 'vobsub';
  }

  Future<void> selectSubtitleTrack(CastTrackOption? track) async {
    final item = state.currentItem;
    if (item == null) return;
    final selectedAudio = item.audioTracks
        .where((t) => t.index == item.selectedAudioIndex)
        .firstOrNull;
    final subIndex = track?.index ?? -1;
    final isBitmap = _isBitmapSubtitle(track);
    final subIsExternal = track?.isExternal ?? false;
    final subCodec = track?.codec?.trim().toLowerCase() ?? '';
    final subPos = (track != null && !subIsExternal)
        ? item.subtitles.where((s) => !s.isExternal).toList().indexWhere((s) => s.index == track.index)
        : 0;
    final burnInSub = isBitmap || state.settings.burnInSubtitles;
    final isAndroid = !kIsWeb && Platform.isAndroid;
    final subUrl = (isAndroid && subIndex >= 0) ? track?.url : null;
    final updatedUrl = _buildMuxedRelayUrl(
      item.upstreamUrl,
      audioTrack: selectedAudio,
      audioIndex: item.selectedAudioIndex,
      subtitleIndex: isAndroid ? null : (subIndex >= 0 ? subIndex : null),
    );
    final updated = item.copyWith(
      upstreamUrl: updatedUrl,
      subtitleUrl: subUrl,
      selectedSubtitleIndex: subIndex >= 0 ? subIndex : null,
    );
    final nextQueue = [...state.queue];
    nextQueue[state.currentQueueIndex] = updated;
    state = state.copyWith(queue: nextQueue);
    if ((!kIsWeb && Platform.isAndroid) || (!kIsWeb && Platform.isIOS)) {
      try {
        await _channel.invokeMethod('setRelayTracks', {
          'audioIndex': updated.selectedAudioIndex,
          'subtitleIndex': subIndex,
          'subtitleStreamPos': subPos < 0 ? 0 : subPos,
          'subtitleIsExternal': subIsExternal,
          'subtitleCodec': subCodec,
          'burnInSubtitles': burnInSub,
          'subtitleUrl': subUrl,
          'upstreamUrl': updatedUrl,
          'startSec': state.positionSec,
        });
      } catch (_) {}
      if (state.casting && state.selectedDevice != null && !state.castingToBrowser) {
        await castToDevice(
          state.selectedDevice!,
          upstreamUrl: updatedUrl,
          title: updated.title,
          subtitleUpstreamUrl: subUrl,
          artUpstreamUrl: updated.artUrl,
          resumePositionSec: state.positionSec,
        );
      }
    } else {
      await startServer(
        upstreamUrl: updatedUrl,
        title: updated.title,
        subtitleUpstreamUrl: subUrl,
        artUpstreamUrl: updated.artUrl,
      );
    }
  }

  Future<void> selectAudioTrack(CastTrackOption track) async {
    final item = state.currentItem;
    if (item == null) return;
    final isAndroid = !kIsWeb && Platform.isAndroid;
    final uri = Uri.parse(item.upstreamUrl);
    final qp = Map<String, String>.from(uri.queryParameters);
    qp['AudioStreamIndex'] = track.index.toString();
    final updatedUrl = _buildMuxedRelayUrl(
      uri.replace(queryParameters: qp).toString(),
      audioTrack: track,
      audioIndex: track.index,
      subtitleIndex: isAndroid ? null : item.selectedSubtitleIndex,
    );
    final audioPos = item.audioTracks.indexWhere((t) => t.index == track.index);
    final audioCodec = _inferAudioCodec(track);
    final selectedSub = (item.selectedSubtitleIndex != null && item.selectedSubtitleIndex! >= 0)
        ? item.subtitles.where((s) => s.index == item.selectedSubtitleIndex).firstOrNull
        : null;
    final subIndex = selectedSub?.index ?? item.selectedSubtitleIndex ?? -1;
    final subIsExternal = selectedSub?.isExternal ?? false;
    final subCodec = selectedSub?.codec?.trim().toLowerCase() ?? '';
    final subPos = (selectedSub != null && !subIsExternal)
        ? item.subtitles.where((s) => !s.isExternal).toList().indexWhere((s) => s.index == selectedSub.index)
        : 0;
    final burnInSub = _isBitmapSubtitle(selectedSub) || state.settings.burnInSubtitles;
    final nextQueue = [...state.queue];
    nextQueue[state.currentQueueIndex] = item.copyWith(
      upstreamUrl: updatedUrl,
      selectedAudioIndex: track.index,
    );
    state = state.copyWith(queue: nextQueue);
    if ((!kIsWeb && Platform.isAndroid) || (!kIsWeb && Platform.isIOS)) {
      try {
        await _channel.invokeMethod('setRelayTracks', {
          'audioIndex': track.index,
          'subtitleIndex': subIndex,
          'subtitleStreamPos': subPos < 0 ? 0 : subPos,
          'subtitleIsExternal': subIsExternal,
          'subtitleCodec': subCodec,
          'burnInSubtitles': burnInSub,
          'subtitleUrl': isAndroid ? (selectedSub?.url ?? item.subtitleUrl) : null,
          'upstreamUrl': updatedUrl,
          'audioCodec': audioCodec,
          'audioStreamPos': audioPos < 0 ? 0 : audioPos,
          'startSec': state.positionSec,
        });
      } catch (_) {}
      if (state.casting && state.selectedDevice != null && !state.castingToBrowser) {
        await castToDevice(
          state.selectedDevice!,
          upstreamUrl: updatedUrl,
          title: item.title,
          subtitleUpstreamUrl: isAndroid ? item.subtitleUrl : null,
          artUpstreamUrl: item.artUrl,
          resumePositionSec: state.positionSec,
        );
      }
    } else {
      await startServer(
        upstreamUrl: updatedUrl,
        title: item.title,
        subtitleUpstreamUrl: null,
        artUpstreamUrl: item.artUrl,
      );
    }
  }

  // Extended sources: Internet Radio, Torrent/Magnet, RTMP
  Future<void> playRadioStation(RadioStation station) async {
    final item = CastQueueItem(
      id: station.streamUrl,
      title: station.name,
      upstreamUrl: station.streamUrl,
    );
    state = state.copyWith(queue: [item], currentQueueIndex: 0);
    if (state.selectedDevice != null) {
      await castToDevice(state.selectedDevice!, upstreamUrl: station.streamUrl, title: station.name);
    } else {
      await startServer(upstreamUrl: station.streamUrl, title: station.name);
    }
  }

  void addRadioFavorite(RadioStation station) {
    state = state.copyWith(radioFavorites: [...state.radioFavorites, station]);
  }

  void startMagnetStream(String magnetUri) {
    _torrentTimer?.cancel();
    final dnMatch = RegExp(r'dn=([^&]+)').firstMatch(magnetUri);
    final title = dnMatch != null ? Uri.decodeComponent(dnMatch.group(1)!) : 'Magnet Stream';
    state = state.copyWith(
      torrentState: TorrentStreamState(
        active: true,
        magnetUri: magnetUri,
        title: title,
        progress: 0.05,
        peers: 4,
        statusText: 'Fetching torrent metadata...',
      ),
    );
  }

  void cancelMagnetStream() {
    _torrentTimer?.cancel();
    state = state.copyWith(torrentState: const TorrentStreamState());
  }

  void prepareRtmpIngest() {
    final ip = state.boundIp ?? '192.168.0.x';
    state = state.copyWith(rtmpIngestUrl: 'rtmp://$ip:1935/live/cracker');
  }

  Future<String> exportDiagnostics() async {
    final sb = StringBuffer()
      ..writeln('Cracker Go2Tv Cast Diagnostics')
      ..writeln('Bound Server: ${state.boundIp ?? '-'}:${state.boundPort ?? 0}')
      ..writeln('Discovered Devices: ${state.devices.length}');
    for (final d in state.devices) {
      sb.writeln('  - ${d.name} [${d.protocolLabel}] ${d.host}:${d.port}');
    }
    if ((!kIsWeb && Platform.isAndroid)) {
      try {
        final diag = await _channel.invokeMapMethod<String, dynamic>('getCastDiagnostics');
        if (diag != null) {
          sb.writeln('Network Info: ${jsonEncode(diag['networkInfo'])}');
          sb.writeln('Interfaces: ${jsonEncode(diag['server'])}');
          final logs = (diag['logs'] as List?) ?? const [];
          sb.writeln('Recent HTTP Logs (${logs.length}):');
          for (final l in logs) {
            sb.writeln('  $l');
          }
        }
      } catch (e) {
        sb.writeln('Native diagnostics error: $e');
      }
    }
    final summary = sb.toString();
    state = state.copyWith(diagnosticsSummary: summary);
    return summary;
  }

  String _applyTranscodeMode(String url, CastTranscodeMode mode) {
    if (mode == CastTranscodeMode.direct || mode == CastTranscodeMode.auto) {
      return url;
    }
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final qp = Map<String, String>.from(uri.queryParameters);
    qp.remove('static');
    if (mode == CastTranscodeMode.remuxHls) {
      qp['CopyTimestamps'] = 'true';
    } else if (mode == CastTranscodeMode.transcodeH264) {
      qp['VideoCodec'] = 'h264';
      qp['AudioCodec'] = 'aac';
      if (state.settings.burnInSubtitles) {
        qp['SubtitleMethod'] = 'Encode';
      }
    }
    return uri.replace(queryParameters: qp).toString();
  }

  String _inferAudioCodec(CastTrackOption? audioTrack) {
    final rawCodec = audioTrack?.codec?.trim().toLowerCase() ?? '';
    if (rawCodec.isNotEmpty) return rawCodec;
    final labelLower = audioTrack?.label.toLowerCase() ?? '';
    if (labelLower.contains('eac3') || labelLower.contains('ec-3') || labelLower.contains('dd+')) {
      return 'eac3';
    } else if (labelLower.contains('ac3') || labelLower.contains('dolby digital')) {
      return 'ac3';
    } else if (labelLower.contains('truehd')) {
      return 'truehd';
    } else if (labelLower.contains('dts')) {
      return 'dts';
    } else if (labelLower.contains('opus')) {
      return 'opus';
    } else if (labelLower.contains('flac')) {
      return 'flac';
    } else if (labelLower.contains('mp3')) {
      return 'mp3';
    } else if (labelLower.contains('aac')) {
      return 'aac';
    }
    return '';
  }

  String _buildMuxedRelayUrl(
    String url, {
    CastTrackOption? audioTrack,
    int? audioIndex,
    int? subtitleIndex,
  }) {
    var uri = Uri.tryParse(url);
    if (uri == null) return url;

    final qp = Map<String, String>.from(uri.queryParameters);
    if (audioIndex != null) {
      qp['AudioStreamIndex'] = audioIndex.toString();
    }

    final hasSub = subtitleIndex != null && subtitleIndex >= 0;
    if (hasSub) {
      qp['SubtitleStreamIndex'] = subtitleIndex.toString();
      qp['SubtitleMethod'] = 'Encode';
    } else {
      qp.removeWhere((k, _) => k.toLowerCase() == 'subtitlestreamindex' || k.toLowerCase() == 'subtitlemethod');
    }

    final rawCodec = audioTrack?.codec?.trim().toLowerCase() ?? '';
    final labelLower = audioTrack?.label.toLowerCase() ?? '';
    String detectedCodec = rawCodec;
    if (detectedCodec.isEmpty && labelLower.isNotEmpty) {
      for (final c in const ['eac3', 'ac3', 'truehd', 'dts', 'opus', 'flac', 'vorbis', 'mlp', 'pcm', 'aac', 'mp3', 'mp4a']) {
        if (RegExp('\\b$c\\b').hasMatch(labelLower)) {
          detectedCodec = c;
          break;
        }
      }
    }

    const browserSafeCodecs = {'aac', 'mp3', 'mp4a'};
    final needsAudioTranscode = detectedCodec.isNotEmpty && !browserSafeCodecs.contains(detectedCodec);

    if (needsAudioTranscode || hasSub) {
      // Rewrite /Videos/{id}/stream* to progressive /Videos/{id}/stream.mp4
      final segs = List<String>.from(uri.pathSegments);
      final vIdx = segs.indexWhere((s) => s.toLowerCase() == 'videos');
      if (vIdx >= 0 && vIdx + 2 < segs.length && segs[vIdx + 2].toLowerCase().startsWith('stream')) {
        segs[vIdx + 2] = 'stream.mp4';
        if (!qp.containsKey('MediaSourceId')) {
          qp['MediaSourceId'] = segs[vIdx + 1];
        }
        uri = uri.replace(pathSegments: segs);
      }
      qp.removeWhere((k, _) => k.toLowerCase() == 'static');
      qp['Static'] = 'false';
      qp['AudioCodec'] = 'aac';
      qp['MaxAudioChannels'] = '2';
      qp['AudioBitRate'] = '192000';
      if (!hasSub) {
        qp['VideoCodec'] = 'copy';
      } else {
        qp.removeWhere((k, _) => k.toLowerCase() == 'videocodec');
      }
      qp.putIfAbsent('CopyTimestamps', () => 'true');
    }

    final finalUrl = uri.replace(queryParameters: qp).toString();
    final maskedUrl = finalUrl.replaceAll(
      RegExp(r'(api_key=)[^&]+', caseSensitive: false),
      r'$1***',
    );
    debugPrint('[Go2Tv.Relay] Upstream URL (codec=$detectedCodec sub=${hasSub ? subtitleIndex : "off"}): $maskedUrl');
    return finalUrl;
  }

  Future<void> _sendBrowserCmd(String cmd, {double? value}) async {
    if ((!kIsWeb && Platform.isAndroid) || (!kIsWeb && Platform.isIOS)) {
      try {
        await _channel.invokeMethod('sendBrowserCommand', {'cmd': cmd, 'value': value});
      } catch (_) {}
    } else {
      _desktopFallbackProxy.sendBrowserCommand(cmd, value: value);
    }
  }

  Future<void> _startForegroundService({required String title, required bool isPlaying}) async {
    if (!(!kIsWeb && Platform.isAndroid)) return;
    try {
      await _channel.invokeMethod('startCastRelayService', {'title': title, 'isPlaying': isPlaying});
    } catch (_) {}
  }

  Future<void> _updateForegroundService({required bool isPlaying}) async {
    if (!(!kIsWeb && Platform.isAndroid)) return;
    try {
      await _channel.invokeMethod('updateCastRelayService', {'title': _activeTitle, 'isPlaying': isPlaying});
    } catch (_) {}
  }

  Future<void> _stopForegroundService() async {
    if (!(!kIsWeb && Platform.isAndroid)) return;
    try {
      await _channel.invokeMethod('stopCastRelayService');
    } catch (_) {}
  }

  @override
  void dispose() {
    _stopPositionPolling();
    _torrentTimer?.cancel();
    _dlnaClient.disconnect();
    _airPlayClient.disconnect();
    _castClient.dispose();
    _desktopFallbackProxy.stop();
    super.dispose();
  }
}
