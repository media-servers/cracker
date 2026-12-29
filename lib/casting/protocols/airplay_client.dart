import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Clean AirPlay 2 HTTP/RTSP interface & pairing credentials store.
/// Uses `_airplay._tcp.` NSD discovery and standard AirPlay `/play` + `/scrub` +
/// `/rate` + `/stop` HTTP endpoints on port 7000.
class AirPlayClient {
  String? _host;
  int _port = 7000;
  final Map<String, String> _credentialsStore = {};

  bool get isConnected => _host != null;

  bool hasCredentials(String host) => _credentialsStore.containsKey(host);

  void storePairingPin(String host, String pin) {
    _credentialsStore[host] = pin;
  }

  Future<void> playUrl({
    required String host,
    int port = 7000,
    required String mediaUrl,
    double startPosition = 0,
  }) async {
    _host = host;
    _port = port;
    final body = 'Content-Location: $mediaUrl\nStart-Position: $startPosition\n';
    await _post('/play', body: body, contentType: 'text/parameters');
  }

  Future<void> setRate(double rate) async {
    if (_host == null) return;
    await _post('/rate?value=$rate');
  }

  Future<void> seek(double seconds) async {
    if (_host == null) return;
    await _post('/scrub?position=${seconds.clamp(0.0, double.infinity)}');
  }

  Future<void> stop() async {
    if (_host == null) return;
    await _post('/stop');
  }

  void disconnect() {
    _host = null;
  }

  Future<void> _post(String path, {String? body, String? contentType}) async {
    final host = _host;
    if (host == null) return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final uri = Uri.parse('http://$host:$_port$path');
      final req = await client.postUrl(uri);
      req.headers.set('User-Agent', 'MediaControl/1.0');
      if (contentType != null) req.headers.set(HttpHeaders.contentTypeHeader, contentType);
      if (body != null) req.add(utf8.encode(body));
      final resp = await req.close().timeout(const Duration(seconds: 4));
      await resp.drain();
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        throw HttpException('AirPlay pairing required (HTTP ${resp.statusCode})', uri: uri);
      }
      debugPrint('[Go2Tv.AirPlay] POST $path -> HTTP ${resp.statusCode}');
    } finally {
      client.close(force: true);
    }
  }
}
