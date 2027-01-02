import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fladder/casting/cast_web_relay_server.dart';
import 'package:fladder/casting/models/cast_models.dart';
import 'package:fladder/casting/protocols/airplay_client.dart';
import 'package:fladder/casting/protocols/dlna_av_transport.dart';
import 'package:fladder/providers/branding_provider.dart';
import 'package:fladder/providers/cast/cast_v2_client.dart';
import 'package:fladder/providers/settings/client_settings_provider.dart';
import 'package:fladder/providers/syncplay/syncplay_provider.dart';
import 'package:fladder/util/custom_color_themes.dart';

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
    this.tailscaleUrl,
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
    this.subtitleWarning,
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
  final String? tailscaleUrl;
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
  final String? subtitleWarning;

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
    String? tailscaleUrl,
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
    String? subtitleWarning,
    bool clearSubtitleWarning = false,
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
      tailscaleUrl: clearUrls ? null : (tailscaleUrl ?? this.tailscaleUrl),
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
      subtitleWarning: clearSubtitleWarning ? null : (subtitleWarning ?? this.subtitleWarning),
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

    _relayServer.onBrowserConnectedChanged = _handleBrowserConnected;
    _relayServer.onBrowserState = _handleBrowserStateMap;
    _relayServer.onSyncAction = _handleSyncActionJson;

    ref.listen(clientSettingsProvider, (_, _) {
      if (_relayServer.isRunning) {
        _relayServer.updateTheme(_buildThemePayload());
      }
    });

    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      _channel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'onCastNotificationAction':
            final action = call.arguments as String?;
            if (action == 'play') await play();
            if (action == 'pause') await pause();
            if (action == 'stop') await stopAll();
            break;
          case 'onSyncAction':
            final raw = call.arguments as String?;
            if (raw != null) _handleSyncActionJson(raw);
            break;
        }
      });
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(checkBatteryOptimization());
      }
    }
  }

  final Ref ref;

  static String _hexRgb(Color c) {
    final argb = c.toARGB32();
    final rgb = (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
    return '#$rgb';
  }

  Map<String, dynamic> _buildThemePayload() {
    final cs = ref.read(clientSettingsProvider);
    final seedColor = (cs.themeColor ?? ColorThemes.fladder).color;
    final platformDark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark;
    final isDark = cs.themeMode == ThemeMode.dark ||
        (cs.themeMode == ThemeMode.system && platformDark);
    final scheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: isDark ? Brightness.dark : Brightness.light,
      dynamicSchemeVariant: cs.schemeVariant,
    );
    final surfaceColor = cs.amoledBlack && isDark ? Colors.black : scheme.surface;
    final bgColor = cs.amoledBlack && isDark ? Colors.black : scheme.surfaceContainerLowest;
    return {
      'primary': _hexRgb(scheme.primary),
      'surface': _hexRgb(surfaceColor),
      'onSurface': _hexRgb(scheme.onSurface),
      'background': _hexRgb(bgColor),
      'isDark': isDark,
    };
  }

  void _handleSyncActionJson(String raw) {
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

  Future<void> _pushSyncState({required bool playing, required double positionSec}) async {
    if (!state.isRunning) return;
    _relayServer.updateSyncState(playing: playing, positionSec: positionSec);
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
  final CastWebRelayServer _relayServer = CastWebRelayServer();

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

  static bool _isTailscaleIp(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    return a == 100 && b != null && b >= 64 && b <= 127;
  }

  static bool _isRfc1918(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    if (a == null || b == null) return false;
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    return false;
  }

  static bool _isSkippedInterface(String name) {
    final n = name.toLowerCase();
    return n == 'lo' ||
        n.startsWith('tun') ||
        n.startsWith('ppp') ||
        n.startsWith('wg') ||
        n.startsWith('utun') ||
        n.startsWith('tailscale') ||
        n.startsWith('rmnet') ||
        n.startsWith('ccmni') ||
        n.startsWith('pdp');
  }

  Future<({String? lanIp, String? tailscaleIp})> _resolveNetworkIps() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final info = await _channel.invokeMapMethod<String, dynamic>('getCastNetworkInfo');
        if (info != null) {
          final lan = info['lanIp'] as String?;
          final ts = info['tailscaleIp'] as String?;
          if (lan != null && lan.isNotEmpty) {
            return (lanIp: lan, tailscaleIp: ts);
          }
        }
      } catch (_) {}
    }

    String? wifiLan;
    String? hotspotLan;
    String? usbLan;
    String? fallbackLan;
    String? tailscaleIp;

    try {
      final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final iface in ifaces) {
        final name = iface.name.toLowerCase();
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (addr.isLoopback || addr.isLinkLocal) continue;
          if (_isTailscaleIp(ip)) {
            if (name.startsWith('tun') || name.startsWith('tailscale') || name.startsWith('utun')) {
              tailscaleIp ??= ip;
            }
            continue;
          }
          if (_isSkippedInterface(name)) continue;
          if (!_isRfc1918(ip)) continue;

          if (name == 'wlan0' || name == 'eth0' || name == 'en0') {
            wifiLan ??= ip;
          } else if (name == 'ap0' || name == 'wlan1' || name == 'swlan0' || name == 'softap0') {
            hotspotLan ??= ip;
          } else if (name == 'rndis0' || name == 'usb0') {
            usbLan ??= ip;
          } else {
            fallbackLan ??= ip;
          }
        }
      }
    } catch (_) {}

    return (
      lanIp: wifiLan ?? hotspotLan ?? usbLan ?? fallbackLan,
      tailscaleIp: tailscaleIp,
    );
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
    final selectedSub = (currentItem?.selectedSubtitleIndex != null && currentItem!.selectedSubtitleIndex! >= 0)
        ? currentItem.subtitles.where((s) => s.index == currentItem.selectedSubtitleIndex).firstOrNull
        : null;
    final effectiveUpstream = _buildDirectUpstreamUrl(
      _applyTranscodeMode(trimmed, mode),
      audioIndex: currentItem?.selectedAudioIndex,
    );
    final browserMediaUrl = _buildBrowserHlsOrMp4Url(
      trimmed,
      audioTrack: selectedAudio,
      audioIndex: currentItem?.selectedAudioIndex,
      hasMultipleAudioTracks: (currentItem?.audioTracks.length ?? 0) > 1,
    );
    final effectiveSubUrl = _resolveSubtitleUpstreamUrl(
      trimmed,
      selectedSub,
      subtitleUpstreamUrl,
    );

    state = state.copyWith(loading: true, clearError: true);

    try {
      final ips = await _resolveNetworkIps();
      final lanIp = ips.lanIp;
      final tailscaleIp = ips.tailscaleIp;
      if (lanIp == null || lanIp.isEmpty) {
        state = state.copyWith(loading: false, error: 'No Wi-Fi or Hotspot LAN IPv4 found.');
        return null;
      }

      final branding = ref.read(brandingProvider);
      final totalDur = _fallbackDurationSec > 0 ? _fallbackDurationSec : state.durationSec;
      final audioCount = currentItem?.audioTracks.length ?? 0;
      final audioCodec = _inferAudioCodec(selectedAudio);
      final isBrowserSafeAudio = const {'aac', 'mp3', 'mp4a'}.contains(audioCodec);
      final subIdx = currentItem?.selectedSubtitleIndex ?? -1;
      final subRelIdx = (currentItem != null && subIdx >= 0)
          ? currentItem.subtitles.indexWhere((s) => s.index == subIdx)
          : 0;
      final useLocalHls = audioCount > 1 || !isBrowserSafeAudio;

      await _relayServer.startOrUpdate(
        upstreamUrl: effectiveUpstream,
        browserMediaUrl: browserMediaUrl,
        mediaUid: currentItem?.id ?? trimmed,
        title: _activeTitle,
        subtitleUpstreamUrl: effectiveSubUrl,
        subtitleCodec: selectedSub?.codec,
        artUpstreamUrl: artUpstreamUrl,
        mdnsHostLabel: branding.relayHostname,
        customLogoPath: branding.customLogoPath,
        totalDurationSec: totalDur,
        audioIndex: currentItem?.selectedAudioIndex ?? -1,
        subtitleIndex: subIdx,
        subtitleRelativeIndex: subRelIdx >= 0 ? subRelIdx : 0,
        startPositionSec: currentItem?.resumePositionSec ?? 0,
        useLocalHls: useLocalHls,
        audioCount: audioCount,
        detectedAudioCodec: audioCodec,
        targetDeviceIp: state.selectedDevice?.host,
        theme: _buildThemePayload(),
      );

      final boundPort = _relayServer.boundPort;
      final portSuffix = boundPort == 80 ? '' : ':$boundPort';

      String? mdnsName;
      if (!kIsWeb && Platform.isAndroid && boundPort > 0) {
        try {
          mdnsName = await _channel.invokeMethod<String>('registerMdnsService', {
            'port': boundPort,
            'mdnsHostname': branding.relayHostname,
          });
        } catch (_) {}
      }

      final browserUrl = 'http://$lanIp$portSuffix';
      final tailscaleUrl = (tailscaleIp != null && tailscaleIp.isNotEmpty)
          ? 'http://$tailscaleIp$portSuffix'
          : null;
      final mdnsUrl = (mdnsName != null && mdnsName.isNotEmpty)
          ? 'http://$mdnsName.local$portSuffix'
          : null;
      final mediaUrl = _relayServer.proxiedDirectUrl ?? '$browserUrl/media/stream.mp4';
      final vttUrl = (effectiveSubUrl != null || (currentItem?.selectedSubtitleIndex ?? -1) >= 0)
          ? '$browserUrl/subtitles.vtt'
          : null;

      state = state.copyWith(
        isRunning: true,
        loading: false,
        relayUrl: mediaUrl,
        subtitleVttUrl: vttUrl,
        upstreamUrl: trimmed,
        browserUrl: browserUrl,
        browserCode: _relayServer.browserCode,
        mdnsUrl: mdnsUrl,
        tailscaleUrl: tailscaleUrl,
        contentType: (useLocalHls || browserMediaUrl.toLowerCase().contains('.m3u8'))
            ? 'application/x-mpegURL'
            : 'video/mp4',
        boundIp: lanIp,
        boundPort: boundPort,
        subtitleWarning: _relayServer.subtitleWarning,
        clearSubtitleWarning: _relayServer.subtitleWarning == null,
      );
      if (state.casting) {
        unawaited(_startForegroundService(title: _activeTitle, isPlaying: state.playerState != 'PAUSED'));
      }
      return mediaUrl;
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
        final selectedAudio = state.currentItem?.audioTracks
            .where((t) => t.index == state.currentItem?.selectedAudioIndex)
            .firstOrNull;
        final castMediaUrl = _buildBrowserHlsOrMp4Url(
          upstreamUrl,
          audioTrack: selectedAudio,
          audioIndex: state.currentItem?.selectedAudioIndex,
          hasMultipleAudioTracks: (state.currentItem?.audioTracks.length ?? 0) > 1,
        );
        final proxiedCastUrl = _relayServer.registerDirectCastMedia(castMediaUrl);
        final castType = castMediaUrl.toLowerCase().contains('.m3u8')
            ? 'application/x-mpegURL'
            : state.contentType;
        await _castClient.connect(device.host, port: device.port);
        await _castClient.loadMedia(
          mediaUrl: proxiedCastUrl,
          contentType: castType,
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
          final directDlnaUrl = _buildDirectUpstreamUrl(
            upstreamUrl,
            audioIndex: state.currentItem?.selectedAudioIndex,
          );
          await _dlnaClient.loadAndPlay(
            controlUrl: ctrl,
            renderingControlUrl: services.renderingControlUrl,
            mediaUrl: directDlnaUrl,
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
    await _relayServer.stop();
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _channel.invokeMethod<bool>('unregisterMdnsService');
      } catch (_) {}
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
    } else if (state.currentItem?.id != item.id ||
        (item.subtitles.isNotEmpty && (state.currentItem?.subtitles.isEmpty ?? true))) {
      final nextQueue = [...state.queue];
      nextQueue[state.currentQueueIndex] = item;
      state = state.copyWith(queue: nextQueue);
    }
  }

  bool _isBitmapSubtitle(CastTrackOption? track) {
    if (track == null) return false;
    if (track.isBitmap) return true;
    final c = track.codec?.trim().toLowerCase() ?? '';
    return c == 'dvdsub' ||
        c == 'dvb_subtitle' ||
        c == 'vobsub';
  }

  String? _resolveSubtitleUpstreamUrl(
    String mediaUpstreamUrl,
    CastTrackOption? track,
    String? fallbackUrl,
  ) {
    if (track == null) return fallbackUrl;
    if (track.index < 0 || _isBitmapSubtitle(track)) return null;
    final uri = Uri.tryParse(mediaUpstreamUrl);
    String? token;
    uri?.queryParameters.forEach((k, v) {
      if ((k.toLowerCase() == 'api_key' || k.toLowerCase() == 'apikey') &&
          v.isNotEmpty) {
        token ??= v;
      }
    });

    if (track.url != null && track.url!.isNotEmpty) {
      var subUri = Uri.tryParse(track.url!);
      if (subUri != null) {
        if (!subUri.hasScheme && uri != null && uri.hasScheme) {
          subUri = uri.resolveUri(subUri);
        }
        final hasKey = subUri.queryParameters.keys
            .any((k) => k.toLowerCase() == 'api_key' || k.toLowerCase() == 'apikey');
        if (!hasKey && token != null) {
          final qp = Map<String, String>.from(subUri.queryParameters);
          qp['ApiKey'] = token!;
          subUri = subUri.replace(queryParameters: qp);
        }
        return subUri.toString();
      }
      return track.url;
    }

    if (uri == null) return fallbackUrl;
    final segs = List<String>.from(uri.pathSegments);
    final vIdx = segs.indexWhere((s) => s.toLowerCase() == 'videos');
    if (vIdx < 0 || vIdx + 1 >= segs.length) return fallbackUrl;
    final itemId = segs[vIdx + 1];
    final mediaSourceId = uri.queryParameters['MediaSourceId'] ??
        uri.queryParameters['mediaSourceId'] ??
        itemId;
    final prefix = segs.sublist(0, vIdx);
    final subSegs = <String>[
      ...prefix,
      'Videos',
      itemId,
      mediaSourceId,
      'Subtitles',
      track.index.toString(),
      'Stream.vtt',
    ];
    return uri
        .replace(
          pathSegments: subSegs,
          queryParameters: token != null ? {'ApiKey': token!} : null,
        )
        .toString();
  }

  Future<void> selectSubtitleTrack(CastTrackOption? track) async {
    final item = state.currentItem;
    if (item == null) return;
    final subIndex = track?.index ?? -1;
    final isBitmap = _isBitmapSubtitle(track);
    final subUrl = (subIndex >= 0 && !isBitmap)
        ? _resolveSubtitleUpstreamUrl(item.upstreamUrl, track, null)
        : null;
    final updated = item.copyWith(
      subtitleUrl: subUrl,
      selectedSubtitleIndex: subIndex >= 0 ? subIndex : null,
      clearSubtitle: subIndex < 0,
    );
    final nextQueue = [...state.queue];
    nextQueue[state.currentQueueIndex] = updated;
    state = state.copyWith(queue: nextQueue);
    final selectedAudio = updated.audioTracks
            .where((t) => t.index == updated.selectedAudioIndex)
            .firstOrNull ??
        updated.audioTracks.firstOrNull;
    final subRelIdx = subIndex >= 0
        ? updated.subtitles.indexWhere((s) => s.index == subIndex)
        : 0;
    await _relayServer.updateTracks(
      mediaUid: updated.id,
      audioIndex: updated.selectedAudioIndex,
      subtitleIndex: subIndex,
      subtitleRelativeIndex: subRelIdx >= 0 ? subRelIdx : 0,
      subtitleUrl: subUrl,
      subtitleCodec: track?.codec,
      upstreamUrl: updated.upstreamUrl,
      startPositionSec: state.positionSec,
      audioCount: updated.audioTracks.length,
      detectedAudioCodec: _inferAudioCodec(selectedAudio),
    );
    state = state.copyWith(
      subtitleVttUrl: (state.browserUrl != null &&
              subIndex >= 0 &&
              _relayServer.subtitleWarning == null)
          ? '${state.browserUrl}/subtitles.vtt?uid=${Uri.encodeQueryComponent(updated.id)}'
          : null,
      subtitleWarning: _relayServer.subtitleWarning,
      clearSubtitleWarning: _relayServer.subtitleWarning == null,
    );
    if (state.casting && state.selectedDevice != null && !state.castingToBrowser) {
      await castToDevice(
        state.selectedDevice!,
        upstreamUrl: updated.upstreamUrl,
        title: updated.title,
        subtitleUpstreamUrl: subUrl,
        artUpstreamUrl: updated.artUrl,
        resumePositionSec: state.positionSec,
      );
    }
  }

  Future<void> selectAudioTrack(CastTrackOption track) async {
    final item = state.currentItem;
    if (item == null) return;
    if (track.index == item.selectedAudioIndex && _relayServer.isRunning) {
      return;
    }
    final savedPos = state.positionSec;
    final directUrl = _buildDirectUpstreamUrl(item.upstreamUrl, audioIndex: track.index);
    final browserUrl = _buildBrowserHlsOrMp4Url(
      item.upstreamUrl,
      audioTrack: track,
      audioIndex: track.index,
      hasMultipleAudioTracks: item.audioTracks.length > 1,
    );
    final selectedSub = (item.selectedSubtitleIndex != null && item.selectedSubtitleIndex! >= 0)
        ? item.subtitles.where((s) => s.index == item.selectedSubtitleIndex).firstOrNull
        : null;
    final subUrl = _resolveSubtitleUpstreamUrl(
      item.upstreamUrl,
      selectedSub,
      (selectedSub != null && !_isBitmapSubtitle(selectedSub)) ? item.subtitleUrl : null,
    );
    final nextQueue = [...state.queue];
    nextQueue[state.currentQueueIndex] = item.copyWith(
      upstreamUrl: directUrl,
      selectedAudioIndex: track.index,
    );
    state = state.copyWith(queue: nextQueue);
    final subIdx = item.selectedSubtitleIndex ?? -1;
    final subRelIdx = subIdx >= 0
        ? item.subtitles.indexWhere((s) => s.index == subIdx)
        : 0;
    await _relayServer.updateTracks(
      mediaUid: item.id,
      audioIndex: track.index,
      subtitleIndex: subIdx,
      subtitleRelativeIndex: subRelIdx >= 0 ? subRelIdx : 0,
      subtitleUrl: subUrl,
      subtitleCodec: selectedSub?.codec,
      upstreamUrl: directUrl,
      browserMediaUrl: browserUrl,
      startPositionSec: savedPos,
      useLocalHls: true,
      audioCount: item.audioTracks.length,
      detectedAudioCodec: _inferAudioCodec(track),
    );
    if (state.casting && state.selectedDevice != null && !state.castingToBrowser) {
      await castToDevice(
        state.selectedDevice!,
        upstreamUrl: directUrl,
        title: item.title,
        subtitleUpstreamUrl: subUrl,
        artUpstreamUrl: item.artUrl,
        resumePositionSec: savedPos,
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

  String _normalizeApiKeyQueryParam(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.queryParameters.isEmpty) return url;
    String? token;
    final qp = <String, String>{};
    uri.queryParameters.forEach((k, v) {
      final lower = k.toLowerCase();
      if (lower == 'api_key' || lower == 'apikey') {
        token ??= v;
      } else {
        qp[k] = v;
      }
    });
    if (token != null && token!.isNotEmpty) {
      qp['ApiKey'] = token!;
    }
    return uri.replace(queryParameters: qp).toString();
  }

  String _buildDirectUpstreamUrl(
    String url, {
    int? audioIndex,
  }) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final qp = Map<String, String>.from(uri.queryParameters);
    qp.removeWhere(
      (k, _) => const {
        'static',
        'subtitlestreamindex',
        'subtitlemethod',
        'audiocodec',
        'maxaudiochannels',
        'audiobitrate',
      }.contains(k.toLowerCase()),
    );
    if (audioIndex != null && audioIndex >= 0) {
      qp['AudioStreamIndex'] = audioIndex.toString();
    }
    qp['Static'] = 'true';
    return _normalizeApiKeyQueryParam(uri.replace(queryParameters: qp).toString());
  }

  String _buildBrowserHlsOrMp4Url(
    String url, {
    CastTrackOption? audioTrack,
    int? audioIndex,
    bool hasMultipleAudioTracks = false,
  }) {
    var uri = Uri.tryParse(url);
    if (uri == null) return url;

    final qp = Map<String, String>.from(uri.queryParameters);
    qp.removeWhere((k, _) => k.toLowerCase() == 'subtitlestreamindex' || k.toLowerCase() == 'subtitlemethod');
    final effectiveAudioIdx = audioIndex ?? audioTrack?.index;
    if (effectiveAudioIdx != null && effectiveAudioIdx >= 0) {
      qp['AudioStreamIndex'] = effectiveAudioIdx.toString();
    }

    final detectedCodec = _inferAudioCodec(audioTrack);
    const browserSafeCodecs = {'aac', 'mp3', 'mp4a'};
    final lowerPath = uri.path.toLowerCase();
    final isBrowserMp4 = lowerPath.endsWith('.mp4') || lowerPath.endsWith('.m4v') || lowerPath.endsWith('.mov');
    final canDirectPlay = browserSafeCodecs.contains(detectedCodec) &&
        isBrowserMp4 &&
        (!hasMultipleAudioTracks || effectiveAudioIdx == null);

    if (!canDirectPlay) {
      final segs = List<String>.from(uri.pathSegments);
      final vIdx = segs.indexWhere((s) => s.toLowerCase() == 'videos');
      if (vIdx >= 0 && vIdx + 2 < segs.length && segs[vIdx + 2].toLowerCase().startsWith('stream')) {
        segs[vIdx + 2] = 'main.m3u8';
        if (!qp.containsKey('MediaSourceId')) {
          qp['MediaSourceId'] = segs[vIdx + 1];
        }
        uri = uri.replace(pathSegments: segs);
      }
      qp.removeWhere((k, _) => k.toLowerCase() == 'static');
      qp['Static'] = 'false';
      qp['AudioCodec'] = 'aac';
      qp['MaxAudioChannels'] = '2';
      qp['TranscodingMaxAudioChannels'] = '2';
      qp['AllowAudioStreamCopy'] = 'false';
      qp['AudioBitRate'] = '192000';
      qp.putIfAbsent('CopyTimestamps', () => 'true');
    }

    final finalUrl = _normalizeApiKeyQueryParam(uri.replace(queryParameters: qp).toString());
    final maskedUrl = finalUrl.replaceAll(
      RegExp(r'((?:api_key|ApiKey)=)[^&]+', caseSensitive: false),
      r'$1***',
    );
    debugPrint('[Go2Tv.Relay] Browser URL (codec=$detectedCodec, multiAudio=$hasMultipleAudioTracks): $maskedUrl');
    return finalUrl;
  }

  Future<void> _sendBrowserCmd(String cmd, {double? value}) async {
    _relayServer.sendBrowserCommand(cmd, value: value);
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
    _relayServer.stop();
    super.dispose();
  }
}
