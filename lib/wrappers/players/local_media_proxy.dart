import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:logging/logging.dart';

final _log = Logger('Cast.proxy');

/// DLNA content feature flags advertised to the renderer. `DLNA.ORG_OP=01`
/// signals byte-range seek support (so the TV shows a working seek bar); the
/// FLAGS mark the content as seekable streaming. Sent both in the DIDL
/// protocolInfo and as the `contentFeatures.dlna.org` HTTP header.
const dlnaOrgContentFeatures = 'DLNA.ORG_OP=01;DLNA.ORG_FLAGS=01700000000000000000000000000000';

/// A tiny on-device HTTP server that re-serves a (typically HTTPS) Jellyfin
/// stream to a DLNA renderer over plain HTTP on the phone's LAN address.
///
/// DLNA renderers such as webOS/Tizen TVs frequently can't fetch an HTTPS URL
/// (no TLS in the renderer, won't follow redirects). Proxying through the phone
/// means casting works with zero server configuration: the TV always gets a
/// plain-http, directly-reachable, range-capable URL.
class LocalMediaProxy {
  HttpServer? _server;
  String? _upstreamUrl;

  /// Upstream for the `/sub.srt` route — a subtitle sidecar served next to the
  /// media so renderers that honor CaptionInfoEx (LG/Samsung) can fetch it
  /// over the same plain-http host. Null when the current item has none.
  String? subtitleUpstreamUrl;

  /// The sidecar's text itself, served instead of [subtitleUpstreamUrl]'s: a
  /// subtitle corrected while playing, which exists only here.
  String? subtitleText;
  /// Upstream for the `/art.jpg` route: the picture a renderer shows beside
  /// what it plays. Null when there is none.
  String? artUpstreamUrl;
  HttpClient? _client = HttpClient()..connectionTimeout = const Duration(seconds: 15);

  HttpClient get _httpClient => _client ??= (HttpClient()..connectionTimeout = const Duration(seconds: 15));

  /// Content type discovered from the upstream (used for DIDL metadata).
  String contentType = 'video/mp4';
  int _token = 0;

  /// Random first path segment of every URL handed to a renderer. The server
  /// listens on all interfaces (a renderer can sit on any of them) and the
  /// stream it relays is fetched with the user's credentials, so without it
  /// anyone on the same Wi-Fi, VPN or Tailscale net could watch along by
  /// guessing the port. Renewed for every item.
  String _secret = '';

  /// Random 6-digit session code for the zero-install LAN Browser/Laptop receiver.
  String _browserCode = '';
  String _browserTitle = 'Cracker Stream';
  String? _lastMediaUrl;
  final Set<WebSocket> _browserSockets = {};

  void Function(bool connected)? onBrowserConnectedChanged;
  void Function(Map<String, dynamic> state)? onBrowserState;

  static final _random = Random.secure();

  static String _newSecret() => List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  static String _newBrowserCode() => (100000 + _random.nextInt(900000)).toString();

  bool get isRunning => _server != null;
  String get browserCode => _browserCode;
  bool get hasBrowserClient => _browserSockets.isNotEmpty;
  String? get browserUrl => _lastMediaUrl != null && _browserCode.isNotEmpty
      ? browserUrlFor(Uri.parse(_lastMediaUrl!))
      : null;

  String browserUrlFor(Uri mediaUrl) =>
      Uri(scheme: 'http', host: mediaUrl.host, port: mediaUrl.port, path: '/r/$_browserCode').toString();

  void setBrowserTitle(String title) {
    final trimmed = title.trim();
    if (trimmed.isNotEmpty) _browserTitle = trimmed;
  }

  /// Sends a JSON remote command (`play`, `pause`, `seek`, `volume`, `stop`, `load`)
  /// to all connected LAN browser receiver WebSockets.
  void sendBrowserCommand(
    String cmd, {
    double? value,
    String? url,
    String? title,
    String? subtitleUrl,
  }) {
    final payload = jsonEncode({
      'cmd': cmd,
      'value': ?value,
      'url': ?url,
      'title': ?title,
      'subtitleUrl': ?subtitleUrl,
    });
    for (final ws in _browserSockets.toList()) {
      try {
        ws.add(payload);
      } catch (_) {
        _browserSockets.remove(ws);
      }
    }
  }

