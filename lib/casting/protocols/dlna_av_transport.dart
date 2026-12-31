import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Full `go2tv` DLNA / UPnP (`AVTransport:1` + `RenderingControl:1`) SOAP client:
/// `SetAVTransportURI`, `SetNextAVTransportURI` (gapless), `Play`, `Pause`,
/// `Stop`, `Seek`, `GetPositionInfo`, `SetVolume`, and `SetMute`.
class DlnaAvTransportClient {
  static const String _avTransportNs = 'urn:schemas-upnp-org:service:AVTransport:1';
  static const String _renderingControlNs = 'urn:schemas-upnp-org:service:RenderingControl:1';
  static const String _dlnaFeatures = 'DLNA.ORG_OP=01;DLNA.ORG_FLAGS=01700000000000000000000000000000';

  String? _controlUrl;
  String? _renderingControlUrl;
  bool get isConnected => _controlUrl != null;

  static String? parseServiceControlUrl(String xml, Uri baseUri, String serviceMarker) {
    final services = RegExp(
      r'<service\b[^>]*>([\s\S]*?)</service>',
      caseSensitive: false,
    ).allMatches(xml);

    for (final match in services) {
      final block = match.group(1) ?? '';
      if (!block.toLowerCase().contains(serviceMarker.toLowerCase())) continue;
      final ctrlMatch = RegExp(
        r'<controlURL\b[^>]*>([^<]+)</controlURL>',
        caseSensitive: false,
      ).firstMatch(block);
      final rawUrl = ctrlMatch?.group(1)?.trim();
      if (rawUrl == null || rawUrl.isEmpty) continue;
      return baseUri.resolve(rawUrl).toString();
    }
    return null;
  }

