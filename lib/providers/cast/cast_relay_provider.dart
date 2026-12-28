import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/providers/cast/cast_v2_client.dart';
import 'package:fladder/providers/cast/dlna_client.dart';
import 'package:fladder/wrappers/players/local_media_proxy.dart';

enum CastReceiverKind { googleCast, dial, dlna }

class CastReceiver {
  const CastReceiver({
    required this.name,
    required this.host,
    this.port = 8009,
    this.model,
    this.manufacturer,
    this.kind = CastReceiverKind.googleCast,
    this.locationUrl,
    this.searchTarget,
  });

  final String name;
  final String host;
  final int port;
  final String? model;
  final String? manufacturer;
  final CastReceiverKind kind;
  final String? locationUrl;
  final String? searchTarget;

  bool get supportsOneTapCast =>
      kind == CastReceiverKind.googleCast || kind == CastReceiverKind.dlna;

  String get kindLabel => switch (kind) {
        CastReceiverKind.googleCast => 'Google Cast',
        CastReceiverKind.dial => 'DIAL / Fire TV',
        CastReceiverKind.dlna => 'DLNA',
      };

  String get id => '${kind.name}:$host:$port';

  CastReceiver copyWith({
    String? name,
    String? model,
    String? manufacturer,
    CastReceiverKind? kind,
    String? locationUrl,
    String? searchTarget,
  }) {
    return CastReceiver(
      name: name ?? this.name,
      host: host,
      port: port,
      model: model ?? this.model,
      manufacturer: manufacturer ?? this.manufacturer,
      kind: kind ?? this.kind,
      locationUrl: locationUrl ?? this.locationUrl,
      searchTarget: searchTarget ?? this.searchTarget,
    );
  }
}