  /// [srt] as WebVTT, the only text subtitles a Chromecast reads: the header,
  /// and the decimal comma of its times written as a point.
  static String srtToVtt(String srt) {
    final time = RegExp(r'(\d{1,2}:\d{2}:\d{2}),(\d{3})');
    final body = srt.replaceAll('\r\n', '\n').replaceAll('\uFEFF', '').split('\n').map(
          (line) => line.contains('-->') ? line.replaceAllMapped(time, (m) => '${m[1]}.${m[2]}') : line,
        );
    return 'WEBVTT\n\n${body.join('\n').trimLeft()}';
  }

  /// The same sidecar as WebVTT, for a Chromecast.
  String vttUrlFor(Uri mediaUrl) => mediaUrl.replace(path: '/$_secret/sub.vtt', query: 't=$_token').toString();

  /// The subtitle sidecar's URL next to [mediaUrl], a URL from [start].
  String subtitleUrlFor(Uri mediaUrl) => mediaUrl.replace(path: '/$_secret/sub.srt').toString();

  /// The picture's URL next to [mediaUrl], a URL from [start].
  String artUrlFor(Uri mediaUrl) => mediaUrl.replace(path: '/$_secret/art.jpg', query: '').toString().replaceAll('?', '');

  /// Points the proxy at [upstreamUrl] (starting the server if needed) and
  /// returns a plain-http URL on the phone's LAN address for the renderer to
  /// fetch. Returns null if no server/LAN address is available.
  ///
  /// [rendererHost] is the renderer's address; on a multi-homed machine
  /// (Ethernet + Wi-Fi + VPN) the proxy URL must use the local IP on the *same*
  /// subnet, or the renderer can't reach it ("device no longer connected").
  /// With its [rendererPort] too, one outside that subnet is found by trying.
  /// [preferredLanIp] is the physical Wi-Fi IPv4 address (e.g. `192.168.x.x`)
  /// obtained from Android's `TRANSPORT_WIFI` + `NET_CAPABILITY_NOT_VPN` network
  /// so Tailscale (`100.x.x.x`) is never advertised to LAN TV/Fire TV receivers.
  Future<String?> start(
    String upstreamUrl, {
    String? rendererHost,
    int? rendererPort,
    String? preferredLanIp,
  }) async {
    _upstreamUrl = upstreamUrl;
    // Not the previous item's, should this one's not be learned.
    contentType = 'video/mp4';
    // Three independent things: the upstream probe is a network round trip,
    // the other two are local, and none of them needs another first.
    final probeAndIp = await Future.wait<Object?>([
      _probe(upstreamUrl),
      _localIp(
        rendererHost: rendererHost,
        rendererPort: rendererPort,
        preferredLanIp: preferredLanIp,
      ),
    ]);
    final ip = probeAndIp[1] as String?;
    if (ip == null) {
      _log.warning('No LAN address found — cannot build a proxy URL for the renderer');
      return null;
    }
    _server ??= await _bind(lanIp: ip);
    final server = _server;
    if (server == null) return null;
    _token++;
    _secret = _newSecret();
    if (_browserCode.isEmpty) {
      _browserCode = _newBrowserCode();
    }
    final url = 'http://$ip:${server.port}/$_secret/media${_extensionForType(contentType)}?t=$_token';
    _lastMediaUrl = url;
    _log.info('Proxy URL for renderer: http://$ip:${server.port}/…/media${_extensionForType(contentType)} '
        '(upstream type $contentType, browser=/r/$_browserCode)');
    return url;
  }

  /// Strips subtitle styling the TV would print literally: ASS override
  /// blocks (`{\an8}`, `{\fad(...)}`) that survive Jellyfin's ASS→SRT
  /// conversion, and HTML-ish tags other than the `<i>/<b>/<u>` that SRT
  /// renderers actually understand (most notably `<font face="...">`).
  static String _sanitizeSubtitleMarkup(String srt) {
    return srt
        .replaceAll(RegExp(r'\{\\[^}]*\}'), '')
        .replaceAll(RegExp(r'</?(?![ibu]>)[a-zA-Z][^>]*>', caseSensitive: false), '');
  }