  Future<({String? avTransportUrl, String? renderingControlUrl})> resolveServices(String locationUrl) async {
    final uri = Uri.tryParse(locationUrl);
    if (uri == null) return (avTransportUrl: null, renderingControlUrl: null);

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final req = await client.getUrl(uri);
      final resp = await req.close().timeout(const Duration(seconds: 3));
      if (resp.statusCode != HttpStatus.ok) {
        return (avTransportUrl: null, renderingControlUrl: null);
      }
      final xml = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 3));
      return (
        avTransportUrl: parseServiceControlUrl(xml, uri, 'avtransport:1'),
        renderingControlUrl: parseServiceControlUrl(xml, uri, 'renderingcontrol:1'),
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<void> loadAndPlay({
    required String controlUrl,
    String? renderingControlUrl,
    required String mediaUrl,
    required String title,
    String contentType = 'video/mp4',
  }) async {
    _controlUrl = controlUrl;
    _renderingControlUrl = renderingControlUrl;
    try {
      await stop();
    } catch (_) {}
    final didl = _buildDidlMetadata(mediaUrl: mediaUrl, title: title, contentType: contentType);
    await _sendSoap(
      url: controlUrl,
      namespace: _avTransportNs,
      action: 'SetAVTransportURI',
      bodyXml: '<u:SetAVTransportURI xmlns:u="$_avTransportNs">'
          '<InstanceID>0</InstanceID>'
          '<CurrentURI>${_xmlEscape(mediaUrl)}</CurrentURI>'
          '<CurrentURIMetaData>${_xmlEscape(didl)}</CurrentURIMetaData>'
          '</u:SetAVTransportURI>',
    );
    await play();
  }

  /// Pre-queues the next track for DLNA Gapless Playback.
  Future<void> setNextUri({
    required String mediaUrl,
    required String title,
    String contentType = 'video/mp4',
  }) async {
    final url = _controlUrl;
    if (url == null) return;
    final didl = _buildDidlMetadata(mediaUrl: mediaUrl, title: title, contentType: contentType);
    await _sendSoap(
      url: url,
      namespace: _avTransportNs,
      action: 'SetNextAVTransportURI',
      bodyXml: '<u:SetNextAVTransportURI xmlns:u="$_avTransportNs">'
          '<InstanceID>0</InstanceID>'
          '<NextURI>${_xmlEscape(mediaUrl)}</NextURI>'
          '<NextURIMetaData>${_xmlEscape(didl)}</NextURIMetaData>'
          '</u:SetNextAVTransportURI>',
    );
  }

  Future<void> play() async {
    final url = _controlUrl;
    if (url == null) return;
    await _sendSoap(
      url: url,
      namespace: _avTransportNs,
      action: 'Play',
      bodyXml: '<u:Play xmlns:u="$_avTransportNs"><InstanceID>0</InstanceID><Speed>1</Speed></u:Play>',
    );
  }

  Future<void> pause() async {
    final url = _controlUrl;
    if (url == null) return;
    await _sendSoap(
      url: url,
      namespace: _avTransportNs,
      action: 'Pause',
      bodyXml: '<u:Pause xmlns:u="$_avTransportNs"><InstanceID>0</InstanceID></u:Pause>',
    );
  }

  Future<void> stop() async {
    final url = _controlUrl;
    if (url == null) return;
    await _sendSoap(
      url: url,
      namespace: _avTransportNs,
      action: 'Stop',
      bodyXml: '<u:Stop xmlns:u="$_avTransportNs"><InstanceID>0</InstanceID></u:Stop>',
    );
  }

  Future<void> seek(double seconds) async {
    final url = _controlUrl;
    if (url == null) return;
    final target = _formatHms(seconds);
    await _sendSoap(
      url: url,
      namespace: _avTransportNs,
      action: 'Seek',
      bodyXml: '<u:Seek xmlns:u="$_avTransportNs">'
          '<InstanceID>0</InstanceID>'
          '<Unit>REL_TIME</Unit>'
          '<Target>$target</Target>'
          '</u:Seek>',
    );
  }

  Future<({double positionSec, double durationSec})?> getPositionInfo() async {
    final url = _controlUrl;
    if (url == null) return null;
    final resp = await _sendSoap(
      url: url,
      namespace: _avTransportNs,
      action: 'GetPositionInfo',
      bodyXml: '<u:GetPositionInfo xmlns:u="$_avTransportNs">'
          '<InstanceID>0</InstanceID>'
          '</u:GetPositionInfo>',
    );
    final relMatch = RegExp(r'<RelTime>([^<]*)</RelTime>', caseSensitive: false).firstMatch(resp);
    final durMatch = RegExp(r'<TrackDuration>([^<]*)</TrackDuration>', caseSensitive: false).firstMatch(resp);
    final pos = _parseHms(relMatch?.group(1));
    final dur = _parseHms(durMatch?.group(1));
    return (positionSec: pos, durationSec: dur);
  }

  static double _parseHms(String? raw) {
    if (raw == null || raw.isEmpty || raw.contains('NOT_IMPLEMENTED')) return 0;
    final parts = raw.trim().split(':');
    if (parts.length != 3) return 0;
    final h = double.tryParse(parts[0]) ?? 0;
    final m = double.tryParse(parts[1]) ?? 0;
    final s = double.tryParse(parts[2].split('.').first) ?? 0;
    return h * 3600 + m * 60 + s;
  }

  Future<void> setVolume(double level) async {
    final url = _renderingControlUrl;
    if (url == null) return;
    final vol = (level.clamp(0.0, 1.0) * 100).round();
    await _sendSoap(
      url: url,
      namespace: _renderingControlNs,
      action: 'SetVolume',
      bodyXml: '<u:SetVolume xmlns:u="$_renderingControlNs">'
          '<InstanceID>0</InstanceID>'
          '<Channel>Master</Channel>'
          '<DesiredVolume>$vol</DesiredVolume>'
          '</u:SetVolume>',
    );
  }

  Future<void> setMute(bool muted) async {
    final url = _renderingControlUrl;
    if (url == null) return;
    await _sendSoap(
      url: url,
      namespace: _renderingControlNs,
      action: 'SetMute',
      bodyXml: '<u:SetMute xmlns:u="$_renderingControlNs">'
          '<InstanceID>0</InstanceID>'
          '<Channel>Master</Channel>'
          '<DesiredMute>${muted ? 1 : 0}</DesiredMute>'
          '</u:SetMute>',
    );
  }

  void disconnect() {
    _controlUrl = null;
    _renderingControlUrl = null;
  }

  Future<String> _sendSoap({
    required String url,
    required String namespace,
    required String action,
    required String bodyXml,
  }) async {
    final envelope = '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body>$bodyXml</s:Body>'
        '</s:Envelope>';

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.postUrl(Uri.parse(url));
      req.persistentConnection = false;
      req.headers.set(HttpHeaders.connectionHeader, 'close');
      req.headers.set(HttpHeaders.contentTypeHeader, 'text/xml; charset="utf-8"');
      req.headers.set('SOAPACTION', '"$namespace#$action"');
      req.add(utf8.encode(envelope));
      final resp = await req.close().timeout(const Duration(seconds: 5));
      final respBody = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 3));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('DLNA $action failed (HTTP ${resp.statusCode})', uri: Uri.parse(url));
      }
      debugPrint('[Go2Tv.DLNA] $action OK ($url)');
      return respBody;
    } finally {
      client.close(force: true);
    }
  }

  static String _formatHms(double seconds) {
    final total = seconds.isFinite && seconds > 0 ? seconds.round() : 0;
    final h = (total ~/ 3600).toString().padLeft(2, '0');
    final m = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  static String _buildDidlMetadata({
    required String mediaUrl,
    required String title,
    required String contentType,
  }) {
    final mime = contentType.split(';').first.trim();
    final isAudio = mime.startsWith('audio/');
    final upnpClass = isAudio ? 'object.item.audioItem.musicTrack' : 'object.item.videoItem.movie';
    return '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
        '<item id="0" parentID="-1" restricted="1">'
        '<dc:title>${_xmlEscape(title)}</dc:title>'
        '<upnp:class>$upnpClass</upnp:class>'
        '<res protocolInfo="http-get:*:$mime:$_dlnaFeatures">${_xmlEscape(mediaUrl)}</res>'
        '</item>'
        '</DIDL-Lite>';
  }

  static String _xmlEscape(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}
