import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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
      // Rewrite host to loopback so the test container can always reach it regardless of NIC firewall.
      final localRelayUri = relayUri.replace(host: '127.0.0.1');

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
      final restartedLocal = Uri.parse(restartedStr!).replace(host: '127.0.0.1');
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
}