  /// Learns the upstream content type (and warms the connection) via a HEAD.
  Future<void> _probe(String url) async {
    try {
      final request = await _httpClient.openUrl('HEAD', Uri.parse(url));
      final response = await request.close();
      final type = response.headers.contentType?.value;
      if (type != null && type.isNotEmpty) contentType = type;
      await response.drain();
    } catch (error) {
      _log.fine('Upstream HEAD probe failed (continuing): $error');
    }
  }

  Future<HttpServer?> _bind({String? lanIp}) async {
    try {
      HttpServer server;
      try {
        if (lanIp != null && lanIp.isNotEmpty) {
          server = await HttpServer.bind(InternetAddress(lanIp), 8989, shared: true);
        } else {
          server = await HttpServer.bind(InternetAddress.anyIPv6, 8989, shared: true, v6Only: false);
        }
      } catch (e1) {
        _log.fine('Bind on ${lanIp ?? 'anyIPv6'}:8989 failed ($e1), trying dual-stack anyIPv6:8989');
        try {
          server = await HttpServer.bind(InternetAddress.anyIPv6, 8989, shared: true, v6Only: false);
        } catch (e2) {
          _log.fine('Dual-stack anyIPv6:8989 busy ($e2), falling back to ephemeral port 0');
          if (lanIp != null && lanIp.isNotEmpty) {
            try {
              server = await HttpServer.bind(InternetAddress(lanIp), 0, shared: true);
            } catch (_) {
              server = await HttpServer.bind(InternetAddress.anyIPv6, 0, shared: true, v6Only: false);
            }
          } else {
            server = await HttpServer.bind(InternetAddress.anyIPv6, 0, shared: true, v6Only: false);
          }
        }
      }
      unawaited(_serveLoop(server));
      final boundAddr = server.address.address;
      final boundPort = server.port;
      _log.info('Local media proxy listening on $boundAddr:$boundPort');
      // ignore: avoid_print
      print('[Cast.proxy] Listening on $boundAddr:$boundPort');
      return server;
    } catch (error) {
      _log.severe('Failed to start local media proxy: $error');
      return null;
    }
  }

