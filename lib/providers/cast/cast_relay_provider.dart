import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/wrappers/players/local_media_proxy.dart';

class CastReceiver {
  const CastReceiver({
    required this.name,
    required this.host,
    this.port = 8009,
    this.model,
  });

  final String name;
  final String host;
  final int port;
  final String? model;

  String get id => '$host:$port';
}

class CastRelayState {
  const CastRelayState({
    this.isRunning = false,
    this.loading = false,
    this.scanning = false,
    this.relayUrl,
    this.subtitleVttUrl,
    this.upstreamUrl,
    this.error,
    this.contentType = 'video/mp4',
    this.receivers = const [],
    this.selectedReceiver,
  });

  final bool isRunning;
  final bool loading;
  final bool scanning;
  final String? relayUrl;
  final String? subtitleVttUrl;
  final String? upstreamUrl;
  final String? error;
  final String contentType;
  final List<CastReceiver> receivers;
  final CastReceiver? selectedReceiver;

  CastRelayState copyWith({
    bool? isRunning,
    bool? loading,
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
  }) {
    return CastRelayState(
      isRunning: isRunning ?? this.isRunning,
      loading: loading ?? this.loading,
      scanning: scanning ?? this.scanning,
      relayUrl: clearUrls ? null : (relayUrl ?? this.relayUrl),
      subtitleVttUrl: clearUrls ? null : (subtitleVttUrl ?? this.subtitleVttUrl),
      upstreamUrl: clearUrls ? null : (upstreamUrl ?? this.upstreamUrl),
      error: clearError ? null : (error ?? this.error),
      contentType: contentType ?? this.contentType,
      receivers: receivers ?? this.receivers,
      selectedReceiver: selectedReceiver ?? this.selectedReceiver,
    );
  }
}

final castRelayProvider = StateNotifierProvider<CastRelayNotifier, CastRelayState>((ref) {
  return CastRelayNotifier();
});

/// Serves media fetched over Tailscale/HTTPS from this device's LAN IP via
/// Chudder's [LocalMediaProxy], and discovers Google Cast receivers on the LAN
/// via pure-Dart mDNS (`_googlecast._tcp.local`).
class CastRelayNotifier extends StateNotifier<CastRelayState> {
  CastRelayNotifier() : super(const CastRelayState());

  final LocalMediaProxy _proxy = LocalMediaProxy();
  Timer? _scanTimer;
  RawDatagramSocket? _scanSocket;

  @override
  void dispose() {
    _stopScan();
    _proxy.stop();
    super.dispose();
  }

  void _stopScan() {
    _scanTimer?.cancel();
    _scanTimer = null;
    _scanSocket?.close();
    _scanSocket = null;
  }

  /// Sends an mDNS PTR query for `_googlecast._tcp.local` and parses A/SRV/TXT
  /// records to discover nearby Google Cast / Chromecast receivers on LAN.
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
      final list = <CastReceiver>[];
      for (final entry in srvTargets.entries) {
        final instance = entry.key;
        final target = entry.value;
        final ip = targetIps[target];
        if (ip == null) continue;
        final port = srvPorts[instance] ?? 8009;
        final name = txtNames[instance] ?? instance.split('.').first;
        final model = txtModels[instance];
        final receiver = CastReceiver(name: name, host: ip, port: port, model: model);
        found[receiver.id] = receiver;
      }
      if (mounted) {
        list.addAll(found.values);
        state = state.copyWith(receivers: list);
      }
    }

    try {
      final mdnsAddr = InternetAddress('224.0.0.251');
      final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0, reuseAddress: true);
      _scanSocket = socket;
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
      // Send a second burst shortly after to survive UDP packet loss on Wi-Fi.
      Timer(const Duration(milliseconds: 600), () {
        if (_scanSocket != null) {
          try {
            _scanSocket!.send(query, mdnsAddr, 5353);
          } catch (_) {}
        }
      });

      _scanTimer = Timer(timeout, () {
        _stopScan();
        if (mounted) state = state.copyWith(scanning: false);
      });
    } catch (_) {
      _stopScan();
      if (mounted) state = state.copyWith(scanning: false);
    }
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

  Future<String?> selectReceiver(CastReceiver receiver, {required String upstreamUrl}) async {
    state = state.copyWith(selectedReceiver: receiver);
    return startRelay(
      upstreamUrl: upstreamUrl,
      rendererHost: receiver.host,
      rendererPort: receiver.port,
    );
  }

  Future<void> stopRelay() async {
    await _proxy.stop();
    state = CastRelayState(receivers: state.receivers, scanning: state.scanning);
  }

  Uint8List _buildMdnsPtrQuery(String name) {
    final bytes = BytesBuilder();
    // DNS Header: ID=0, Flags=0, QDCOUNT=1, AN=NS=AR=0
    bytes.add([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    for (final label in name.split('.')) {
      bytes.addByte(label.length);
      bytes.add(utf8.encode(label));
    }
    bytes.addByte(0); // root terminator
    bytes.add([0, 12]); // QTYPE = PTR (12)
    bytes.add([0, 1]); // QCLASS = IN (1)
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
          // A record (IPv4)
          final ip = '${data[offset]}.${data[offset + 1]}.${data[offset + 2]}.${data[offset + 3]}';
          targetIps[name] = ip;
        } else if (type == 33 && rdLen >= 6) {
          // SRV record
          final port = bd.getUint16(offset + 4);
          final target = _readDnsName(data, offset + 6).$1;
          srvPorts[name] = port;
          srvTargets[name] = target;
        } else if (type == 16) {
          // TXT record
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