class CastRelayState {
  const CastRelayState({
    this.isRunning = false,
    this.loading = false,
    this.casting = false,
    this.scanning = false,
    this.relayUrl,
    this.subtitleVttUrl,
    this.upstreamUrl,
    this.browserUrl,
    this.browserCode,
    this.browserConnected = false,
    this.castingToBrowser = false,
    this.browserPositionSec = 0,
    this.browserDurationSec = 0,
    this.browserVolume = 1.0,
    this.browserBuffering = false,
    this.ignoringBatteryOptimizations = true,
    this.error,
    this.contentType = 'video/mp4',
    this.receivers = const [],
    this.selectedReceiver,
    this.castPlayerState,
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
  final bool browserConnected;
  final bool castingToBrowser;
  final double browserPositionSec;
  final double browserDurationSec;
  final double browserVolume;
  final bool browserBuffering;
  final bool ignoringBatteryOptimizations;
  final String? error;
  final String contentType;
  final List<CastReceiver> receivers;
  final CastReceiver? selectedReceiver;
  final String? castPlayerState;

  CastRelayState copyWith({
    bool? isRunning,
    bool? loading,
    bool? casting,
    bool? scanning,
    String? relayUrl,
    String? subtitleVttUrl,
    String? upstreamUrl,
    String? browserUrl,
    String? browserCode,
    bool? browserConnected,
    bool? castingToBrowser,
    double? browserPositionSec,
    double? browserDurationSec,
    double? browserVolume,
    bool? browserBuffering,
    bool? ignoringBatteryOptimizations,
    String? error,
    bool clearError = false,
    bool clearUrls = false,
    String? contentType,
    List<CastReceiver>? receivers,
    CastReceiver? selectedReceiver,
    bool clearSelected = false,
    String? castPlayerState,
    bool clearCastState = false,
  }) {
    return CastRelayState(
      isRunning: isRunning ?? this.isRunning,
      loading: loading ?? this.loading,
      casting: casting ?? this.casting,
      scanning: scanning ?? this.scanning,
      relayUrl: clearUrls ? null : (relayUrl ?? this.relayUrl),
      subtitleVttUrl: clearUrls ? null : (subtitleVttUrl ?? this.subtitleVttUrl),
      upstreamUrl: clearUrls ? null : (upstreamUrl ?? this.upstreamUrl),
      browserUrl: clearUrls ? null : (browserUrl ?? this.browserUrl),
      browserCode: clearUrls ? null : (browserCode ?? this.browserCode),
      browserConnected: browserConnected ?? this.browserConnected,
      castingToBrowser: castingToBrowser ?? this.castingToBrowser,
      browserPositionSec: browserPositionSec ?? this.browserPositionSec,
      browserDurationSec: browserDurationSec ?? this.browserDurationSec,
      browserVolume: browserVolume ?? this.browserVolume,
      browserBuffering: browserBuffering ?? this.browserBuffering,
      ignoringBatteryOptimizations: ignoringBatteryOptimizations ?? this.ignoringBatteryOptimizations,
      error: clearError ? null : (error ?? this.error),
      contentType: contentType ?? this.contentType,
      receivers: receivers ?? this.receivers,
      selectedReceiver: clearSelected ? null : (selectedReceiver ?? this.selectedReceiver),
      castPlayerState: clearCastState ? null : (castPlayerState ?? this.castPlayerState),
    );
  }
}

final castRelayProvider = StateNotifierProvider<CastRelayNotifier, CastRelayState>((ref) {
  return CastRelayNotifier();
});

/// Serves media fetched over Tailscale/HTTPS from this device's LAN IP via
/// Chudder's [LocalMediaProxy], discovers Google Cast receivers (NSD + mDNS),
/// Amazon Fire TV / DIAL devices (SSDP), and DLNA/UPnP renderers (SSDP),
/// and casts directly with one tap via [CastV2Client], [DlnaClient], or the
/// zero-install LAN Browser Receiver.
class CastRelayNotifier extends StateNotifier<CastRelayState> {
  CastRelayNotifier() : super(const CastRelayState()) {
    _castClient.onPlayerStateChanged = (ps) {
      if (mounted) state = state.copyWith(castPlayerState: ps);
    };
    _castClient.onDisconnected = () {
      if (mounted) {
        state = state.copyWith(casting: false, clearCastState: true);
        unawaited(_stopCastRelayService());
      }
    };
    _proxy.onBrowserConnectedChanged = (connected) {
      if (!mounted) return;
      if (connected) {
        state = state.copyWith(
          browserConnected: true,
          casting: true,
          castingToBrowser: true,
          castPlayerState: 'PLAYING',
          clearError: true,
        );
        unawaited(_startCastRelayService(title: _activeTitle, isPlaying: true));
      } else {
        final wasBrowser = state.castingToBrowser;
        state = state.copyWith(
          browserConnected: false,
          castingToBrowser: false,
          casting: wasBrowser ? false : state.casting,
          clearCastState: wasBrowser,
          browserBuffering: false,
        );
        if (wasBrowser && !state.casting) {
          unawaited(_stopCastRelayService());
        }
      }
    };
    _proxy.onBrowserState = (payload) {
      if (!mounted) return;
      final isPlaying = payload['isPlaying'] == true;
      final buffering = payload['buffering'] == true;
      final pos = (payload['position'] as num?)?.toDouble() ?? state.browserPositionSec;
      final dur = (payload['duration'] as num?)?.toDouble() ?? state.browserDurationSec;
      final vol = (payload['volume'] as num?)?.toDouble() ?? state.browserVolume;
      final nextState = buffering ? 'BUFFERING' : (isPlaying ? 'PLAYING' : 'PAUSED');
      final changedPlaying = _lastBrowserIsPlaying != isPlaying;
      _lastBrowserIsPlaying = isPlaying;
      state = state.copyWith(
        browserPositionSec: pos,
        browserDurationSec: dur,
        browserVolume: vol.clamp(0.0, 1.0),
        browserBuffering: buffering,
        castPlayerState: state.castingToBrowser ? nextState : state.castPlayerState,
      );
      if (state.castingToBrowser && changedPlaying) {
        unawaited(_updateCastRelayService(isPlaying: isPlaying));
      }
    };
    if (Platform.isAndroid) {
      _discoveryChannel.setMethodCallHandler((call) async {
        if (call.method == 'onCastNotificationAction') {
          final action = call.arguments as String?;
          debugPrint('[CastDiscovery] Notification action: $action');
          if (action == 'play') {
            await castPlay();
          } else if (action == 'pause') {
            await castPause();
          } else if (action == 'stop') {
            await stopRelay();
          }
        }
      });
      unawaited(checkBatteryOptimization());
    }
  }

  static const MethodChannel _discoveryChannel = MethodChannel('com.cheesy.cracker/cast_discovery');
  String _activeTitle = 'Cracker Cast';
  bool? _lastBrowserIsPlaying;

  Future<bool> checkBatteryOptimization() async {
    if (!Platform.isAndroid) return true;
    try {
      final ignoring = await _discoveryChannel.invokeMethod<bool>('isIgnoringBatteryOptimizations');
      final result = ignoring ?? true;
      if (mounted) {
        state = state.copyWith(ignoringBatteryOptimizations: result);
      }
      return result;
    } catch (e) {
      debugPrint('[CastDiscovery] isIgnoringBatteryOptimizations failed: $e');
      return true;
    }
  }

  Future<void> requestBatteryOptimizationExemption() async {
    if (!Platform.isAndroid) return;
    try {
      await _discoveryChannel.invokeMethod<bool>('requestIgnoreBatteryOptimizations');
    } catch (e) {
      debugPrint('[CastDiscovery] requestIgnoreBatteryOptimizations failed: $e');
    }
  }

  Future<void> _startCastRelayService({String? title, bool isPlaying = true}) async {
    if (!Platform.isAndroid) return;
    if (title != null && title.trim().isNotEmpty) {
      _activeTitle = title.trim();
    }
    try {
      await _discoveryChannel.invokeMethod<bool>('startCastRelayService', {
        'title': _activeTitle,
        'isPlaying': isPlaying,
      });
    } catch (e) {
      debugPrint('[CastDiscovery] startCastRelayService failed: $e');
    }
  }

  Future<void> _updateCastRelayService({required bool isPlaying}) async {
    if (!Platform.isAndroid) return;
    try {
      await _discoveryChannel.invokeMethod<bool>('updateCastRelayService', {
        'title': _activeTitle,
        'isPlaying': isPlaying,
      });
    } catch (e) {
      debugPrint('[CastDiscovery] updateCastRelayService failed: $e');
    }
  }

  Future<void> _stopCastRelayService() async {
    if (!Platform.isAndroid) return;
    try {
      await _discoveryChannel.invokeMethod<bool>('stopCastRelayService');
    } catch (e) {
      debugPrint('[CastDiscovery] stopCastRelayService failed: $e');
    }
  }

  static const List<String> ssdpSearchTargets = [
    'urn:dial-multiscreen-org:service:dial:1',
    'urn:dial-multiscreen-org:device:dial:1',
    'urn:schemas-upnp-org:device:MediaRenderer:1',
    'ssdp:all',
  ];

  final LocalMediaProxy _proxy = LocalMediaProxy();
  final CastV2Client _castClient = CastV2Client();
  final DlnaClient _dlnaClient = DlnaClient();
  Timer? _scanTimer;
  Timer? _retryTimer;
  RawDatagramSocket? _mdnsSocket;
  RawDatagramSocket? _ssdpSocket;

  /// Parses a raw SSDP M-SEARCH response into a [CastReceiver].
  /// Returns `null` only for malformed responses or obvious router/gateway devices.
  static CastReceiver? parseSsdpResponse(String text, {String? remoteAddress}) {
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

    // Filter out non-media infrastructure returned by ssdp:all.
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
        combined.contains('upnp:rootdevice');

    if (!isDial && !isMediaRenderer && !combined.contains('roku') && !combined.contains('ecp')) {
      // Allow unknown responses with a valid LOCATION header so non-standard Fire TV / TV devices are not dropped.
      if (loc == null || loc.isEmpty) return null;
    }

    final port = (uri != null && uri.hasPort) ? uri.port : (isDial ? 8008 : 80);
    final serverToken = srv.isNotEmpty ? srv.split(' ').first : '';
    final defaultName = isDial
        ? (combined.contains('amazon') || combined.contains('fire') || combined.contains('aft')
            ? 'Amazon Fire TV ($host)'
            : 'DIAL Device ($host)')
        : '${serverToken.isNotEmpty ? serverToken : 'DLNA Renderer'} ($host)';

    return CastReceiver(
      name: defaultName,
      host: host,
      port: port,
      model: isDial ? 'DIAL / Fire TV' : 'DLNA / UPnP',
      manufacturer: (combined.contains('amazon') || combined.contains('fire') || combined.contains('aft'))
          ? 'Amazon'
          : null,
      kind: isDial ? CastReceiverKind.dial : CastReceiverKind.dlna,
      locationUrl: loc,
      searchTarget: st.isNotEmpty ? st : null,
    );
  }

  /// Opens Android's native Cast / Wireless Display (Miracast) settings page.
  Future<bool> openSystemCastSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _discoveryChannel.invokeMethod<bool>('openCastSettings');
      return ok == true;
    } catch (e) {
      debugPrint('[CastDiscovery] Failed to open system cast settings: $e');
      return false;
    }
  }

