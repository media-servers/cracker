import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fladder/providers/cast/cast_relay_provider.dart';
import 'package:fladder/wrappers/players/local_media_proxy.dart';

void main() {
  test('LocalMediaProxy relays Range requests, CORS/DLNA headers, secret check, SRT->VTT, and restarts cleanly',
      () async {
    const payload = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    const sampleSrt = '1\n00:00:01,250 --> 00:00:03,500\n{\\an8}Hello <font color="#fff">Cracker</font>\n';

    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((req) async {
      final resp = req.response;
      if (req.uri.path == '/sub.srt') {
        resp.headers.contentType = ContentType('text', 'srt', charset: 'utf-8');
        resp.write(sampleSrt);
        await resp.close();
        return;
      }
      resp.headers.contentType = ContentType('video', 'mp4');
      resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      final range = req.headers.value(HttpHeaders.rangeHeader);
      if (range != null && range.startsWith('bytes=')) {
        final parts = range.substring(6).split('-');
        final start = int.parse(parts[0]);
        final end = parts[1].isNotEmpty ? int.parse(parts[1]) : payload.length - 1;
        final slice = utf8.encode(payload.substring(start, end + 1));
        resp.statusCode = HttpStatus.partialContent;
        resp.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/${payload.length}');
        resp.headers.contentLength = slice.length;
        if (req.method != 'HEAD') resp.add(slice);
      } else {
        final bytes = utf8.encode(payload);
        resp.statusCode = HttpStatus.ok;
        resp.headers.contentLength = bytes.length;
        if (req.method != 'HEAD') resp.add(bytes);
      }
      await resp.close();
    });

    final proxy = LocalMediaProxy();
    final client = HttpClient();

    try {
      final mediaUrl = 'http://127.0.0.1:${upstream.port}/video.mp4';
      proxy.subtitleUpstreamUrl = 'http://127.0.0.1:${upstream.port}/sub.srt';

      // Start relay (use loopback as rendererHost for same-subnet or private LAN)
      final relayUrlStr = await proxy.start(mediaUrl, rendererHost: '127.0.0.1');
      expect(relayUrlStr, isNotNull);
      final relayUri = Uri.parse(relayUrlStr!);
      final localRelayUri = relayUri;

      // 1. Wrong secret must return 404
      final badReq = await client.getUrl(localRelayUri.replace(path: '/wrongsecret/media.mp4'));
      final badResp = await badReq.close();
      await badResp.drain();
      expect(badResp.statusCode, HttpStatus.notFound);

      // 2. Range GET returns 206 + exact slice + CORS + DLNA headers
      final rangeReq = await client.getUrl(localRelayUri);
      rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-9');
      final rangeResp = await rangeReq.close();
      final body = await rangeResp.transform(utf8.decoder).join();
      expect(rangeResp.statusCode, HttpStatus.partialContent);
      expect(body, '0123456789');
      expect(rangeResp.headers.value('access-control-allow-origin'), '*');
      expect(rangeResp.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
      expect(rangeResp.headers.value('contentFeatures.dlna.org'), dlnaOrgContentFeatures);

      // 3. SRT -> WebVTT conversion strips ASS overrides & font tags
      final vttUri = Uri.parse(proxy.vttUrlFor(localRelayUri));
      final vttReq = await client.getUrl(vttUri);
      final vttResp = await vttReq.close();
      final vttBody = await vttResp.transform(utf8.decoder).join();
      expect(vttResp.statusCode, HttpStatus.ok);
      expect(vttBody, startsWith('WEBVTT'));
      expect(vttBody, contains('00:00:01.250 --> 00:00:03.500'));
      expect(vttBody, isNot(contains('{\\an8}')));
      expect(vttBody, isNot(contains('<font')));

      // 4. Regression test: stop() then start() again must succeed with fresh HttpClient
      await proxy.stop();
      final restartedStr = await proxy.start(mediaUrl, rendererHost: '127.0.0.1');
      expect(restartedStr, isNotNull);
      final restartedLocal = Uri.parse(restartedStr!);
      final restartReq = await client.getUrl(restartedLocal);
      final restartResp = await restartReq.close();
      final restartBody = await restartResp.transform(utf8.decoder).join();
      expect(restartResp.statusCode, HttpStatus.ok);
      expect(restartBody, payload);
    } finally {
      await proxy.stop();
      client.close(force: true);
      await upstream.close(force: true);
    }
  });

  group('CastRelayNotifier.parseSsdpResponse', () {
    test('detects Amazon Fire TV Stick DIAL response', () {
      const raw = 'HTTP/1.1 200 OK\r\n'
          'CACHE-CONTROL: max-age=1800\r\n'
          'LOCATION: http://192.168.1.42:8008/ssdp/device-desc.xml\r\n'
          'SERVER: Linux/3.10.54+ UPnP/1.0 FireTV/1.0\r\n'
          'ST: urn:dial-multiscreen-org:service:dial:1\r\n'
          'USN: uuid:12345678-1234-1234-1234-1234567890ab::urn:dial-multiscreen-org:service:dial:1\r\n\r\n';

      final r = CastRelayNotifier.parseSsdpResponse(raw, remoteAddress: '192.168.1.42');
      expect(r, isNotNull);
      expect(r!.protocol, CastProtocol.dial);
      expect(r.host, '192.168.1.42');
      expect(r.port, 8008);
      expect(r.manufacturer, 'Amazon');
      expect(r.name, contains('Amazon Fire TV'));
      expect(r.protocolLabel, 'Mirror Only');
      expect(r.locationUrl, 'http://192.168.1.42:8008/ssdp/device-desc.xml');
    });

    test('detects DLNA MediaRenderer response', () {
      const raw = 'HTTP/1.1 200 OK\r\n'
          'LOCATION: http://192.168.1.50:49152/description.xml\r\n'
          'SERVER: UPnP/1.0 DLNADOC/1.50\r\n'
          'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n';

      final r = CastRelayNotifier.parseSsdpResponse(raw, remoteAddress: '192.168.1.50');
      expect(r, isNotNull);
      expect(r!.protocol, CastProtocol.dlna);
      expect(r.host, '192.168.1.50');
      expect(r.port, 49152);
    });

    test('ignores router InternetGatewayDevice from ssdp:all', () {
      const raw = 'HTTP/1.1 200 OK\r\n'
          'LOCATION: http://192.168.1.1:5000/rootDesc.xml\r\n'
          'ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n';

      expect(CastRelayNotifier.parseSsdpResponse(raw, remoteAddress: '192.168.1.1'), isNull);
    });
  });

  group('LocalMediaProxy IP selection (Wi-Fi vs Tailscale)', () {
    test('identifies Tailscale CGNAT addresses', () {
      expect(LocalMediaProxy.isTailscaleIp('100.64.0.1'), isTrue);
      expect(LocalMediaProxy.isTailscaleIp('100.101.202.5'), isTrue);
      expect(LocalMediaProxy.isTailscaleIp('100.127.255.254'), isTrue);
      expect(LocalMediaProxy.isTailscaleIp('100.63.255.254'), isFalse);
      expect(LocalMediaProxy.isTailscaleIp('192.168.1.42'), isFalse);
    });

    test('prefers physical Wi-Fi preferredLanIp and ignores Tailscale IP', () {
      expect(
        LocalMediaProxy.selectRelayIp(
          ['100.101.202.5', '192.168.1.25'],
          preferredLanIp: '192.168.1.30',
        ),
        '192.168.1.30',
      );
      expect(
        LocalMediaProxy.selectRelayIp(
          ['100.101.202.5', '192.168.1.25'],
          preferredLanIp: '100.99.88.77',
        ),
        '192.168.1.25',
      );
      expect(
        LocalMediaProxy.selectRelayIp(
          ['100.101.202.5', '8.8.8.8', '1.1.1.1'],
          preferredLanIp: '203.0.113.10',
        ),
        isNull,
      );
      expect(LocalMediaProxy.isLanIp('192.168.1.5'), isTrue);
      expect(LocalMediaProxy.isLanIp('10.0.0.5'), isTrue);
      expect(LocalMediaProxy.isLanIp('172.16.0.5'), isTrue);
      expect(LocalMediaProxy.isLanIp('172.32.0.5'), isFalse);
      expect(LocalMediaProxy.isLanIp('100.64.0.5'), isFalse);
      expect(LocalMediaProxy.isLanIp('8.8.8.8'), isFalse);
      expect(LocalMediaProxy.normalizeIp('::ffff:192.168.0.151'), '192.168.0.151');
      expect(LocalMediaProxy.isAllowedLanClient('::ffff:192.168.0.151'), isTrue);
      expect(LocalMediaProxy.isAllowedLanClient('127.0.0.1'), isTrue);
      expect(LocalMediaProxy.isAllowedLanClient('::ffff:100.64.0.5'), isFalse);
      expect(LocalMediaProxy.isAllowedLanClient('::ffff:8.8.8.8'), isFalse);
    });
  });

  group('LocalMediaProxy Browser Receiver (/r/<code> + /ws)', () {
    test('serves self-contained dark HTML5 receiver, rejects bad codes, and syncs WebSocket commands/state',
        () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        req.response.headers.contentType = ContentType('video', 'mp4');
        req.response.write('test');
        await req.response.close();
      });

      final proxy = LocalMediaProxy();
      final client = HttpClient();
      WebSocket? ws;
      try {
        proxy.setBrowserTitle('Test <Movie>');
        final relayUrl = await proxy.start(
          'http://127.0.0.1:${upstream.port}/video.mp4',
          preferredLanIp: '192.168.1.42',
        );
        expect(relayUrl, isNotNull);
        final uri = Uri.parse(relayUrl!).replace(host: '127.0.0.1');
        final code = proxy.browserCode;
        expect(RegExp(r'^\d{6}$').hasMatch(code), isTrue);

        // Health check /ping returns 200 "pong" with contentLength 4
        final pingReq = await client.getUrl(uri.replace(path: '/ping', query: ''));
        final pingResp = await pingReq.close();
        final pingBody = await pingResp.transform(utf8.decoder).join();
        expect(pingResp.statusCode, HttpStatus.ok);
        expect(pingResp.contentLength, 4);
        expect(pingBody, 'pong');

        // Wrong code on /r/ returns 404
        final badPageReq = await client.getUrl(uri.replace(path: '/r/000000', query: ''));
        final badPageResp = await badPageReq.close();
        await badPageResp.drain();
        expect(badPageResp.statusCode, HttpStatus.notFound);

        // Valid code on /r/<code> returns self-contained dark HTML5 page
        final pageReq = await client.getUrl(uri.replace(path: '/r/$code', query: ''));
        final pageResp = await pageReq.close();
        final html = await pageResp.transform(utf8.decoder).join();
        expect(pageResp.statusCode, HttpStatus.ok);
        expect(html, contains('<video'));
        expect(html, contains('Test &lt;Movie&gt;'));
        expect(html, contains('Code: $code'));
        expect(html, isNot(contains('https://')));
        expect(html, isNot(contains('http://')));

        // Wrong code on /ws returns 403 Forbidden
        final badWsReq = await client.getUrl(uri.replace(path: '/ws', query: 'code=000000'));
        final badWsResp = await badWsReq.close();
        await badWsResp.drain();
        expect(badWsResp.statusCode, HttpStatus.forbidden);

        // Valid WebSocket connects, exchanges state and commands
        final connectedEvents = <bool>[];
        final states = <Map<String, dynamic>>[];
        proxy.onBrowserConnectedChanged = connectedEvents.add;
        proxy.onBrowserState = states.add;

        ws = await WebSocket.connect('ws://127.0.0.1:${uri.port}/ws?code=$code');
        final received = <Map<String, dynamic>>[];
        final sub = ws.listen((raw) {
          if (raw is String) received.add(jsonDecode(raw) as Map<String, dynamic>);
        });

        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(proxy.hasBrowserClient, isTrue);
        expect(connectedEvents, contains(true));

        proxy.sendBrowserCommand('seek', value: 42.5);
        ws.add(jsonEncode({'position': 42.5, 'duration': 120.0, 'isPlaying': true, 'buffering': false, 'volume': 0.8}));
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(received.any((m) => m['cmd'] == 'seek' && m['value'] == 42.5), isTrue);
        expect(states.any((s) => s['position'] == 42.5 && s['isPlaying'] == true), isTrue);

        await sub.cancel();
        await ws.close();
        ws = null;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(proxy.hasBrowserClient, isFalse);
      } finally {
        await ws?.close();
        await proxy.stop();
        client.close(force: true);
        await upstream.close(force: true);
      }
    });
  });

  group('DlnaClient (AVTransport:1 SOAP)', () {
    test('parses and resolves AVTransport controlURL from UPnP XML', () {
      const xml = '''
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <device>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
        <controlURL>/upnp/control/rendercontrol1</controlURL>
      </service>
      <service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <controlURL>/upnp/control/avtransport1</controlURL>
      </service>
    </serviceList>
  </device>
</root>
''';
      final ctrl = DlnaAvTransportClient.parseServiceControlUrl(
        xml,
        Uri.parse('http://192.168.1.42:49152/description.xml'),
        'avtransport:1',
      );
      expect(ctrl, 'http://192.168.1.42:49152/upnp/control/avtransport1');
    });

    test('executes SetAVTransportURI, SetNextAVTransportURI, Play, Pause, Seek, and Stop SOAP actions', () async {
      final actions = <String>[];
      final bodies = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        actions.add(req.headers.value('soapaction') ?? '');
        bodies.add(await utf8.decoder.bind(req).join());
        req.response.statusCode = HttpStatus.ok;
        req.response.write('<s:Envelope/>');
        await req.response.close();
      });

      final client = DlnaAvTransportClient();
      try {
        final ctrlUrl = 'http://127.0.0.1:${server.port}/upnp/control/avtransport1';
        await client.loadAndPlay(
          controlUrl: ctrlUrl,
          mediaUrl: 'http://192.168.1.10:8080/abc/media.mp4?t=1&x=2',
          title: 'Movie & More',
          contentType: 'video/mp4',
        );
        await client.setNextUri(
          mediaUrl: 'http://192.168.1.10:8080/abc/next.mp4',
          title: 'Next Episode',
          contentType: 'video/mp4',
        );
        await client.pause();
        await client.seek(125);
        await client.play();
        await client.stop();

        expect(actions, [
          '"urn:schemas-upnp-org:service:AVTransport:1#SetAVTransportURI"',
          '"urn:schemas-upnp-org:service:AVTransport:1#Play"',
          '"urn:schemas-upnp-org:service:AVTransport:1#SetNextAVTransportURI"',
          '"urn:schemas-upnp-org:service:AVTransport:1#Pause"',
          '"urn:schemas-upnp-org:service:AVTransport:1#Seek"',
          '"urn:schemas-upnp-org:service:AVTransport:1#Play"',
          '"urn:schemas-upnp-org:service:AVTransport:1#Stop"',
        ]);
        expect(bodies.first, contains('Movie &amp;amp; More'));
        expect(bodies.first, contains('DLNA.ORG_OP=01'));
        expect(bodies[4], contains('00:02:05'));
      } finally {
        client.disconnect();
        await server.close(force: true);
      }
    });
  });
}
