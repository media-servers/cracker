import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/providers/cast/cast_v2_client.dart';
import 'package:fladder/wrappers/players/local_media_proxy.dart';

enum CastReceiverKind { googleCast, dlna }

class CastReceiver {
  const CastReceiver({
    required this.name,
    required this.host,
    this.port = 8009,
    this.model,
    this.kind = CastReceiverKind.googleCast,
    this.locationUrl,
  });

  final String name;
  final String host;
  final int port;
  final String? model;
  final CastReceiverKind kind;
  final String? locationUrl;

  bool get supportsOneTapCast => kind == CastReceiverKind.googleCast;
  String get id => '${kind.name}:$host:$port';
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
/// Chudder's [LocalMediaProxy], discovers Google Cast receivers (mDNS) and
/// DLNA/UPnP renderers (SSDP), and casts directly with one tap via [CastV2Client].
class CastRelayNotifier extends StateNotifier<CastRelayState> {
  CastRelayNotifier() : super(const CastRelayState()) {
    _castClient.onPlayerStateChanged = (ps) {
      if (mounted) state = state.copyWith(castPlayerState: ps);
    };
    _castClient.onDisconnected = () {
      if (mounted) {
        state = state.copyWith(casting: false, clearCastState: true);
      }
    };
  }

  final LocalMediaProxy _proxy = LocalMediaProxy();
  final CastV2Client _castClient = CastV2Client();
  Timer? _scanTimer;
  RawDatagramSocket? _mdnsSocket;
  RawDatagramSocket? _ssdpSocket;

  @override
  void dispose() {
    _stopScan();
    _castClient.dispose();
    _proxy.stop();
    super.dispose();
  }

  void _stopScan() {
    _scanTimer?.cancel();
    _scanTimer = null;
    _mdnsSocket?.close();
    _mdnsSocket = null;
    _ssdpSocket?.close();
    _ssdpSocket = null;
  }

  /// Discovers Google Cast (`_googlecast._tcp.local`) and DLNA/UPnP
  /// (`urn:schemas-upnp-org:device:MediaRenderer:1`) receivers in parallel.
  Future<void> scanReceivers({Duration timeout = const Duration(seconds: 4)}) async {
    _stopScan();
    state = state.copyWith(scanning: true);

    final found = <String, CastReceiver>{};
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
        _parseMdnsPacket(dg.data, srvPorts, srvTargets, targetIps, txtNames, txtModels);
        rebuild();
      });

      final query = _buildMdnsPtrQuery('_googlecast._tcp.local');
      socket.send(query, mdnsAddr, 5353);
      Timer(const Duration(milliseconds: 600), () {
        if (_mdnsSocket != null) {
          try {
            _mdnsSocket!.send(query, mdnsAddr, 5353);
          } catch (_) {}
        }
      });
    } catch (_) {}

    // 2. SSDP scan for DLNA / UPnP MediaRenderers (smart TVs, Fire TV receiver apps)
    try {
      final ssdpAddr = InternetAddress('239.255.255.250');
      final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0, reuseAddress: true);
      _ssdpSocket = socket;
      socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket.receive();
        if (dg == null) return;
        final text = utf8.decode(dg.data, allowMalformed: true);
        final locMatch = RegExp(r'^LOCATION:\s*(.+)$', multiLine: true, caseSensitive: false).firstMatch(text);
        final srvMatch = RegExp(r'^SERVER:\s*(.+)$', multiLine: true, caseSensitive: false).firstMatch(text);
        final loc = locMatch?.group(1)?.trim();
        final uri = loc != null ? Uri.tryParse(loc) : null;
        if (uri == null || uri.host.isEmpty) return;
        final serverLabel = srvMatch?.group(1)?.trim().split(' ').first ?? 'DLNA Renderer';
        final receiver = CastReceiver(
          name: '$serverLabel (${uri.host})',
          host: uri.host,
          port: uri.hasPort ? uri.port : 80,
          model: 'DLNA / UPnP',
          kind: CastReceiverKind.dlna,
          locationUrl: loc,
        );
        found[receiver.id] = receiver;
        rebuild();
      });

      const ssdpQuery = 'M-SEARCH * HTTP/1.1\r\n'
          'HOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 2\r\n'
          'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n';
      socket.send(utf8.encode(ssdpQuery), ssdpAddr, 1900);
    } catch (_) {}

    _scanTimer = Timer(timeout, () {
      _stopScan();
      if (mounted) state = state.copyWith(scanning: false);
    });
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

  /// True one-tap Cast: starts LocalMediaProxy on the receiver's subnet,
  /// connects via CastV2 TLS (port 8009), launches Default Media Receiver,
  /// and begins playback immediately.
  Future<bool> castToReceiver(
    CastReceiver receiver, {
    required String upstreamUrl,
    String title = 'Cracker Stream',
    String? subtitleUpstreamUrl,
  }) async {
    state = state.copyWith(
      selectedReceiver: receiver,
      loading: true,
      clearError: true,
    );

    final relayUrl = await startRelay(
      upstreamUrl: upstreamUrl,
      subtitleUpstreamUrl: subtitleUpstreamUrl,
      rendererHost: receiver.host,
      rendererPort: receiver.port,
    );
    if (relayUrl == null) return false;

    if (!receiver.supportsOneTapCast) {
      // DLNA receivers can use the generated LAN relay URL directly.
      state = state.copyWith(loading: false);
      return true;
    }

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
        castPlayerState: state.castPlayerState ?? 'PLAYING',
      );
      return true;
    } catch (e) {
      state = state.copyWith(
        loading: false,
        casting: false,
        error: 'Cast to ${receiver.name} failed: $e',
      );
      return false;
    }
  }

  Future<void> castPlay() => _castClient.play();
  Future<void> castPause() => _castClient.pause();
  Future<void> castStop() async {
    await _castClient.stop();
    if (mounted) state = state.copyWith(castPlayerState: 'IDLE');
  }

  Future<void> castDisconnect() async {
    await _castClient.disconnect();
    if (mounted) state = state.copyWith(casting: false, clearCastState: true, clearSelected: true);
  }

  Future<void> stopRelay() async {
    await _castClient.disconnect();
    await _proxy.stop();
    state = CastRelayState(receivers: state.receivers, scanning: state.scanning);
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