  @override
  void dispose() {
    _stopScan();
    unawaited(_stopCastRelayService());
    _dlnaClient.disconnect();
    _castClient.dispose();
    _proxy.stop();
    super.dispose();
  }

  void _stopScan() {
    _scanTimer?.cancel();
    _scanTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _mdnsSocket?.close();
    _mdnsSocket = null;
    _ssdpSocket?.close();
    _ssdpSocket = null;
  }

  Future<void> _enrichFromLocationXml(
    CastReceiver receiver,
    void Function(CastReceiver updated) onUpdated,
  ) async {
    final loc = receiver.locationUrl;
    if (loc == null || loc.isEmpty) return;
    final uri = Uri.tryParse(loc);
    if (uri == null) return;

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final req = await client.getUrl(uri);
      final resp = await req.close().timeout(const Duration(seconds: 2));
      if (resp.statusCode != HttpStatus.ok) {
        debugPrint('[CastDiscovery] XML fetch HTTP ${resp.statusCode} for $loc');
        return;
      }
      final xml = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 2));
      String? tag(String name) {
        final match = RegExp('<(?:[\\w-]+:)?$name[^>]*>([^<]+)</(?:[\\w-]+:)?$name>', caseSensitive: false)
            .firstMatch(xml);
        return match?.group(1)?.trim();
      }

      final friendlyName = tag('friendlyName');
      final manufacturer = tag('manufacturer');
      final modelName = tag('modelName');
      debugPrint(
        '[CastDiscovery] XML metadata ($loc): friendlyName=$friendlyName, manufacturer=$manufacturer, modelName=$modelName',
      );

      final isFireOrAmazon = [friendlyName, manufacturer, modelName, xml]
          .whereType<String>()
          .any((s) {
        final lower = s.toLowerCase();
        return lower.contains('amazon') || lower.contains('fire tv') || lower.contains('firestick') || lower.contains('aft');
      });

      final updated = receiver.copyWith(
        name: (friendlyName != null && friendlyName.isNotEmpty) ? friendlyName : receiver.name,
        manufacturer: (manufacturer != null && manufacturer.isNotEmpty)
            ? manufacturer
            : (isFireOrAmazon ? 'Amazon' : receiver.manufacturer),
        model: (modelName != null && modelName.isNotEmpty) ? modelName : receiver.model,
        kind: (receiver.kind == CastReceiverKind.dlna && isFireOrAmazon)
            ? CastReceiverKind.dial
            : receiver.kind,
      );
      onUpdated(updated);
    } catch (e) {
      debugPrint('[CastDiscovery] XML metadata fetch failed for $loc: $e');
    } finally {
      client.close(force: true);
    }
  }

  Future<({String? wifiLanIp, String? defaultNetworkIp, bool hasVpn, bool wifiBound})> _getNetworkInfo() async {
    if (!Platform.isAndroid) {
      return (wifiLanIp: null, defaultNetworkIp: null, hasVpn: false, wifiBound: false);
    }
    try {
      final raw = await _discoveryChannel.invokeMapMethod<String, dynamic>('getNetworkInfo');
      final wifiLanIp = raw?['wifiLanIp'] as String?;
      final defaultNetworkIp = raw?['defaultNetworkIp'] as String?;
      final hasVpn = raw?['hasVpn'] == true;
      final wifiBound = raw?['wifiBound'] == true;
      debugPrint(
        '[CastDiscovery] Network split: default/fetchIp=$defaultNetworkIp (vpn=$hasVpn), '
        'wifiLanIp=$wifiLanIp (wifiBound=$wifiBound)',
      );
      return (
        wifiLanIp: wifiLanIp,
        defaultNetworkIp: defaultNetworkIp,
        hasVpn: hasVpn,
        wifiBound: wifiBound,
      );
    } catch (e) {
      debugPrint('[CastDiscovery] getNetworkInfo failed: $e');
      return (wifiLanIp: null, defaultNetworkIp: null, hasVpn: false, wifiBound: false);
    }
  }

  /// Discovers Google Cast (`_googlecast._tcp.local`), Fire TV / DIAL
  /// (`urn:dial-multiscreen-org:service:dial:1`, `device:dial:1`), and
  /// DLNA/UPnP (`MediaRenderer:1`, `ssdp:all`) receivers in parallel.
  ///
  /// On Android, sockets are bound per-socket to the physical Wi-Fi `Network`
  /// (`TRANSPORT_WIFI` + `NET_CAPABILITY_NOT_VPN`) so Tailscale VPN stays active
  /// for remote media fetches.
  Future<void> scanReceivers({Duration timeout = const Duration(seconds: 5)}) async {
    _stopScan();
    state = state.copyWith(scanning: true);

    final found = <String, CastReceiver>{};
    final enrichedUrls = <String>{};
    final srvPorts = <String, int>{};
    final srvTargets = <String, String>{};
    final targetIps = <String, String>{};
    final txtNames = <String, String>{};
    final txtModels = <String, String>{};

    void rebuild() {
      for (final entry in srvTargets.entries) {
        final instance = entry.key;
        final target = entry.value;
        final ip = targetIps[target];
        if (ip == null) continue;
        final port = srvPorts[instance] ?? 8009;
        final name = txtNames[instance] ?? instance.split('.').first;
        final model = txtModels[instance];
        final receiver = CastReceiver(
          name: name,
          host: ip,
          port: port,
          model: model,
          kind: CastReceiverKind.googleCast,
        );
        found[receiver.id] = receiver;
      }
      if (mounted) {
        final list = found.values.toList()
          ..sort((a, b) => a.kind == b.kind ? a.name.compareTo(b.name) : a.kind.index.compareTo(b.kind.index));
        state = state.copyWith(receivers: list);
      }
    }

    void handleSsdpPacket(String text, String remoteIp, int remotePort) {
      debugPrint(
        '[CastDiscovery] SSDP raw response from $remoteIp:$remotePort:\n$text',
      );
      final receiver = parseSsdpResponse(text, remoteAddress: remoteIp);
      if (receiver == null) {
        debugPrint('[CastDiscovery] Ignored non-media SSDP response from $remoteIp');
        return;
      }

      // Preserve richer existing entry if we already enriched this host/port.
      final existing = found[receiver.id];
      if (existing == null) {
        found[receiver.id] = receiver;
        debugPrint(
          '[CastDiscovery] Added ${receiver.kindLabel} receiver: ${receiver.name} (${receiver.host}:${receiver.port})',
        );
        rebuild();
      } else if (existing.kind == CastReceiverKind.dlna && receiver.kind == CastReceiverKind.dial) {
        found[receiver.id] = receiver;
        rebuild();
      }

      final loc = receiver.locationUrl;
      if (loc != null && loc.isNotEmpty && enrichedUrls.add(loc)) {
        unawaited(_enrichFromLocationXml(receiver, (updated) {
          // Remove older dlna key if XML upgraded it to dial.
          if (updated.kind != receiver.kind) {
            found.remove(receiver.id);
          }
          found[updated.id] = updated;
          rebuild();
        }));
      }
    }

    if (Platform.isAndroid) {
      await _getNetworkInfo();
      final query = _buildMdnsPtrQuery('_googlecast._tcp.local');
      final timeoutMs = timeout.inMilliseconds;

      final ssdpFuture = _discoveryChannel.invokeListMethod<dynamic>('scanSsdpOnWifi', {
        'targets': ssdpSearchTargets,
        'timeoutMs': timeoutMs,
      }).then((items) {
        if (items == null) return;
        for (final item in items) {
          if (item is Map) {
            final raw = item['raw'] as String? ?? '';
            final remoteAddress = item['remoteAddress'] as String? ?? '';
            final remotePort = (item['remotePort'] as num?)?.toInt() ?? 1900;
            if (raw.isNotEmpty) {
              handleSsdpPacket(raw, remoteAddress, remotePort);
            }
          }
        }
      }).catchError((Object e) {
        debugPrint('[CastDiscovery] Android Wi-Fi SSDP scan error: $e');
      });

      final mdnsFuture = _discoveryChannel.invokeListMethod<dynamic>('scanMdnsOnWifi', {
        'queryBytes': query,
        'timeoutMs': timeoutMs,
      }).then((items) {
        if (items == null) return;
        for (final item in items) {
          if (item is Map) {
            final data = item['data'];
            final bytes = data is Uint8List
                ? data
                : (data is List ? Uint8List.fromList(data.cast<int>()) : null);
            if (bytes != null && bytes.length >= 12) {
              _parseMdnsPacket(bytes, srvPorts, srvTargets, targetIps, txtNames, txtModels);
              rebuild();
            }
          }
        }
      }).catchError((Object e) {
        debugPrint('[CastDiscovery] Android Wi-Fi mDNS scan error: $e');
      });

      final nsdFuture = _discoveryChannel.invokeListMethod<dynamic>('scanNsdOnWifi', {
        'timeoutMs': timeoutMs,
      }).then((items) {
        if (items == null) return;
        for (final item in items) {
          if (item is Map) {
            final host = (item['host'] as String?)?.trim() ?? '';
            if (host.isEmpty) continue;
            final port = (item['port'] as num?)?.toInt() ?? 8009;
            final name = (item['name'] as String?)?.trim();
            final model = (item['model'] as String?)?.trim();
            final receiver = CastReceiver(
              name: (name != null && name.isNotEmpty) ? name : 'Google Cast ($host)',
              host: host,
              port: port,
              model: model,
              kind: CastReceiverKind.googleCast,
            );
            found[receiver.id] = receiver;
            debugPrint('[CastDiscovery] NSD found Google Cast: ${receiver.name} ($host:$port)');
            rebuild();
          }
        }
      }).catchError((Object e) {
        debugPrint('[CastDiscovery] Android NSD scan error: $e');
      });

      await Future.wait([ssdpFuture, mdnsFuture, nsdFuture]);
      if (mounted) state = state.copyWith(scanning: false);
      return;
    }

    // Non-Android fallback: pure-Dart RawDatagramSocket mDNS + SSDP scan.
    // 1. mDNS scan for Google Cast / Android TV / Chromecast
    try {
      final mdnsAddr = InternetAddress('224.0.0.251');
      final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0, reuseAddress: true);
      _mdnsSocket = socket;
      socket.multicastLoopback = false;
      socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket.receive();
        if (dg == null || dg.data.length < 12) return;
        debugPrint('[CastDiscovery] mDNS packet (${dg.data.length} bytes) from ${dg.address.address}:${dg.port}');
        _parseMdnsPacket(dg.data, srvPorts, srvTargets, targetIps, txtNames, txtModels);
        rebuild();
      });

      final query = _buildMdnsPtrQuery('_googlecast._tcp.local');
      socket.send(query, mdnsAddr, 5353);
      debugPrint('[CastDiscovery] Sent mDNS PTR query for _googlecast._tcp.local');
      Timer(const Duration(milliseconds: 600), () {
        if (_mdnsSocket != null) {
          try {
            _mdnsSocket!.send(query, mdnsAddr, 5353);
          } catch (e) {
            debugPrint('[CastDiscovery] mDNS retry error: $e');
          }
        }
      });
    } catch (e) {
      debugPrint('[CastDiscovery] mDNS socket error: $e');
    }

    // 2. SSDP scan for Amazon Fire TV / DIAL & DLNA / UPnP MediaRenderers
    try {
      final ssdpAddr = InternetAddress('239.255.255.250');
      final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0, reuseAddress: true);
      _ssdpSocket = socket;
      socket.broadcastEnabled = true;
      socket.multicastLoopback = false;
      socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket.receive();
        if (dg == null) return;
        final text = utf8.decode(dg.data, allowMalformed: true);
        handleSsdpPacket(text, dg.address.address, dg.port);
      });

      void sendSsdpBurst() {
        final s = _ssdpSocket;
        if (s == null) return;
        for (final st in ssdpSearchTargets) {
          final query = 'M-SEARCH * HTTP/1.1\r\n'
              'HOST: 239.255.255.250:1900\r\n'
              'MAN: "ssdp:discover"\r\n'
              'MX: 2\r\n'
              'ST: $st\r\n\r\n';
          try {
            s.send(utf8.encode(query), ssdpAddr, 1900);
            debugPrint('[CastDiscovery] Sent SSDP M-SEARCH ST=$st');
          } catch (e) {
            debugPrint('[CastDiscovery] SSDP send error for ST=$st: $e');
          }
        }
      }

      sendSsdpBurst();
      _retryTimer = Timer(const Duration(milliseconds: 700), sendSsdpBurst);
    } catch (e) {
      debugPrint('[CastDiscovery] SSDP socket error: $e');
    }

    _scanTimer = Timer(timeout, () {
      _stopScan();
      if (mounted) state = state.copyWith(scanning: false);
    });
  }

  Future<String?> startRelay({
    required String upstreamUrl,
    String? title,
    String? subtitleUpstreamUrl,
    String? rendererHost,
    int? rendererPort,
  }) async {
    final trimmed = upstreamUrl.trim();
    if (trimmed.isEmpty) {
      state = state.copyWith(error: 'Please enter a valid stream URL.');
      return null;
    }
    if (title != null && title.trim().isNotEmpty) {
      _activeTitle = title.trim();
    }
    _proxy.setBrowserTitle(_activeTitle);
    state = state.copyWith(loading: true, clearError: true);
    _proxy.subtitleUpstreamUrl =
        subtitleUpstreamUrl?.trim().isNotEmpty == true ? subtitleUpstreamUrl!.trim() : null;
    try {
      final netInfo = await _getNetworkInfo();
      final url = await _proxy.start(
        trimmed,
        rendererHost: rendererHost?.trim().isNotEmpty == true ? rendererHost!.trim() : null,
        rendererPort: rendererPort,
        preferredLanIp: netInfo.wifiLanIp,
      );
      if (url == null) {
        state = state.copyWith(
          loading: false,
          error: 'No non-VPN LAN IP address found (192.168.x.x / 10.x.x.x / 172.16–31.x.x). Connect to Wi-Fi on the same network as your receiver.',
        );
        return null;
      }
      debugPrint(
        '[CastDiscovery] Relay ready: advertisedUrl=$url (wifiLanIp=${netInfo.wifiLanIp}, '
        'default/fetchIp=${netInfo.defaultNetworkIp})',
      );
      final vttUrl = _proxy.subtitleUpstreamUrl != null ? _proxy.vttUrlFor(Uri.parse(url)) : null;
      final browserUrl = _proxy.browserUrl;
      final browserCode = _proxy.browserCode.isNotEmpty ? _proxy.browserCode : null;
      state = state.copyWith(
        isRunning: true,
        loading: false,
        relayUrl: url,
        subtitleVttUrl: vttUrl,
        upstreamUrl: trimmed,
        browserUrl: browserUrl,
        browserCode: browserCode,
        contentType: _proxy.contentType,
      );
      if (_proxy.hasBrowserClient) {
        _proxy.sendBrowserCommand(
          'load',
          url: url,
          title: _activeTitle,
          subtitleUrl: vttUrl,
        );
        unawaited(_startCastRelayService(title: _activeTitle, isPlaying: true));
      } else if (state.casting) {
        unawaited(_startCastRelayService(title: _activeTitle, isPlaying: state.castPlayerState != 'PAUSED'));
      }
      return url;
    } catch (e) {
      state = state.copyWith(
        loading: false,
        error: 'Failed to start Cast relay server: $e',
      );
      return null;
    }
  }

  /// Prepares the LAN-only Browser/Laptop receiver URL and 6-digit code.
  Future<String?> startBrowserCast({
    required String upstreamUrl,
    String title = 'Cracker Stream',
    String? subtitleUpstreamUrl,
  }) async {
    final relayUrl = await startRelay(
      upstreamUrl: upstreamUrl,
      title: title,
      subtitleUpstreamUrl: subtitleUpstreamUrl,
    );
    if (relayUrl == null) return null;
    return state.browserUrl;
  }

  /// True one-tap Cast: starts LocalMediaProxy on the physical Wi-Fi LAN,
  /// then casts via CastV2 TLS (Google Cast) or DLNA `AVTransport:1` SOAP
  /// (Smart TVs / DLNA renderers / Fire TV devices exposing UPnP).
  Future<bool> castToReceiver(
    CastReceiver receiver, {
    required String upstreamUrl,
    String title = 'Cracker Stream',
    String? subtitleUpstreamUrl,
  }) async {
    _activeTitle = title.trim().isNotEmpty ? title.trim() : 'Cracker Cast';
    state = state.copyWith(
      selectedReceiver: receiver,
      castingToBrowser: false,
      loading: true,
      clearError: true,
    );

    final relayUrl = await startRelay(
      upstreamUrl: upstreamUrl,
      title: title,
      subtitleUpstreamUrl: subtitleUpstreamUrl,
      rendererHost: receiver.host,
      rendererPort: receiver.port,
    );
    if (relayUrl == null) return false;

    if (receiver.kind == CastReceiverKind.googleCast) {
      _dlnaClient.disconnect();
      try {
        await _castClient.connect(receiver.host, port: receiver.port);
        await _castClient.loadMedia(
          mediaUrl: relayUrl,
          contentType: state.contentType,
          title: title,
          subtitleVttUrl: state.subtitleVttUrl,
        );
        state = state.copyWith(
          loading: false,
          casting: true,
          castingToBrowser: false,
          castPlayerState: state.castPlayerState ?? 'PLAYING',
        );
        unawaited(_startCastRelayService(title: title, isPlaying: true));
        return true;
      } catch (e) {
        state = state.copyWith(
          loading: false,
          casting: false,
          error: 'Could not connect to ${receiver.name} (${receiver.host}:${receiver.port}): $e',
        );
        return false;
      }
    }

    // DLNA (and DIAL/Fire TV if it exposes an AVTransport:1 controlURL).
    final loc = receiver.locationUrl;
    if (loc != null && loc.isNotEmpty) {
      try {
        final controlUrl = await _dlnaClient.resolveControlUrl(loc);
        if (controlUrl != null) {
          await _castClient.disconnect();
          await _dlnaClient.loadAndPlay(
            controlUrl: controlUrl,
            mediaUrl: relayUrl,
            title: title,
            contentType: state.contentType,
          );
          state = state.copyWith(
            loading: false,
            casting: true,
            castingToBrowser: false,
            castPlayerState: 'PLAYING',
          );
          unawaited(_startCastRelayService(title: title, isPlaying: true));
          return true;
        }
      } catch (e) {
        state = state.copyWith(
          loading: false,
          casting: false,
          error: 'DLNA cast to ${receiver.name} failed: $e',
        );
        return false;
      }
    }

    // Explicit inline error instead of silently falling back to screen mirroring.
    state = state.copyWith(
      loading: false,
      casting: false,
      error: '${receiver.name} does not expose a direct Cast/DLNA playback endpoint (DIAL / Mirror Only). '
          'Use the Laptop / Web Browser receiver above or copy the LAN relay URL.',
    );
    return false;
  }

  Future<void> castPlay() async {
    if (state.castingToBrowser && _proxy.hasBrowserClient) {
      _proxy.sendBrowserCommand('play');
      if (mounted) state = state.copyWith(castPlayerState: 'PLAYING');
      unawaited(_updateCastRelayService(isPlaying: true));
      return;
    }
    if (_dlnaClient.isConnected) {
      await _dlnaClient.play();
      if (mounted) state = state.copyWith(castPlayerState: 'PLAYING');
      unawaited(_updateCastRelayService(isPlaying: true));
      return;
    }
    await _castClient.play();
    if (mounted) state = state.copyWith(castPlayerState: 'PLAYING');
    unawaited(_updateCastRelayService(isPlaying: true));
  }

  Future<void> castPause() async {
    if (state.castingToBrowser && _proxy.hasBrowserClient) {
      _proxy.sendBrowserCommand('pause');
      if (mounted) state = state.copyWith(castPlayerState: 'PAUSED');
      unawaited(_updateCastRelayService(isPlaying: false));
      return;
    }
    if (_dlnaClient.isConnected) {
      await _dlnaClient.pause();
      if (mounted) state = state.copyWith(castPlayerState: 'PAUSED');
      unawaited(_updateCastRelayService(isPlaying: false));
      return;
    }
    await _castClient.pause();
    if (mounted) state = state.copyWith(castPlayerState: 'PAUSED');
    unawaited(_updateCastRelayService(isPlaying: false));
  }

  Future<void> castSeek(double seconds) async {
    final target = seconds < 0 ? 0.0 : seconds;
    if (state.castingToBrowser && _proxy.hasBrowserClient) {
      _proxy.sendBrowserCommand('seek', value: target);
      if (mounted) state = state.copyWith(browserPositionSec: target);
      return;
    }
    if (_castClient.isConnected) {
      await _castClient.seek(target);
    }
  }

  Future<void> castSetVolume(double volume) async {
    final clamped = volume.clamp(0.0, 1.0);
    if (state.castingToBrowser && _proxy.hasBrowserClient) {
      _proxy.sendBrowserCommand('volume', value: clamped);
      if (mounted) state = state.copyWith(browserVolume: clamped);
      return;
    }
    if (_castClient.isConnected) {
      await _castClient.setVolume(clamped);
      if (mounted) state = state.copyWith(browserVolume: clamped);
    }
  }

  Future<void> castStop() async {
    if (state.castingToBrowser && _proxy.hasBrowserClient) {
      _proxy.sendBrowserCommand('stop');
    } else if (_dlnaClient.isConnected) {
      await _dlnaClient.stop();
    } else {
      await _castClient.stop();
    }
    if (mounted) state = state.copyWith(castPlayerState: 'IDLE');
    unawaited(_updateCastRelayService(isPlaying: false));
  }

  Future<void> castDisconnect() async {
    if (state.castingToBrowser && _proxy.hasBrowserClient) {
      _proxy.sendBrowserCommand('stop');
    }
    _dlnaClient.disconnect();
    await _castClient.disconnect();
    unawaited(_stopCastRelayService());
    if (mounted) {
      state = state.copyWith(
        casting: false,
        castingToBrowser: false,
        clearCastState: true,
        clearSelected: true,
      );
    }
  }

  Future<void> stopRelay() async {
    _dlnaClient.disconnect();
    await _castClient.disconnect();
    await _proxy.stop();
    unawaited(_stopCastRelayService());
    state = CastRelayState(
      receivers: state.receivers,
      scanning: state.scanning,
      ignoringBatteryOptimizations: state.ignoringBatteryOptimizations,
    );
  }

  Uint8List _buildMdnsPtrQuery(String name) {
    final bytes = BytesBuilder();
    bytes.add([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    for (final label in name.split('.')) {
      bytes.addByte(label.length);
      bytes.add(utf8.encode(label));
    }
    bytes.addByte(0);
    bytes.add([0, 12]); // PTR
    bytes.add([0, 1]); // IN
    return bytes.toBytes();
  }

  void _parseMdnsPacket(
    Uint8List data,
    Map<String, int> srvPorts,
    Map<String, String> srvTargets,
    Map<String, String> targetIps,
    Map<String, String> txtNames,
    Map<String, String> txtModels,
  ) {
    try {
      final bd = ByteData.sublistView(data);
      final qdCount = bd.getUint16(4);
      final anCount = bd.getUint16(6);
      final nsCount = bd.getUint16(8);
      final arCount = bd.getUint16(10);
      var offset = 12;

      for (var i = 0; i < qdCount; i++) {
        final r = _readDnsName(data, offset);
        offset = r.$2 + 4;
      }

      final totalRecords = anCount + nsCount + arCount;
      for (var i = 0; i < totalRecords; i++) {
        if (offset >= data.length) break;
        final nameRes = _readDnsName(data, offset);
        final name = nameRes.$1;
        offset = nameRes.$2;
        if (offset + 10 > data.length) break;
        final type = bd.getUint16(offset);
        final rdLen = bd.getUint16(offset + 8);
        offset += 10;
        if (offset + rdLen > data.length) break;

        if (type == 1 && rdLen == 4) {
          final ip = '${data[offset]}.${data[offset + 1]}.${data[offset + 2]}.${data[offset + 3]}';
          targetIps[name] = ip;
        } else if (type == 33 && rdLen >= 6) {
          final port = bd.getUint16(offset + 4);
          final target = _readDnsName(data, offset + 6).$1;
          srvPorts[name] = port;
          srvTargets[name] = target;
        } else if (type == 16) {
          var tOff = offset;
          final end = offset + rdLen;
          while (tOff < end) {
            final len = data[tOff++];
            if (len == 0 || tOff + len > end) break;
            final entry = utf8.decode(data.sublist(tOff, tOff + len), allowMalformed: true);
            tOff += len;
            if (entry.startsWith('fn=')) {
              txtNames[name] = entry.substring(3);
            } else if (entry.startsWith('md=')) {
              txtModels[name] = entry.substring(3);
            }
          }
        }
        offset += rdLen;
      }
    } catch (_) {}
  }

  (String, int) _readDnsName(Uint8List data, int offset) {
    final labels = <String>[];
    var jumped = false;
    var nextOffset = offset;
    var guard = 0;

    while (offset < data.length && guard++ < 64) {
      final len = data[offset];
      if (len == 0) {
        if (!jumped) nextOffset = offset + 1;
        break;
      }
      if ((len & 0xC0) == 0xC0) {
        if (offset + 1 >= data.length) break;
        final ptr = ((len & 0x3F) << 8) | data[offset + 1];
        if (!jumped) nextOffset = offset + 2;
        jumped = true;
        offset = ptr;
        continue;
      }
      offset++;
      if (offset + len > data.length) break;
      labels.add(utf8.decode(data.sublist(offset, offset + len), allowMalformed: true));
      offset += len;
    }
    return (labels.join('.'), nextOffset);
  }
}