  Future<void> _serveLoop(HttpServer server) async {
    try {
      await for (final request in server) {
        unawaited(_handle(request));
      }
    } catch (error) {
      _log.warning('Proxy server loop error: $error');
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final segments = request.uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final response = request.response;
    var upgradedToWs = false;
    var responseClosed = false;
    final rawRemote = request.connectionInfo?.remoteAddress.address ?? '';
    final remoteIp = normalizeIp(rawRemote);

    Future<void> closeResponse() async {
      if (responseClosed || upgradedToWs) return;
      responseClosed = true;
      try {
        await response.close();
      } catch (_) {}
    }

    try {
      _log.info('Incoming ${request.method} ${request.uri.path} from $rawRemote (normalized=$remoteIp)');
      // ignore: avoid_print
      print('[Cast.proxy] Incoming ${request.method} ${request.uri.path} from $rawRemote (normalized=$remoteIp)');

      if (remoteIp.isNotEmpty && !isAllowedLanClient(remoteIp)) {
        final msgText = '403 Forbidden: client IP $remoteIp (raw=$rawRemote) is not in allowed LAN ranges';
        _log.warning(msgText);
        // ignore: avoid_print
        print('[Cast.proxy] ${request.method} ${request.uri.path} from $rawRemote -> 403 ($remoteIp)');
        final msg = utf8.encode(msgText);
        response.statusCode = HttpStatus.forbidden;
        response.headers.contentType = ContentType.text;
        response.contentLength = msg.length;
        response.add(msg);
        await closeResponse();
        return;
      }

      // Health check route: GET /ping -> 200 "pong"
      if ((request.method == 'GET' || request.method == 'HEAD') &&
          segments.length == 1 &&
          segments[0] == 'ping') {
        final bytes = utf8.encode('pong');
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.text;
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.contentLength = bytes.length;
        if (request.method != 'HEAD') {
          response.add(bytes);
        }
        // ignore: avoid_print
        print('[Cast.proxy] ${request.method} /ping from $rawRemote -> 200');
        await closeResponse();
        return;
      }

      // Zero-install LAN Browser / Laptop receiver: GET /r/<code> (trailing slash stripped)
      if ((request.method == 'GET' || request.method == 'HEAD') &&
          segments.length == 2 &&
          segments[0] == 'r' &&
          _browserCode.isNotEmpty &&
          segments[1] == _browserCode) {
        final hasSub = subtitleUpstreamUrl != null || subtitleText != null;
        final mediaPath = '/$_secret/media${_extensionForType(contentType)}?t=$_token';
        final subPath = hasSub ? '/$_secret/sub.vtt?t=$_token' : '';
        final html = _buildBrowserReceiverHtml(
          title: _browserTitle,
          code: _browserCode,
          mediaPath: mediaPath,
          subPath: subPath,
        );
        final bytes = utf8.encode(html);
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.contentLength = bytes.length;
        if (request.method != 'HEAD') {
          response.add(bytes);
        }
        // ignore: avoid_print
        print('[Cast.proxy] ${request.method} ${request.uri.path} from $rawRemote -> 200 (${bytes.length} bytes)');
        await closeResponse();
        return;
      }

      // Remote control WebSocket: GET /ws?code=<code> (trailing slash stripped)
      if (segments.length == 1 && segments[0] == 'ws') {
        final code = request.uri.queryParameters['code'] ?? '';
        if (_browserCode.isEmpty || code != _browserCode) {
          final msg = utf8.encode('Forbidden');
          response.statusCode = HttpStatus.forbidden;
          response.headers.contentType = ContentType.text;
          response.contentLength = msg.length;
          response.add(msg);
          await response.close();
          return;
        }
        if (!WebSocketTransformer.isUpgradeRequest(request)) {
          response.statusCode = HttpStatus.badRequest;
          await response.close();
          return;
        }
        final ws = await WebSocketTransformer.upgrade(request);
        upgradedToWs = true;
        _browserSockets.add(ws);
        _log.info('Browser receiver connected (${request.connectionInfo?.remoteAddress.address})');
        onBrowserConnectedChanged?.call(true);
        ws.listen(
          (raw) {
            if (raw is! String) return;
            try {
              final decoded = jsonDecode(raw);
              if (decoded is Map<String, dynamic>) {
                onBrowserState?.call(decoded);
              }
            } catch (_) {}
          },
          onDone: () {
            _browserSockets.remove(ws);
            onBrowserConnectedChanged?.call(_browserSockets.isNotEmpty);
          },
          onError: (_) {
            _browserSockets.remove(ws);
            onBrowserConnectedChanged?.call(_browserSockets.isNotEmpty);
          },
        );
        return;
      }

      // Only URLs this proxy handed out, and only reads: the request is
      // replayed upstream with the user's credentials.
      if (_secret.isEmpty || segments.isEmpty || segments.first != _secret) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      // A Chromecast is a browser: it fetches a video with subtitles beside it
      // only from an address that says it may. The address is the secret.
      response.headers.set('Access-Control-Allow-Origin', '*');
      if (request.method == 'OPTIONS') {
        response.headers.set('Access-Control-Allow-Methods', 'GET, HEAD');
        response.headers.set('Access-Control-Allow-Headers', '*, Range');
        response.statusCode = HttpStatus.noContent;
        await response.close();
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      final isSubtitle = segments.length == 2 && (segments[1] == 'sub.srt' || segments[1] == 'sub.vtt');
      final asVtt = isSubtitle && segments[1] == 'sub.vtt';
      final own = isSubtitle ? subtitleText : null;
      final isArt = segments.length == 2 && segments[1] == 'art.jpg';
      final upstream = isSubtitle ? (own != null ? '' : subtitleUpstreamUrl) : (isArt ? artUpstreamUrl : _upstreamUrl);
      if (upstream == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      // Subtitles are served whole and sanitized: Jellyfin's ASS→SRT conversion
      // keeps the styling markup (<font face=...>, {\an8} override blocks), and
      // TV subtitle renderers print it literally around the actual lines.
      if (isSubtitle) {
        try {
          final String raw;
          if (own != null) {
            raw = own;
          } else {
            final upstreamReq = await _httpClient.getUrl(Uri.parse(upstream));
            final upstreamResp = await upstreamReq.close();
            raw = await upstreamResp.transform(const Utf8Decoder(allowMalformed: true)).join();
          }
          final srt = _sanitizeSubtitleMarkup(raw);
          final data = utf8.encode(asVtt ? srtToVtt(srt) : srt);
          response.statusCode = HttpStatus.ok;
          response.headers.set(HttpHeaders.contentTypeHeader, asVtt ? 'text/vtt; charset=utf-8' : 'text/srt');
          response.headers.contentLength = data.length;
          response.headers.set('transferMode.dlna.org', 'Streaming');
          response.add(data);
          await response.close();
          _log.info('Subtitle sidecar served to ${request.connectionInfo?.remoteAddress.address} (${data.length} bytes)');
        } catch (error) {
          _log.warning('Subtitle proxy request failed: $error');
          try {
            response.statusCode = HttpStatus.badGateway;
            await response.close();
          } catch (_) {}
        }
        return;
      }

      final range = request.headers.value(HttpHeaders.rangeHeader);
      _log.fine('${request.method} from ${request.connectionInfo?.remoteAddress.address} range=${range ?? '-'}');

      try {
        final upstreamReq = await _httpClient.openUrl(request.method, Uri.parse(upstream));
        if (range != null) upstreamReq.headers.set(HttpHeaders.rangeHeader, range);
        final upstreamResp = await upstreamReq.close();

        response.statusCode = upstreamResp.statusCode;
        for (final header in const [
          HttpHeaders.contentTypeHeader,
          HttpHeaders.contentLengthHeader,
          HttpHeaders.contentRangeHeader,
          HttpHeaders.acceptRangesHeader,
        ]) {
          final values = upstreamResp.headers[header];
          if (values != null) response.headers.set(header, values.join(','));
        }
        if (isArt) {
          await upstreamResp.pipe(response);
          return;
        }
        // Renderers rely on Accept-Ranges to enable seeking.
        if (upstreamResp.headers[HttpHeaders.acceptRangesHeader] == null) {
          response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        }
        // DLNA seek/streaming capability headers — without these many TVs treat
        // the stream as non-seekable.
        response.headers.set('contentFeatures.dlna.org', dlnaOrgContentFeatures);
        response.headers.set('transferMode.dlna.org', 'Streaming');
        // Samsung TVs look for subtitles in a response header of the media URL
        // (they ask with `getCaptionInfo.sec: 1`) rather than in the DIDL, and
        // Jellyfin never sends it. Answered for everyone: others ignore it.
        if (subtitleUpstreamUrl != null || subtitleText != null) {
          final requested = request.requestedUri;
          final subtitle = Uri(scheme: 'http', host: requested.host, port: requested.port, path: '/$_secret/sub.srt');
          response.headers.set('CaptionInfo.sec', subtitle.toString());
        }

        if (request.method == 'HEAD') {
          await upstreamResp.drain();
          await response.close();
          return;
        }

        await upstreamResp.pipe(response);
      } catch (error) {
        // The renderer disconnecting mid-stream is normal (seek/stop) — log quietly.
        _log.fine('Proxy request ended: $error');
        try {
          response.statusCode = HttpStatus.badGateway;
          await response.close();
        } catch (_) {}
      }
    } catch (error, stack) {
      _log.warning('Unhandled proxy error for ${request.method} ${request.uri.path}: $error', error, stack);
      if (!upgradedToWs && !responseClosed) {
        try {
          final errBytes = utf8.encode('Internal proxy error: $error');
          response.statusCode = HttpStatus.internalServerError;
          response.headers.contentType = ContentType.text;
          response.contentLength = errBytes.length;
          response.add(errBytes);
        } catch (_) {}
      }
    } finally {
      if (!upgradedToWs && !responseClosed) {
        // ignore: avoid_print
        print('[Cast.proxy] ${request.method} ${request.uri.path} from $rawRemote -> ${response.statusCode}');
      }
      await closeResponse();
    }
  }

  Future<void> stop() async {
    _upstreamUrl = null;
    _secret = '';
    _browserCode = '';
    _lastMediaUrl = null;
    final hadBrowser = _browserSockets.isNotEmpty;
    for (final ws in _browserSockets.toList()) {
      try {
        await ws.close();
      } catch (_) {}
    }
    _browserSockets.clear();
    if (hadBrowser) {
      onBrowserConnectedChanged?.call(false);
    }
    final server = _server;
    _server = null;
    try {
      await server?.close(force: true);
    } catch (_) {}
    try {
      _client?.close(force: true);
    } catch (_) {}
    _client = null;
    _log.info('Local media proxy stopped');
  }

  /// Returns true if [ip] is in Tailscale's CGNAT range (`100.64.0.0/10`).
  static bool isTailscaleIp(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final first = int.tryParse(parts[0]);
    final second = int.tryParse(parts[1]);
    return first == 100 && second != null && second >= 64 && second <= 127;
  }

  /// Strips IPv6-mapped IPv4 prefix (`::ffff:`) from socket remote addresses.
  static String normalizeIp(String ip) {
    final trimmed = ip.trim();
    if (trimmed.toLowerCase().startsWith('::ffff:')) {
      return trimmed.substring(7);
    }
    return trimmed;
  }

  /// Returns true if [ip] is a private RFC1918 LAN IPv4 address (`10.0.0.0/8`,
  /// `172.16.0.0/12`, `192.168.0.0/16`) and NOT in Tailscale's CGNAT range.
  static bool isLanIp(String ip) {
    final normalized = normalizeIp(ip);
    return _isPrivate(normalized) && !isTailscaleIp(normalized);
  }

  /// Allows local LAN clients and loopback (`127.0.0.1` / `::1`) while
  /// rejecting Tailscale (`100.64.0.0/10`) and external/non-LAN addresses.
  static bool isAllowedLanClient(String ip) {
    final normalized = normalizeIp(ip);
    return normalized == '127.0.0.1' || normalized == '::1' || isLanIp(normalized);
  }

  /// Picks the local IPv4 the renderer can actually reach. Strictly allows
  /// non-VPN RFC1918 LAN addresses (`192.168.x.x`, `10.x.x.x`, `172.16-31.x.x`)
  /// and rejects Tailscale (`100.64.0.0/10`) and public/non-LAN IPs.
  static String? selectRelayIp(
    List<String> candidates, {
    String? rendererHost,
    String? preferredLanIp,
  }) {
    final cleanedPreferred = preferredLanIp != null ? normalizeIp(preferredLanIp) : null;
    if (cleanedPreferred != null &&
        cleanedPreferred.isNotEmpty &&
        isLanIp(cleanedPreferred)) {
      return cleanedPreferred;
    }

    final lanCandidates = candidates.map(normalizeIp).where(isLanIp).toList();

    final rendererPrefix = _slash24(rendererHost);
    if (rendererPrefix != null) {
      for (final ip in lanCandidates) {
        if (_slash24(ip) == rendererPrefix) return ip;
      }
    }

    return lanCandidates.isNotEmpty ? lanCandidates.first : null;
  }

  static Future<String?> _localIp({
    String? rendererHost,
    int? rendererPort,
    String? preferredLanIp,
  }) async {
    final cleanedPreferred = preferredLanIp != null ? normalizeIp(preferredLanIp) : null;
    if (cleanedPreferred != null &&
        cleanedPreferred.isNotEmpty &&
        isLanIp(cleanedPreferred)) {
      _log.info('Proxy using physical Wi-Fi LAN IP $cleanedPreferred (Tailscale/non-LAN excluded)');
      return cleanedPreferred;
    }

    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final wlanCandidates = <String>[];
      final otherCandidates = <String>[];
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (name.contains('tun') || name.contains('tailscale') || name.contains('utun')) {
          continue;
        }
        for (final addr in iface.addresses) {
          final ip = normalizeIp(addr.address);
          if (!isLanIp(ip)) continue;
          if (name.startsWith('wlan') || name.startsWith('en') || name.startsWith('wifi')) {
            wlanCandidates.add(ip);
          } else {
            otherCandidates.add(ip);
          }
        }
      }
      final candidates = [...wlanCandidates, ...otherCandidates];

      // Same-subnet match (the interface on the renderer's network).
      final rendererPrefix = _slash24(rendererHost);
      if (rendererPrefix != null) {
        for (final ip in candidates) {
          if (_slash24(ip) == rendererPrefix) {
            _log.info('Proxy using $ip (same subnet as renderer $rendererHost)');
            return ip;
          }
        }
        // A network wider than a /24 or a virtual switch: the address a
        // connection to the renderer can leave from is the one it can reach.
        if (rendererPort != null) {
          final found = await Stream<String?>.fromFutures([
            for (final ip in candidates)
              _reaches(rendererHost!, rendererPort, from: ip).then((reached) => reached ? ip : null),
          ]).firstWhere((ip) => ip != null, orElse: () => null);
          if (found != null) {
            _log.info('Proxy using $found (reaches renderer $rendererHost)');
            return found;
          }
        }
        _log.warning('No local interface on the renderer\'s subnet ($rendererHost) — '
            'falling back to a private LAN address');
      }

      return selectRelayIp(candidates, rendererHost: rendererHost);
    } catch (error) {
      _log.warning('Could not determine local IP: $error');
    }
    return null;
  }

  static Future<bool> _reaches(String host, int port, {required String from}) async {
    try {
      final socket = await Socket.connect(host, port, sourceAddress: from, timeout: const Duration(seconds: 2));
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  static bool _isPrivate(String ip) =>
      ip.startsWith('192.168.') || ip.startsWith('10.') || RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip);

  /// The first three octets of an IPv4 address (its /24 prefix), or null if
  /// [host] isn't a dotted-quad IPv4 (e.g. a hostname).
  static String? _slash24(String? host) {
    if (host == null) return null;
    final match = RegExp(r'^(\d{1,3}\.\d{1,3}\.\d{1,3})\.\d{1,3}$').firstMatch(host);
    return match?.group(1);
  }

  static String _extensionForType(String type) {
    final t = type.toLowerCase();
    if (t.contains('matroska')) return '.mkv';
    if (t.contains('audio/mp4') || t.contains('m4a') || t.contains('audio/aac')) return '.m4a';
    if (t.contains('mp4')) return '.mp4';
    if (t.contains('webm')) return '.webm';
    if (t.contains('mpegurl')) return '.m3u8';
    if (t.contains('mp2t')) return '.ts';
    if (t.contains('avi')) return '.avi';
    if (t.contains('flac')) return '.flac';
    if (t.contains('audio/mpeg') || t.contains('mp3')) return '.mp3';
    if (t.contains('ogg')) return '.ogg';
    if (t.contains('wav')) return '.wav';
    return '.mp4';
  }

  static String _escapeHtml(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  static String _buildBrowserReceiverHtml({
    required String title,
    required String code,
    required String mediaPath,
    required String subPath,
  }) {
    final safeTitle = _escapeHtml(title);
    final safeCode = _escapeHtml(code);
    final safeMedia = _escapeHtml(mediaPath);
    final trackTag = subPath.isNotEmpty
        ? '<track id="sub" kind="subtitles" label="Subtitles" src="${_escapeHtml(subPath)}" default>'
        : '';

    return '''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>$safeTitle — Cracker Receiver</title>
<style>
*{box-sizing:border-box;margin:0;padding:0}
html,body{background:#000;color:#fff;font-family:system-ui,-apple-system,sans-serif;height:100%;overflow:hidden}
#wrap{display:flex;flex-direction:column;height:100%}
#bar{display:flex;align-items:center;gap:12px;padding:10px 14px;background:#0b0b0b;border-bottom:1px solid #222;font-size:13px}
#title{flex:1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-weight:600}
#status{font-size:12px;color:#9ca3af}
#status.ok{color:#4ade80}
#code{font-family:monospace;background:#1a1a1a;padding:3px 7px;border-radius:6px;border:1px solid #333}
button{background:#1f1f1f;color:#fff;border:1px solid #333;border-radius:6px;padding:5px 10px;font-size:12px;cursor:pointer}
button:hover{background:#2d2d2d}
video{flex:1;width:100%;height:100%;background:#000;outline:none;min-height:0}
</style>
</head>
<body>
<div id="wrap">
  <div id="bar">
    <span id="title">$safeTitle</span>
    <span id="code">Code: $safeCode</span>
    <span id="status">Connecting...</span>
    <button id="fs" type="button">Fullscreen</button>
  </div>
  <video id="v" controls autoplay playsinline preload="metadata" crossorigin="anonymous" src="$safeMedia">$trackTag</video>
</div>
<script>
(function(){
  const v = document.getElementById('v');
  const titleEl = document.getElementById('title');
  const statusEl = document.getElementById('status');
  const fsBtn = document.getElementById('fs');
  const code = '$safeCode';
  let ws = null;
  let retryTimer = null;
  let buffering = false;

  fsBtn.addEventListener('click', function(){
    if (!document.fullscreenElement) {
      (document.documentElement.requestFullscreen || v.requestFullscreen || function(){}).call(v);
    } else {
      document.exitFullscreen();
    }
  });

  function sendState() {
    if (!ws || ws.readyState !== 1) return;
    try {
      ws.send(JSON.stringify({
        position: Number.isFinite(v.currentTime) ? v.currentTime : 0,
        duration: Number.isFinite(v.duration) ? v.duration : 0,
        isPlaying: !v.paused && !v.ended,
        buffering: buffering,
        volume: Number.isFinite(v.volume) ? v.volume : 1
      }));
    } catch (_) {}
  }

  function setStatus(text, ok) {
    statusEl.textContent = text;
    statusEl.className = ok ? 'ok' : '';
  }

  function connect() {
    clearTimeout(retryTimer);
    const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
    try {
      ws = new WebSocket(proto + '//' + location.host + '/ws?code=' + encodeURIComponent(code));
    } catch (_) {
      setStatus('Disconnected', false);
      retryTimer = setTimeout(connect, 2500);
      return;
    }
    ws.onopen = function() {
      setStatus('Connected to phone', true);
      sendState();
    };
    ws.onclose = function() {
      setStatus('Reconnecting...', false);
      retryTimer = setTimeout(connect, 2500);
    };
    ws.onerror = function() {
      setStatus('Connection error', false);
    };
    ws.onmessage = function(ev) {
      let msg;
      try { msg = JSON.parse(ev.data); } catch (_) { return; }
      if (!msg || !msg.cmd) return;
      switch (msg.cmd) {
        case 'play':
          v.play().catch(function(){});
          break;
        case 'pause':
          v.pause();
          break;
        case 'seek':
          if (typeof msg.value === 'number' && Number.isFinite(msg.value)) {
            v.currentTime = Math.max(0, msg.value);
          }
          break;
        case 'volume':
          if (typeof msg.value === 'number' && Number.isFinite(msg.value)) {
            v.volume = Math.max(0, Math.min(1, msg.value));
            v.muted = v.volume === 0;
          }
          break;
        case 'stop':
          v.pause();
          v.currentTime = 0;
          break;
        case 'load':
          if (msg.title) {
            titleEl.textContent = msg.title;
            document.title = msg.title + ' — Cracker Receiver';
          }
          if (msg.url) {
            v.src = msg.url;
            const oldTrack = document.getElementById('sub');
            if (oldTrack) oldTrack.remove();
            if (msg.subtitleUrl) {
              const t = document.createElement('track');
              t.id = 'sub';
              t.kind = 'subtitles';
              t.label = 'Subtitles';
              t.src = msg.subtitleUrl;
              t.default = true;
              v.appendChild(t);
            }
            v.load();
            v.play().catch(function(){});
          }
          break;
      }
      sendState();
    };
  }

  ['play','pause','ended','seeked','seeking','volumechange','loadedmetadata'].forEach(function(ev){
    v.addEventListener(ev, function(){
      if (ev === 'play' || ev === 'seeked') buffering = false;
      sendState();
    });
  });
  v.addEventListener('waiting', function(){ buffering = true; sendState(); });
  v.addEventListener('playing', function(){ buffering = false; sendState(); });
  setInterval(sendState, 1000);
  connect();
})();
</script>
</body>
</html>''';
  }
}
