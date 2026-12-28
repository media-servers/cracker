import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:fladder/wrappers/players/local_media_proxy.dart';

/// Lightweight pure-Dart DLNA/UPnP `AVTransport:1` SOAP client for one-tap
/// playback on Smart TVs, DLNA renderers, and Fire TV devices exposing UPnP.
class DlnaClient {
  static const String _serviceType = 'urn:schemas-upnp-org:service:AVTransport:1';

  String? _activeControlUrl;
  bool get isConnected => _activeControlUrl != null;
  String? get activeControlUrl => _activeControlUrl;

  /// Extracts the `AVTransport:1` `<controlURL>` from a UPnP device description XML
  /// and resolves it against [baseUri] (the SSDP `LOCATION` URL).
  static String? parseAvTransportControlUrl(String xml, Uri baseUri) {
    final serviceBlocks = RegExp(
      r'<(?:[\w-]+:)?service\b[^>]*>([\s\S]*?)</(?:[\w-]+:)?service>',
      caseSensitive: false,
    ).allMatches(xml);

    for (final match in serviceBlocks) {
      final block = match.group(1) ?? '';
      if (!block.toLowerCase().contains('avtransport')) continue;
      final ctrlMatch = RegExp(
        r'<(?:[\w-]+:)?controlURL[^>]*>([^<]+)</(?:[\w-]+:)?controlURL>',
        caseSensitive: false,
      ).firstMatch(block);
      final rawUrl = ctrlMatch?.group(1)?.trim();
      if (rawUrl == null || rawUrl.isEmpty) continue;
      final resolved = baseUri.resolve(rawUrl);
      return resolved.toString();
    }
    return null;
  }

  /// Builds a SOAP envelope for an `AVTransport:1` action.
  static String buildSoapEnvelope(String action, String innerXml) {
    return '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body>'
        '<u:$action xmlns:u="$_serviceType">$innerXml</u:$action>'
        '</s:Body>'
        '</s:Envelope>';
  }

  /// Builds escaped DIDL-Lite metadata for `SetAVTransportURI`.
  static String buildDidlMetadata({
    required String mediaUrl,
    required String title,
    String contentType = 'video/mp4',
  }) {
    final protocolInfo = 'http-get:*:$contentType:$dlnaOrgContentFeatures';
    final isAudio = contentType.toLowerCase().startsWith('audio/');
    final upnpClass = isAudio ? 'object.item.audioItem.musicTrack' : 'object.item.videoItem.movie';
    return '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
        '<item id="0" parentID="-1" restricted="1">'
        '<dc:title>${_escapeXml(title)}</dc:title>'
        '<upnp:class>$upnpClass</upnp:class>'
        '<res protocolInfo="${_escapeXml(protocolInfo)}">${_escapeXml(mediaUrl)}</res>'
        '</item>'
        '</DIDL-Lite>';
  }

  /// Fetches the UPnP device description XML at [locationUrl] and returns the
  /// resolved `AVTransport:1` control URL, or `null` if the device does not expose one.
  Future<String?> resolveControlUrl(String locationUrl) async {
    final uri = Uri.tryParse(locationUrl);
    if (uri == null) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final req = await client.getUrl(uri);
      final resp = await req.close().timeout(const Duration(seconds: 3));
      if (resp.statusCode != HttpStatus.ok) {
        debugPrint('[CastDiscovery] DLNA XML HTTP ${resp.statusCode} for $locationUrl');
        return null;
      }
      final xml = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 3));
      final controlUrl = parseAvTransportControlUrl(xml, uri);
      debugPrint('[CastDiscovery] DLNA AVTransport controlURL for $locationUrl => $controlUrl');
      return controlUrl;
    } catch (e) {
      debugPrint('[CastDiscovery] DLNA resolveControlUrl failed for $locationUrl: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Sends `SetAVTransportURI` followed by `Play` to a DLNA renderer.
  Future<void> loadAndPlay({
    required String controlUrl,
    required String mediaUrl,
    String title = 'Cracker Stream',
    String contentType = 'video/mp4',
  }) async {
    final didl = buildDidlMetadata(mediaUrl: mediaUrl, title: title, contentType: contentType);
    await _sendSoap(
      controlUrl,
      'SetAVTransportURI',
      '<InstanceID>0</InstanceID>'
          '<CurrentURI>${_escapeXml(mediaUrl)}</CurrentURI>'
          '<CurrentURIMetaData>${_escapeXml(didl)}</CurrentURIMetaData>',
    );
    await _sendSoap(
      controlUrl,
      'Play',
      '<InstanceID>0</InstanceID><Speed>1</Speed>',
    );
    _activeControlUrl = controlUrl;
  }

  Future<void> play({String? controlUrl}) async {
    final target = controlUrl ?? _activeControlUrl;
    if (target == null) return;
    await _sendSoap(target, 'Play', '<InstanceID>0</InstanceID><Speed>1</Speed>');
  }

  Future<void> pause({String? controlUrl}) async {
    final target = controlUrl ?? _activeControlUrl;
    if (target == null) return;
    await _sendSoap(target, 'Pause', '<InstanceID>0</InstanceID>');
  }

  Future<void> stop({String? controlUrl}) async {
    final target = controlUrl ?? _activeControlUrl;
    if (target == null) return;
    await _sendSoap(target, 'Stop', '<InstanceID>0</InstanceID>');
  }

  void disconnect() {
    _activeControlUrl = null;
  }

  Future<void> _sendSoap(String controlUrl, String action, String innerXml) async {
    final uri = Uri.parse(controlUrl);
    final envelope = buildSoapEnvelope(action, innerXml);
    final bytes = utf8.encode(envelope);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.postUrl(uri);
      req.headers.set(HttpHeaders.contentTypeHeader, 'text/xml; charset="utf-8"');
      req.headers.set('SOAPAction', '"$_serviceType#$action"');
      req.contentLength = bytes.length;
      req.add(bytes);
      final resp = await req.close().timeout(const Duration(seconds: 5));
      final body = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 3));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('DLNA $action failed with HTTP ${resp.statusCode}: $body', uri: uri);
      }
      debugPrint('[CastDiscovery] DLNA $action succeeded (HTTP ${resp.statusCode}) at $controlUrl');
    } finally {
      client.close(force: true);
    }
  }

  static String _escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }
}
