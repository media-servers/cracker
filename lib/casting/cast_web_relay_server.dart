import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dart_cast/dart_cast.dart';
import 'package:ffmpeg_kit_flutter_new_https/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_https/ffmpeg_session.dart';
import 'package:ffmpeg_kit_flutter_new_https/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Pure-Dart casting relay server powered by `dart_cast`'s [MediaProxy] and
/// [SubtitleConverter], with on-device FFmpeg HLS audio transcoding and
/// embedded subtitle extraction via `ffmpeg_kit_flutter_new_https`.
class CastWebRelayServer {
  final MediaProxy _mediaProxy = MediaProxy();
  HttpServer? _webServer;
  HttpClient? _httpClient;
  final Set<WebSocket> _browserSockets = {};
  final List<String> _diagnosticLogs = [];

  String _upstreamUrl = '';
  String _browserMediaUrl = '';
  String? _subtitleUpstreamUrl;
  String? _artUpstreamUrl;
  String _title = 'Cracker Cast';
  String _mdnsHostLabel = 'cracker';
  String? _customLogoPath;
  String _browserCode = '';
  String _mediaUid = 'default';
  int _mediaVersion = 1;
  int _subtitleVersion = 1;
  int _selectedAudioIndex = -1;
  int _selectedSubtitleIndex = -1;
  int _subtitleRelativeIndex = 0;
  double _totalDurationSec = 0;

  // On-device FFmpeg HLS + subtitle state
  Directory? _hlsDir;
  Directory? _subsCacheDir;
  FFmpegSession? _activeAudioSession;
  FFmpegSession? _activeSubSession;
  bool _useLocalHls = false;
  bool _localSubtitleReady = false;
  String _localSubtitleFormat = 'vtt';
  String? _subtitleWarning;
  String? _subtitleCodec;

  // FFmpeg diagnostics for /debug/ffmpeg
  String? _lastFfmpegCmd;
  int? _lastFfmpegRc;
  String? _lastFfmpegFailTrace;
  List<String> _lastFfmpegLogs = const [];
  String? _lastSubCmd;
  int? _lastSubRc;
  String? _lastSubFailTrace;
  List<String> _lastSubLogs = const [];

  static const Set<String> _pgsSubtitleCodecs = {
    'pgssub',
    'hdmv_pgs_subtitle',
  };

  static const Set<String> _unsupportedBitmapSubtitleCodecs = {
    'dvdsub',
    'vobsub',
    'dvb_subtitle',
  };

  // Cached MediaProxy URLs for current media
  String? _proxiedDirectUrl;
  String? _proxiedBrowserUrl;

  // SyncPlay state
  bool _syncPlaying = false;
  double _syncPositionSec = 0;
  int _syncUpdatedAtMs = 0;

  // Active Cracker theme tokens
  Map<String, dynamic> _theme = const {
    'primary': '#f59e0b',
    'surface': '#121212',
    'onSurface': '#ffffff',
    'background': '#000000',
    'isDark': true,
  };

  void updateTheme(Map<String, dynamic> theme) {
    if (theme.isEmpty) return;
    _theme = Map<String, dynamic>.from(theme);
    _sendWsCommand('updateTheme', extra: {'theme': _theme});
  }

  // Callbacks
  void Function(bool connected)? onBrowserConnectedChanged;
  void Function(Map<String, dynamic> state)? onBrowserState;
  void Function(String rawJson)? onSyncAction;

  bool get isRunning => _webServer != null;
  int get boundPort => _webServer?.port ?? 0;
  String get browserCode => _browserCode;
  String? get proxiedDirectUrl => _proxiedDirectUrl;
  String? get proxiedBrowserUrl => _proxiedBrowserUrl;
  String? get subtitleWarning => _subtitleWarning;
  List<String> get diagnosticLogs => List.unmodifiable(_diagnosticLogs);

  static final _random = Random.secure();
  static String _newCode() => (100000 + _random.nextInt(900000)).toString();

  void _log(String msg) {
    debugPrint('[dart_cast.Relay] $msg');
    _diagnosticLogs.add('${DateTime.now().toIso8601String()} $msg');
    if (_diagnosticLogs.length > 80) {
      _diagnosticLogs.removeAt(0);
    }
  }

  /// Extracts any `api_key` / `ApiKey` token from [rawUrl], strips all
  /// `api_key` / `ApiKey` query parameters from the URL, and returns the
  /// clean URL alongside an `Authorization: MediaBrowser Token="..."` header map.
  static ({String cleanUrl, Map<String, String> headers}) stripTokenAndBuildAuth(
    String rawUrl,
  ) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) {
      return (cleanUrl: rawUrl, headers: const {});
    }
    String? token;
    final cleanQp = <String, String>{};
    uri.queryParameters.forEach((k, v) {
      final lower = k.toLowerCase();
      if (lower == 'api_key' || lower == 'apikey') {
        if (v.isNotEmpty) token ??= v;
      } else {
        cleanQp[k] = v;
      }
    });
    final cleanUri = cleanQp.isEmpty
        ? uri.replace(queryParameters: null)
        : uri.replace(queryParameters: cleanQp);
    final cleanStr = cleanUri.toString().replaceFirst(RegExp(r'\?$'), '');
    final headers = <String, String>{};
    if (token != null && token!.isNotEmpty) {
      headers['Authorization'] = 'MediaBrowser Token="$token"';
    }
    return (cleanUrl: cleanStr, headers: headers);
  }

  static String _sanitizeUid(String raw) {
    final clean = raw.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    if (clean.isEmpty) return 'default';
    return clean.length > 64 ? clean.substring(0, 64) : clean;
  }

  Future<Directory> _ensureHlsDir() async {
    if (_hlsDir != null) {
      if (!await _hlsDir!.exists()) {
        await _hlsDir!.create(recursive: true);
      }
      return _hlsDir!;
    }
    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/cracker_cast_hls');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _hlsDir = dir;
    return dir;
  }

  Future<Directory> _ensureSubsCacheDir() async {
    if (_subsCacheDir != null) {
      if (!await _subsCacheDir!.exists()) {
        await _subsCacheDir!.create(recursive: true);
      }
      return _subsCacheDir!;
    }
    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/cracker_cast_subs');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _subsCacheDir = dir;
    return dir;
  }

  File _subCacheFile(Directory dir, String uid, int subIdx, String ext) {
    return File('${dir.path}/${_sanitizeUid(uid)}_$subIdx.$ext');
  }

  Future<void> _purgeExpiredSubtitleCache() async {
    try {
      final dir = await _ensureSubsCacheDir();
      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      await for (final entity in dir.list()) {
        if (entity is File) {
          final stat = await entity.stat();
          if (stat.modified.isBefore(cutoff)) {
            await entity.delete();
            _log('[SUB-CACHE] purged expired ${entity.path}');
          }
        }
      }
    } catch (_) {}
  }

  String _maskFfmpegArgs(List<String> args) {
    return args
        .map((a) {
          if (a.contains('MediaBrowser Token=')) {
            return a.replaceAll(
              RegExp(r'Token="[^"]*"'),
              'Token="<REDACTED>"',
            );
          }
          return _maskUrl(a);
        })
        .join(' ');
  }

  static String? _formatFfmpegAuthHeader(String? rawAuth) {
    if (rawAuth == null || rawAuth.trim().isEmpty) return null;
    final trimmed = rawAuth.trim();
    final line = trimmed.toLowerCase().startsWith('authorization:')
        ? trimmed
        : 'Authorization: $trimmed';
    return '$line\r\n';
  }

  static String _dedupeStaticQuery(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasQuery) return url;
    final params = Map<String, String>.from(uri.queryParameters);
    if (params.containsKey('static') && params.containsKey('Static')) {
      params.remove('static');
      return uri.replace(queryParameters: params).toString();
    }
    return url;
  }

  static String _stripAudioStreamIndex(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasQuery) return url;
    final params = Map<String, String>.from(uri.queryParameters);
    params.removeWhere((k, _) => k.toLowerCase() == 'audiostreamindex');
    final clean = params.isEmpty
        ? uri.replace(queryParameters: null)
        : uri.replace(queryParameters: params);
    return clean.toString().replaceFirst(RegExp(r'\?$'), '');
  }

  Future<void> _cancelAndCleanLocalHls() async {
    final session = _activeAudioSession;
    _activeAudioSession = null;
    if (session != null) {
      final sid = session.getSessionId();
      if (sid != null) {
        try {
          await FFmpegKit.cancel(sid);
        } catch (_) {}
      }
    }
    final dir = _hlsDir;
    if (dir != null && await dir.exists()) {
      await for (final entity in dir.list()) {
        if (entity is File &&
            (entity.path.endsWith('.ts') ||
                entity.path.endsWith('.tmp') ||
                entity.path.endsWith('.m3u8'))) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    }
  }

  Future<void> _cancelAndCleanSubtitles() async {
    final session = _activeSubSession;
    _activeSubSession = null;
    if (session != null) {
      final sid = session.getSessionId();
      if (sid != null) {
        try {
          await FFmpegKit.cancel(sid);
        } catch (_) {}
      }
    }
    _localSubtitleReady = false;
    _localSubtitleFormat = 'vtt';
    _subtitleWarning = null;
  }

  List<String> _tailLines(String? raw, [int maxLines = 30]) {
    if (raw == null || raw.trim().isEmpty) return const [];
    final lines = raw
        .split('\n')
        .map((l) => l.trimRight())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.length <= maxLines) return lines;
    return lines.sublist(lines.length - maxLines);
  }

  Future<void> _startLocalHls({double startSec = 0, bool forceFirstAudio = false}) async {
    await _cancelAndCleanLocalHls();
    final dir = await _ensureHlsDir();
    final auth = stripTokenAndBuildAuth(_upstreamUrl);
    final ffmpegAuthHeader = _formatFfmpegAuthHeader(auth.headers['Authorization']);
    final inputUrl = _dedupeStaticQuery(auth.cleanUrl);
    final mapAudio = (!forceFirstAudio && _selectedAudioIndex >= 0)
        ? '0:$_selectedAudioIndex?'
        : '0:a:0?';

    final args = <String>[
      '-y',
      if (ffmpegAuthHeader != null) ...['-headers', ffmpegAuthHeader],
      '-reconnect',
      '1',
      '-reconnect_streamed',
      '1',
      '-reconnect_delay_max',
      '2',
      '-analyzeduration',
      '2000000',
      '-probesize',
      '2000000',
      '-fflags',
      '+genpts+discardcorrupt',
      if (startSec > 1) ...['-ss', startSec.toStringAsFixed(1)],
      '-i',
      inputUrl,
      '-map',
      '0:v:0',
      '-map',
      mapAudio,
      '-c:v',
      'copy',
      '-c:a',
      'aac',
      '-ac',
      '2',
      '-b:a',
      '192k',
      '-avoid_negative_ts',
      'make_zero',
      '-sn',
      '-f',
      'hls',
      '-hls_time',
      '2',
      '-hls_list_size',
      '0',
      '-hls_playlist_type',
      'event',
      '-hls_flags',
      'temp_file',
      '-hls_segment_filename',
      '${dir.path}/seg_%05d.ts',
      '${dir.path}/master.m3u8',
    ];

    final maskedCmd = _maskFfmpegArgs(args);
    _lastFfmpegCmd = maskedCmd;
    _lastFfmpegRc = null;
    _lastFfmpegFailTrace = null;
    _lastFfmpegLogs = const [];

    _log(
      '[FFMPEG-RELAY] start audioIdx=$_selectedAudioIndex '
      'ss=${startSec.toStringAsFixed(2)} cmd=$maskedCmd',
    );

    var sessionFinished = false;
    int? finishedRc;
    final session = await FFmpegKit.executeWithArgumentsAsync(
      args,
      (completedSession) async {
        final rc = await completedSession.getReturnCode();
        final rcVal = rc?.getValue();
        final failTrace = await completedSession.getFailStackTrace();
        final logs = await completedSession.getAllLogsAsString();
        _lastFfmpegRc = rcVal;
        _lastFfmpegFailTrace = failTrace;
        _lastFfmpegLogs = _tailLines(logs);
        sessionFinished = true;
        finishedRc = rcVal;
        _log(
          '[FFMPEG-RELAY] exit session=${completedSession.getSessionId()} rc=$rcVal',
        );
      },
    );
    _activeAudioSession = session;

    // Poll up to 10s (every 100ms) until master.m3u8 exists and has at least one .ts entry.
    final playlistFile = File('${dir.path}/master.m3u8');
    for (var i = 0; i < 100; i++) {
      if (_activeAudioSession != session) return;
      if (await playlistFile.exists()) {
        try {
          final text = await playlistFile.readAsString();
          if (text.contains('#EXTINF:')) {
            return;
          }
        } catch (_) {}
      }
      if (sessionFinished) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    // If explicit audio stream index failed before writing master.m3u8, retry once with 0:a:0?.
    if (!forceFirstAudio &&
        _selectedAudioIndex >= 0 &&
        sessionFinished &&
        (finishedRc == null || finishedRc != 0) &&
        !await playlistFile.exists()) {
      _log('[FFMPEG-RELAY] retrying with 0:a:0? after rc=$finishedRc');
      await _startLocalHls(startSec: startSec, forceFirstAudio: true);
    }
  }

  Future<bool> _extractLocalSubtitle({String? mapOverride}) async {
    final targetSubIdx = _selectedSubtitleIndex;
    final targetUid = _mediaUid;
    final relIdx = _subtitleRelativeIndex >= 0 ? _subtitleRelativeIndex : 0;
    if (targetSubIdx < 0) return false;
    final subsDir = await _ensureSubsCacheDir();
    final outFile = _subCacheFile(subsDir, targetUid, targetSubIdx, 'vtt');
    if (await outFile.exists()) {
      try {
        await outFile.delete();
      } catch (_) {}
    }

    final auth = stripTokenAndBuildAuth(_upstreamUrl);
    final ffmpegAuthHeader = _formatFfmpegAuthHeader(auth.headers['Authorization']);
    final inputUrl = _stripAudioStreamIndex(_dedupeStaticQuery(auth.cleanUrl));
    final mapSpec = mapOverride ?? '0:$targetSubIdx?';
    final args = <String>[
      '-y',
      if (ffmpegAuthHeader != null) ...['-headers', ffmpegAuthHeader],
      '-reconnect',
      '1',
      '-reconnect_streamed',
      '1',
      '-reconnect_delay_max',
      '2',
      '-analyzeduration',
      '10000000',
      '-probesize',
      '10000000',
      '-i',
      inputUrl,
      '-vn',
      '-an',
      '-map',
      mapSpec,
      '-c:s',
      'webvtt',
      outFile.path,
    ];

    _lastSubCmd = _maskFfmpegArgs(args);
    _lastSubRc = null;
    _lastSubFailTrace = null;
    _lastSubLogs = const [];

    _log(
      '[FFMPEG-SUB] start uid=$targetUid subIdx=$targetSubIdx map=$mapSpec '
      'codec=${_subtitleCodec ?? "unknown"} out=${outFile.path}',
    );

    final completer = Completer<int?>();
    final session = await FFmpegKit.executeWithArgumentsAsync(
      args,
      (completedSession) async {
        final rc = await completedSession.getReturnCode();
        final rcVal = rc?.getValue();
        _lastSubRc = rcVal;
        _lastSubFailTrace = await completedSession.getFailStackTrace();
        _lastSubLogs = _tailLines(await completedSession.getAllLogsAsString());
        if (!completer.isCompleted) {
          completer.complete(rcVal);
        }
      },
    );
    _activeSubSession = session;

    final rcVal = await completer.future.timeout(
      const Duration(minutes: 5),
      onTimeout: () {
        final sid = session.getSessionId();
        if (sid != null) {
          unawaited(FFmpegKit.cancel(sid));
        }
        return null;
      },
    );
    if (_activeSubSession == session) {
      _activeSubSession = null;
    }
    if (_selectedSubtitleIndex != targetSubIdx || _mediaUid != targetUid) {
      return false;
    }

    if (rcVal != null && ReturnCode.isSuccess(ReturnCode(rcVal)) && await outFile.exists()) {
      final bytes = await outFile.readAsBytes();
      final decoded = utf8.decode(bytes, allowMalformed: true);
      if (bytes.isNotEmpty && decoded.trimLeft().startsWith('WEBVTT') && decoded.contains('-->')) {
        _localSubtitleReady = true;
        _subtitleWarning = null;
        _log('[FFMPEG-SUB] ready uid=$targetUid bytes=${bytes.length}');
        return true;
      }
      _log('[FFMPEG-SUB] empty VTT (0 cues, bytes=${bytes.length}) map=$mapSpec');
      try {
        await outFile.delete();
      } catch (_) {}
    }

    final fallbackMap = '0:s:$relIdx?';
    if (mapOverride == null && mapSpec != fallbackMap) {
      _log('[FFMPEG-SUB] retrying with subtitle-relative map=$fallbackMap');
      return _extractLocalSubtitle(mapOverride: fallbackMap);
    }

    _log('[FFMPEG-SUB] failed rc=$rcVal map=$mapSpec');
    _localSubtitleReady = false;
    if (_lastSubLogs.isEmpty) {
      _lastSubLogs = ['FFmpeg produced 0 subtitle cues (rc=${rcVal ?? "timeout"}, map=$mapSpec).'];
    }
    _subtitleWarning =
        'Subtitle extraction failed or produced 0 cues (rc=${rcVal ?? "timeout"}). Check /debug/ffmpeg.';
    return false;
  }

  Future<bool> _extractLocalPgsSubtitle({String? mapOverride}) async {
    final targetSubIdx = _selectedSubtitleIndex;
    final targetUid = _mediaUid;
    final relIdx = _subtitleRelativeIndex >= 0 ? _subtitleRelativeIndex : 0;
    if (targetSubIdx < 0) return false;
    final subsDir = await _ensureSubsCacheDir();
    final outFile = _subCacheFile(subsDir, targetUid, targetSubIdx, 'sup');
    if (await outFile.exists()) {
      try {
        await outFile.delete();
      } catch (_) {}
    }

    final auth = stripTokenAndBuildAuth(_upstreamUrl);
    final ffmpegAuthHeader = _formatFfmpegAuthHeader(auth.headers['Authorization']);
    final inputUrl = _stripAudioStreamIndex(_dedupeStaticQuery(auth.cleanUrl));
    final mapSpec = mapOverride ?? '0:$targetSubIdx?';
    final subArgs = <String>[
      '-y',
      if (ffmpegAuthHeader != null) ...['-headers', ffmpegAuthHeader],
      '-reconnect',
      '1',
      '-reconnect_streamed',
      '1',
      '-reconnect_delay_max',
      '2',
      '-analyzeduration',
      '10000000',
      '-probesize',
      '10000000',
      '-i',
      inputUrl,
      '-vn',
      '-an',
      '-map',
      mapSpec,
      '-c:s',
      'copy',
      outFile.path,
    ];

    _lastSubCmd = _maskFfmpegArgs(subArgs);
    _lastSubRc = null;
    _lastSubFailTrace = null;
    _lastSubLogs = const [];

    _log(
      '[FFMPEG-SUB] start PGS uid=$targetUid subIdx=$targetSubIdx map=$mapSpec '
      'codec=${_subtitleCodec ?? "pgssub"} out=${outFile.path}',
    );

    final completer = Completer<int?>();
    final session = await FFmpegKit.executeWithArgumentsAsync(
      subArgs,
      (completedSession) async {
        final rc = await completedSession.getReturnCode();
        final rcVal = rc?.getValue();
        _lastSubRc = rcVal;
        _lastSubFailTrace = await completedSession.getFailStackTrace();
        _lastSubLogs = _tailLines(await completedSession.getAllLogsAsString(), 15);
        if (!completer.isCompleted) {
          completer.complete(rcVal);
        }
      },
    );
    _activeSubSession = session;

    final rcVal = await completer.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () => null,
    );
    if (_activeSubSession == session) {
      _activeSubSession = null;
    }
    if (_selectedSubtitleIndex != targetSubIdx || _mediaUid != targetUid) {
      return false;
    }

    if (rcVal != null && ReturnCode.isSuccess(ReturnCode(rcVal)) && await outFile.exists()) {
      final len = await outFile.length();
      if (len > 0) {
        _localSubtitleFormat = 'pgs';
        _localSubtitleReady = true;
        _subtitleWarning = null;
        _log('[FFMPEG-SUB] PGS ready uid=$targetUid bytes=$len');
        return true;
      }
      try {
        await outFile.delete();
      } catch (_) {}
    }

    final fallbackMap = '0:s:$relIdx?';
    if (mapOverride == null && mapSpec != fallbackMap) {
      _log('[FFMPEG-SUB] retrying PGS with subtitle-relative map=$fallbackMap');
      return _extractLocalPgsSubtitle(mapOverride: fallbackMap);
    }

    _log('[FFMPEG-SUB] PGS failed rc=$rcVal');
    _localSubtitleReady = false;
    if (_lastSubLogs.isEmpty) {
      _lastSubLogs = ['PGS extraction produced 0 bytes (rc=${rcVal ?? "timeout"}, map=$mapSpec).'];
    }
    _subtitleWarning =
        'PGS subtitle extraction failed (rc=${rcVal ?? "timeout"}). Check /debug/ffmpeg.';
    return false;
  }

  Future<void> _prepareSubtitleState({bool asyncExtraction = true}) async {
    await _cancelAndCleanSubtitles();
    if (_selectedSubtitleIndex < 0) return;

    final subsDir = await _ensureSubsCacheDir();
    final codecLower = _subtitleCodec?.trim().toLowerCase() ?? '';
    final isPgs = _pgsSubtitleCodecs.contains(codecLower);
    final ext = isPgs ? 'sup' : 'vtt';
    final cacheFile = _subCacheFile(subsDir, _mediaUid, _selectedSubtitleIndex, ext);
    if (await cacheFile.exists()) {
      final stat = await cacheFile.stat();
      final isFresh = DateTime.now().difference(stat.modified) < const Duration(hours: 24);
      if (isFresh && stat.size > 0) {
        if (isPgs) {
          _localSubtitleFormat = 'pgs';
          _localSubtitleReady = true;
          _subtitleWarning = null;
          _log('[SUB-CACHE] hit PGS uid=$_mediaUid idx=$_selectedSubtitleIndex bytes=${stat.size}');
          return;
        } else {
          final txt = await cacheFile.readAsString();
          if (txt.contains('-->')) {
            _localSubtitleFormat = 'vtt';
            _localSubtitleReady = true;
            _subtitleWarning = null;
            _log('[SUB-CACHE] hit VTT uid=$_mediaUid idx=$_selectedSubtitleIndex bytes=${stat.size}');
            return;
          }
        }
      }
    }

    if (isPgs) {
      _localSubtitleFormat = 'pgs';
      if (asyncExtraction) {
        unawaited(_extractLocalPgsSubtitle().then((ok) {
          if (ok) {
            _subtitleVersion++;
            _sendWsCommand('reloadSubtitles', extra: {
              'mediaUid': _mediaUid,
              'subtitleEnabled': _isSubtitleEnabled,
              'subtitleFormat': _localSubtitleFormat,
              'subtitleVersion': _subtitleVersion,
            });
          }
        }));
      } else {
        await _extractLocalPgsSubtitle();
      }
      return;
    }

    if (_unsupportedBitmapSubtitleCodecs.contains(codecLower)) {
      _localSubtitleReady = false;
      _localSubtitleFormat = 'vtt';
      _subtitleWarning =
          'Bitmap subtitles ($codecLower) are not supported in browser casting.';
      _log('[FFMPEG-SUB] skipped unsupported bitmap codec=$codecLower');
      return;
    }

    _localSubtitleFormat = 'vtt';
    final upstreamBytes = await _fetchUpstreamSubtitleBytes();
    if (upstreamBytes != null && upstreamBytes.isNotEmpty) {
      final decoded = SubtitleConverter.decodeText(upstreamBytes);
      final trimmed = decoded.trimLeft();
      final vtt = trimmed.startsWith('WEBVTT')
          ? decoded
          : SubtitleConverter.srtToVtt(decoded);
      if (vtt.contains('-->')) {
        await cacheFile.writeAsBytes(utf8.encode(vtt));
        _localSubtitleReady = true;
        _subtitleWarning = null;
        return;
      }
    }

    if (asyncExtraction) {
      unawaited(_extractLocalSubtitle().then((ok) {
        if (ok) {
          _subtitleVersion++;
          _sendWsCommand('reloadSubtitles', extra: {
            'mediaUid': _mediaUid,
            'subtitleEnabled': _isSubtitleEnabled,
            'subtitleFormat': _localSubtitleFormat,
            'subtitleVersion': _subtitleVersion,
          });
        }
      }));
    } else {
      await _extractLocalSubtitle();
    }
  }

  bool get _isSubtitleEnabled =>
      _selectedSubtitleIndex >= 0 &&
      _subtitleWarning == null &&
      ((_subtitleUpstreamUrl?.isNotEmpty ?? false) || _localSubtitleReady);

  Future<void> startOrUpdate({
    required String upstreamUrl,
    required String browserMediaUrl,
    String? mediaUid,
    String? title,
    String? subtitleUpstreamUrl,
    String? subtitleCodec,
    String? artUpstreamUrl,
    String mdnsHostLabel = 'cracker',
    String? customLogoPath,
    double totalDurationSec = 0,
    int audioIndex = -1,
    int subtitleIndex = -1,
    int subtitleRelativeIndex = 0,
    double startPositionSec = 0,
    bool useLocalHls = false,
    int audioCount = 0,
    String? detectedAudioCodec,
    String? targetDeviceIp,
    Map<String, dynamic>? theme,
  }) async {
    if (theme != null && theme.isNotEmpty) {
      _theme = Map<String, dynamic>.from(theme);
    }
    _httpClient ??= (HttpClient()..connectionTimeout = const Duration(seconds: 15));

    if (_mediaProxy.baseUrl == null) {
      await _mediaProxy.start(targetDeviceIp: targetDeviceIp);
      _log('MediaProxy started at ${_mediaProxy.baseUrl}');
    }

    if (_webServer == null) {
      _browserCode = _newCode();
      _webServer = await _bindWebServer();
      _webServer!.defaultResponseHeaders.clear();
      _webServer!.listen(_handleWebRequest);
      _log('WebRelay bound to 0.0.0.0:${_webServer!.port}');
      unawaited(_purgeExpiredSubtitleCache());
    }

    final nextUid = _sanitizeUid(mediaUid ?? upstreamUrl);
    final uidChanged = _mediaUid != nextUid;
    final sameMedia = _webServer != null &&
        !uidChanged &&
        _upstreamUrl == upstreamUrl &&
        _browserMediaUrl == browserMediaUrl &&
        _selectedAudioIndex == audioIndex &&
        _useLocalHls == useLocalHls &&
        (!_useLocalHls || _activeAudioSession != null);
    final subChanged = uidChanged ||
        _selectedSubtitleIndex != subtitleIndex ||
        _subtitleUpstreamUrl != subtitleUpstreamUrl ||
        _subtitleCodec != subtitleCodec ||
        _subtitleRelativeIndex != subtitleRelativeIndex;

    _mediaUid = nextUid;
    _upstreamUrl = upstreamUrl;
    _browserMediaUrl = browserMediaUrl;
    if (title != null && title.trim().isNotEmpty) {
      _title = title.trim();
    }
    _subtitleUpstreamUrl = subtitleUpstreamUrl;
    _subtitleCodec = subtitleCodec;
    _artUpstreamUrl = artUpstreamUrl;
    _mdnsHostLabel = mdnsHostLabel.trim().isEmpty ? 'cracker' : mdnsHostLabel.trim();
    _customLogoPath = customLogoPath;
    _totalDurationSec = totalDurationSec;
    _selectedAudioIndex = audioIndex;
    _selectedSubtitleIndex = subtitleIndex;
    _subtitleRelativeIndex = subtitleRelativeIndex;
    _useLocalHls = useLocalHls;

    if (sameMedia) {
      if (subChanged) {
        if (_selectedSubtitleIndex >= 0) {
          await _prepareSubtitleState();
        } else {
          await _cancelAndCleanSubtitles();
        }
        _subtitleVersion++;
        _sendWsCommand('reloadSubtitles', extra: {
          'mediaUid': _mediaUid,
          'subtitleEnabled': _isSubtitleEnabled,
          'subtitleFormat': _localSubtitleFormat,
          'subtitleVersion': _subtitleVersion,
        });
      }
      return;
    }

    if (uidChanged) {
      _syncPlaying = false;
      _syncPositionSec = startPositionSec;
      _syncUpdatedAtMs = 0;
      unawaited(_purgeExpiredSubtitleCache());
    }

    _log(
      '[CAST-MODE] uid=$_mediaUid useLocalHls=$_useLocalHls '
      'audioCount=$audioCount detectedCodec=${(detectedAudioCodec?.isNotEmpty ?? false) ? detectedAudioCodec : "unknown"} '
      'subIdx=$_selectedSubtitleIndex subRelIdx=$_subtitleRelativeIndex subCodec=${_subtitleCodec ?? "none"}',
    );

    _registerCurrentMedia();
    if (_useLocalHls) {
      await _startLocalHls(startSec: startPositionSec);
    } else {
      await _cancelAndCleanLocalHls();
    }
    if (_selectedSubtitleIndex >= 0) {
      await _prepareSubtitleState();
    } else {
      await _cancelAndCleanSubtitles();
    }
    if (uidChanged) {
      _sendWsCommand('reloadMedia', extra: {
        'mediaUid': _mediaUid,
        'mediaUrl': _browserMediaPath(),
        'resumeSec': _useLocalHls ? 0 : startPositionSec,
        'subtitleEnabled': _isSubtitleEnabled,
        'subtitleFormat': _localSubtitleFormat,
        'subtitleVersion': _subtitleVersion,
        'subtitleUrl': _isSubtitleEnabled
            ? (_localSubtitleFormat == 'pgs'
                ? '/subtitles.sup?uid=${Uri.encodeQueryComponent(_mediaUid)}&v=$_subtitleVersion'
                : '/subtitles.vtt?uid=${Uri.encodeQueryComponent(_mediaUid)}&v=$_subtitleVersion')
            : '',
      });
    }
  }

  String _maskUrl(String? raw) {
    if (raw == null || raw.isEmpty) return 'none';
    return raw.replaceAll(
      RegExp(r'((?:api_key|ApiKey)=)[^&]+', caseSensitive: false),
      '<REDACTED>',
    );
  }

  void _registerCurrentMedia() {
    _mediaProxy.cleanupPreviousMedia();

    final directAuth = stripTokenAndBuildAuth(_upstreamUrl);
    final directIsHls = directAuth.cleanUrl.toLowerCase().contains('.m3u8');
    _proxiedDirectUrl = _mediaProxy.registerMedia(
      directAuth.cleanUrl,
      headers: directAuth.headers,
      pathExtension: directIsHls ? 'm3u8' : 'mp4',
    );

    final browserAuth = stripTokenAndBuildAuth(_browserMediaUrl);
    final browserIsHls = browserAuth.cleanUrl.toLowerCase().contains('.m3u8');
    _proxiedBrowserUrl = _mediaProxy.registerMedia(
      browserAuth.cleanUrl,
      headers: browserAuth.headers,
      pathExtension: browserIsHls ? 'm3u8' : 'mp4',
    );

    _mediaVersion++;
    _subtitleVersion++;
    _log('Registered media uid=$_mediaUid v$_mediaVersion (hls=$browserIsHls, localHls=$_useLocalHls, subIdx=$_selectedSubtitleIndex)');
  }

  /// Registers a single media URL directly with [MediaProxy] and returns the
  /// local proxy URL (used when targeting a specific LAN device).
  String registerDirectCastMedia(String rawUrl) {
    final auth = stripTokenAndBuildAuth(rawUrl);
    final isHls = auth.cleanUrl.toLowerCase().contains('.m3u8');
    return _mediaProxy.registerMedia(
      auth.cleanUrl,
      headers: auth.headers,
      pathExtension: isHls ? 'm3u8' : 'mp4',
    );
  }

  Future<void> updateTracks({
    String? mediaUid,
    int? audioIndex,
    int? subtitleIndex,
    int? subtitleRelativeIndex,
    String? subtitleUrl,
    String? subtitleCodec,
    String? upstreamUrl,
    String? browserMediaUrl,
    double? totalDurationSec,
    double startPositionSec = 0,
    bool? useLocalHls,
    int audioCount = 0,
    String? detectedAudioCodec,
  }) async {
    var mediaChanged = false;
    var subChanged = false;

    if (mediaUid != null && mediaUid.trim().isNotEmpty) {
      final nextUid = _sanitizeUid(mediaUid);
      if (nextUid != _mediaUid) {
        _mediaUid = nextUid;
        mediaChanged = true;
        subChanged = true;
      }
    }
    if (useLocalHls != null && useLocalHls != _useLocalHls) {
      _useLocalHls = useLocalHls;
      mediaChanged = true;
    }
    if (audioIndex != null && audioIndex != _selectedAudioIndex) {
      _selectedAudioIndex = audioIndex;
      if (_useLocalHls) {
        mediaChanged = true;
      }
    }
    if (upstreamUrl != null && upstreamUrl.isNotEmpty && upstreamUrl != _upstreamUrl) {
      _upstreamUrl = upstreamUrl;
      mediaChanged = true;
    }
    if (browserMediaUrl != null &&
        browserMediaUrl.isNotEmpty &&
        browserMediaUrl != _browserMediaUrl) {
      _browserMediaUrl = browserMediaUrl;
      mediaChanged = true;
    }
    if (totalDurationSec != null && totalDurationSec > 0) {
      _totalDurationSec = totalDurationSec;
    }
    if (subtitleRelativeIndex != null && subtitleRelativeIndex != _subtitleRelativeIndex) {
      _subtitleRelativeIndex = subtitleRelativeIndex;
      subChanged = true;
    }
    if (subtitleIndex != null && subtitleIndex != _selectedSubtitleIndex) {
      _selectedSubtitleIndex = subtitleIndex;
      subChanged = true;
    }
    if (subtitleCodec != _subtitleCodec) {
      _subtitleCodec = subtitleCodec;
      subChanged = true;
    }
    if (subtitleUrl != _subtitleUpstreamUrl) {
      _subtitleUpstreamUrl = subtitleUrl;
      subChanged = true;
    }
    if (subChanged || mediaChanged) {
      _log(
        '[CAST-MODE] uid=$_mediaUid useLocalHls=$_useLocalHls '
        'audioCount=$audioCount detectedCodec=${(detectedAudioCodec?.isNotEmpty ?? false) ? detectedAudioCodec : "unknown"} '
        'subIdx=$_selectedSubtitleIndex subRelIdx=$_subtitleRelativeIndex subCodec=${_subtitleCodec ?? "none"}',
      );
    }

    if (subChanged) {
      if (_selectedSubtitleIndex >= 0) {
        await _prepareSubtitleState();
      } else {
        await _cancelAndCleanSubtitles();
      }
      _subtitleVersion++;
    }

    if (mediaChanged) {
      _registerCurrentMedia();
      if (_useLocalHls) {
        await _startLocalHls(startSec: startPositionSec);
      } else {
        await _cancelAndCleanLocalHls();
      }
      _sendWsCommand('reloadMedia', extra: {
        'mediaUid': _mediaUid,
        'mediaUrl': _browserMediaPath(),
        'resumeSec': _useLocalHls ? 0 : null,
        'subtitleEnabled': _isSubtitleEnabled,
        'subtitleFormat': _localSubtitleFormat,
        'subtitleVersion': _subtitleVersion,
        'subtitleUrl': _isSubtitleEnabled
            ? (_localSubtitleFormat == 'pgs'
                ? '/subtitles.sup?uid=${Uri.encodeQueryComponent(_mediaUid)}&v=$_subtitleVersion'
                : '/subtitles.vtt?uid=${Uri.encodeQueryComponent(_mediaUid)}&v=$_subtitleVersion')
            : '',
      });
    } else if (subChanged) {
      _sendWsCommand('reloadSubtitles', extra: {
        'mediaUid': _mediaUid,
        'subtitleEnabled': _isSubtitleEnabled,
        'subtitleFormat': _localSubtitleFormat,
        'subtitleVersion': _subtitleVersion,
      });
    }
  }

  void updateSyncState({required bool playing, required double positionSec}) {
    _syncPlaying = playing;
    _syncPositionSec = positionSec;
    _syncUpdatedAtMs = DateTime.now().millisecondsSinceEpoch;
  }

  void sendBrowserCommand(
    String cmd, {
    double? value,
    String? url,
    String? title,
    String? subtitleUrl,
  }) {
    _sendWsCommand(cmd, value: value, extra: {
      'url': ?url,
      'title': ?title,
      'subtitleUrl': ?subtitleUrl,
    });
  }

  void _sendWsCommand(
    String cmd, {
    double? value,
    Map<String, dynamic> extra = const {},
  }) {
    final payload = jsonEncode({
      'cmd': cmd,
      'value': ?value,
      ...extra,
    });
    for (final ws in _browserSockets.toList()) {
      try {
        ws.add(payload);
      } catch (_) {
        _browserSockets.remove(ws);
      }
    }
  }

  Future<HttpServer> _bindWebServer() async {
    // Try port 80 first on supported platforms so http://cracker.local works
    // without a port suffix.
    try {
      return await HttpServer.bind(InternetAddress.anyIPv4, 80, shared: true);
    } catch (_) {}
    for (var port = 3500; port <= 4499; port++) {
      try {
        return await HttpServer.bind(InternetAddress.anyIPv4, port, shared: true);
      } catch (_) {}
    }
    return HttpServer.bind(InternetAddress.anyIPv4, 0, shared: true);
  }

  String _browserMediaPath() {
    final uidQ = Uri.encodeQueryComponent(_mediaUid);
    if (_useLocalHls) {
      return '/local-hls/master.m3u8?uid=$uidQ&v=$_mediaVersion';
    }
    final isHls = _browserMediaUrl.toLowerCase().contains('.m3u8');
    return isHls
        ? '/media/master.m3u8?uid=$uidQ&v=$_mediaVersion'
        : '/media/stream.mp4?uid=$uidQ&v=$_mediaVersion';
  }

  Future<void> _handleWebRequest(HttpRequest req) async {
    try {
      final path = req.uri.path;
      _addCors(req.response);

      if (req.method == 'OPTIONS') {
        req.response.statusCode = HttpStatus.noContent;
        await req.response.close();
        return;
      }

      if (path == '/ws') {
        await _handleWebSocket(req);
        return;
      }

      if (path == '/' || path == '/r/$_browserCode') {
        await _serveHtmlPlayer(req);
        return;
      }

      if (path.startsWith('/local-hls/')) {
        await _serveLocalHls(req);
        return;
      }

      if (path.startsWith('/media/')) {
        await _proxyToMediaProxy(req);
        return;
      }

      if (path == '/subtitles.vtt') {
        await _serveSubtitles(req);
        return;
      }

      if (path == '/subtitles.sup') {
        await _servePgsSubtitles(req);
        return;
      }

      if (path == '/debug/ffmpeg') {
        await _serveDebugFfmpeg(req);
        return;
      }

      if (path == '/subtitle-warning' && req.method == 'POST') {
        final body = await utf8.decoder.bind(req).join();
        try {
          final map = jsonDecode(body);
          if (map is Map<String, dynamic>) {
            final msg = map['warning']?.toString();
            final reqUid = map['mediaUid']?.toString();
            if (msg != null &&
                msg.isNotEmpty &&
                (reqUid == null || _sanitizeUid(reqUid) == _mediaUid)) {
              _subtitleWarning ??= msg;
              _log('[SUB-UI-WARN] $msg');
            }
          }
        } catch (_) {}
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"ok":true}');
        await req.response.close();
        return;
      }

      if ((path == '/sync/state' || path == '/state') && req.method == 'GET') {
        req.response.headers.contentType = ContentType.json;
        req.response.headers.set('Cache-Control', 'no-store');
        req.response.write(jsonEncode({
          'mediaUid': _mediaUid,
          'playing': _syncPlaying,
          'positionSec': _syncPositionSec,
          'durationSec': _totalDurationSec,
          'updatedAt': _syncUpdatedAtMs,
          'mediaVersion': _mediaVersion,
          'subtitleVersion': _subtitleVersion,
          'subtitleEnabled': _isSubtitleEnabled,
          'subtitleFormat': _localSubtitleFormat,
          'subtitleWarning': _subtitleWarning,
          'mediaUrl': _browserMediaPath(),
          'theme': _theme,
        }));
        await req.response.close();
        return;
      }

      if ((path == '/sync/state' || path == '/state') && req.method == 'POST') {
        final body = await utf8.decoder.bind(req).join();
        try {
          final map = jsonDecode(body);
          if (map is Map<String, dynamic>) {
            final playing = map['playing'] == true || map['isPlaying'] == true;
            final pos = (map['positionSec'] as num?)?.toDouble() ??
                (map['position'] as num?)?.toDouble();
            if (pos != null && pos.isFinite && pos >= 0) {
              updateSyncState(playing: playing, positionSec: pos);
            }
            onBrowserState?.call(map);
          }
        } catch (_) {}
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"ok":true}');
        await req.response.close();
        return;
      }

      if (path == '/sync/action' && req.method == 'POST') {
        final body = await utf8.decoder.bind(req).join();
        try {
          final map = jsonDecode(body);
          if (map is Map<String, dynamic>) {
            final type = map['type']?.toString();
            final pos = (map['positionSec'] as num?)?.toDouble();
            if (pos != null && pos.isFinite && pos >= 0) {
              final nextPlaying = type == 'play'
                  ? true
                  : (type == 'pause' ? false : _syncPlaying);
              updateSyncState(playing: nextPlaying, positionSec: pos);
            }
          }
        } catch (_) {}
        onSyncAction?.call(body);
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"ok":true}');
        await req.response.close();
        return;
      }

      if (path == '/art.jpg' && _artUpstreamUrl != null) {
        await _proxySimpleAsset(req, _artUpstreamUrl!, 'image/jpeg');
        return;
      }

      if ((path == '/favicon.png' || path == '/logo.png') &&
          _customLogoPath != null &&
          _customLogoPath!.isNotEmpty) {
        final file = File(_customLogoPath!);
        if (await file.exists()) {
          req.response.headers.contentType = ContentType('image', 'png');
          await req.response.addStream(file.openRead());
          await req.response.close();
          return;
        }
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    } catch (e) {
      _log('Web request error: $e');
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      } catch (_) {}
    }
  }

  /// Bridges `/media/*` on `0.0.0.0:<webPort>` to `dart_cast`'s [MediaProxy]
  /// so both LAN/Hotspot and Tailscale clients share the same origin.
  Future<void> _proxyToMediaProxy(HttpRequest req) async {
    final base = _mediaProxy.baseUrl;
    final targetRoot = _proxiedBrowserUrl ?? _proxiedDirectUrl;
    if (base == null || targetRoot == null) {
      req.response.statusCode = HttpStatus.serviceUnavailable;
      await req.response.close();
      return;
    }

    final path = req.uri.path;
    final Uri upstreamUri;
    if (path == '/media/master.m3u8' || path == '/media/stream.mp4') {
      upstreamUri = Uri.parse(targetRoot);
    } else {
      // Forward sub-resource requests (/media/stream/<token>...) directly to MediaProxy
      final proxyPath = path.substring('/media'.length);
      final baseUri = Uri.parse(base);
      upstreamUri = baseUri.replace(
        path: proxyPath,
        query: req.uri.hasQuery ? req.uri.query : null,
      );
    }

    final client = _httpClient ?? HttpClient();
    final proxyReq = await client.openUrl(req.method, upstreamUri);
    final range = req.headers.value('Range');
    if (range != null) {
      proxyReq.headers.set('Range', range);
    }

    final proxyResp = await proxyReq.close();
    req.response.statusCode = proxyResp.statusCode;

    final ct = proxyResp.headers.contentType;
    final isPlaylist = upstreamUri.path.toLowerCase().endsWith('.m3u8') ||
        (ct?.mimeType.toLowerCase().contains('mpegurl') ?? false);

    if (isPlaylist) {
      final rawBytes = await proxyResp.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      var text = utf8.decode(rawBytes, allowMalformed: true);
      if (path == '/media/master.m3u8') {
        final codecMatches = RegExp(r'CODECS="([^"]+)"')
            .allMatches(text)
            .map((m) => m.group(1) ?? '')
            .where((s) => s.isNotEmpty)
            .toSet()
            .join(',');
        final maskedUpstream = _browserMediaUrl.replaceAll(
          RegExp(r'((?:api_key|ApiKey)=)[^&]+', caseSensitive: false),
          r'$1***',
        );
        _log('[AUDIO-RELAY] upstream=$maskedUpstream status=${proxyResp.statusCode} codecs=${codecMatches.isEmpty ? "none" : codecMatches}');
      }
      // Rewrite MediaProxy's http://<ip>:<port>/... URLs to /media/... so
      // Tailscale and .local clients keep all segment requests on same origin.
      text = text.replaceAll(base, '/media');
      final encoded = utf8.encode(text);
      req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
      req.response.headers.set('Content-Length', encoded.length.toString());
      req.response.headers.set('Cache-Control', 'no-store');
      if (req.method != 'HEAD') {
        req.response.add(encoded);
      }
      await req.response.close();
      return;
    }

    if (ct != null) {
      req.response.headers.contentType = ct;
    }
    final cl = proxyResp.headers.value('Content-Length');
    if (cl != null) req.response.headers.set('Content-Length', cl);
    final cr = proxyResp.headers.value('Content-Range');
    if (cr != null) req.response.headers.set('Content-Range', cr);
    final ar = proxyResp.headers.value('Accept-Ranges');
    if (ar != null) req.response.headers.set('Accept-Ranges', ar);

    if (req.method != 'HEAD') {
      await req.response.addStream(proxyResp);
    } else {
      await proxyResp.drain<void>();
    }
    await req.response.close();
  }

  Future<void> _serveDebugFfmpeg(HttpRequest req) async {
    final dir = await _ensureHlsDir();
    final files = <Map<String, dynamic>>[];
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        if (entity is File) {
          final name = entity.uri.pathSegments.isNotEmpty
              ? entity.uri.pathSegments.last
              : entity.path;
          files.add({
            'name': name,
            'bytes': await entity.length(),
          });
        }
      }
    }
    final subsDir = await _ensureSubsCacheDir();
    final subFiles = <Map<String, dynamic>>[];
    if (await subsDir.exists()) {
      await for (final entity in subsDir.list()) {
        if (entity is File) {
          final name = entity.uri.pathSegments.isNotEmpty
              ? entity.uri.pathSegments.last
              : entity.path;
          subFiles.add({
            'name': name,
            'bytes': await entity.length(),
          });
        }
      }
    }
    var liveLogs = _lastFfmpegLogs;
    if (liveLogs.isEmpty && _activeAudioSession != null) {
      liveLogs = _tailLines(await _activeAudioSession!.getAllLogsAsString());
    }
    var liveSubLogs = _lastSubLogs;
    if (liveSubLogs.isEmpty && _activeSubSession != null) {
      liveSubLogs = _tailLines(await _activeSubSession!.getAllLogsAsString());
    }

    req.response.statusCode = HttpStatus.ok;
    req.response.headers.contentType = ContentType.json;
    req.response.headers.set('Cache-Control', 'no-store');
    req.response.write(jsonEncode({
      'mediaUid': _mediaUid,
      'useLocalHls': _useLocalHls,
      'selectedAudioIndex': _selectedAudioIndex,
      'selectedSubtitleIndex': _selectedSubtitleIndex,
      'subtitleCodec': _subtitleCodec,
      'subtitleFormat': _localSubtitleFormat,
      'subtitleEnabled': _isSubtitleEnabled,
      'subtitleWarning': _subtitleWarning,
      'lastCommand': _lastFfmpegCmd,
      'lastReturnCode': _lastFfmpegRc,
      'lastFailStackTrace': _lastFfmpegFailTrace,
      'lastLogs': liveLogs,
      'lastSubCommand': _lastSubCmd,
      'lastSubReturnCode': _lastSubRc,
      'lastSubFailStackTrace': _lastSubFailTrace,
      'lastSubLogs': liveSubLogs,
      'hlsDir': dir.path,
      'hlsDirFiles': files,
      'subsCacheDir': subsDir.path,
      'subsCacheFiles': subFiles,
    }));
    await req.response.close();
  }

  Future<void> _servePgsSubtitles(HttpRequest req) async {
    final reqUid = req.uri.queryParameters['uid'];
    if (reqUid != null && reqUid.isNotEmpty && _sanitizeUid(reqUid) != _mediaUid) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    final subsDir = await _ensureSubsCacheDir();
    final file = _subCacheFile(subsDir, _mediaUid, _selectedSubtitleIndex, 'sup');
    if (_selectedSubtitleIndex < 0 || !await file.exists()) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    final len = await file.length();
    if (len == 0) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.contentType = ContentType.binary;
    req.response.headers.set('Cache-Control', 'no-store');
    req.response.headers.set('Content-Length', len.toString());
    if (req.method != 'HEAD') {
      await req.response.addStream(file.openRead());
    }
    await req.response.close();
  }

  Future<void> _serveLocalHls(HttpRequest req) async {
    final name = req.uri.path.substring('/local-hls/'.length);
    if (!RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(name)) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    final dir = await _ensureHlsDir();
    final file = File('${dir.path}/$name');
    if (name == 'master.m3u8' && !await file.exists() && _activeAudioSession != null) {
      for (var i = 0; i < 20; i++) {
        if (await file.exists()) break;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
    if (!await file.exists()) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    final isM3u8 = name.toLowerCase().endsWith('.m3u8');
    req.response.statusCode = HttpStatus.ok;
    if (isM3u8) {
      req.response.headers.contentType =
          ContentType('application', 'vnd.apple.mpegurl', charset: 'utf-8');
      req.response.headers.set('Cache-Control', 'no-store');
    } else {
      req.response.headers.contentType = ContentType('video', 'mp2t');
      req.response.headers.set('Cache-Control', 'max-age=60');
    }
    final len = await file.length();
    req.response.headers.set('Content-Length', len.toString());
    if (req.method != 'HEAD') {
      await req.response.addStream(file.openRead());
    }
    await req.response.close();
  }

  String? _deriveSubtitleUrlFromUpstream() {
    if (_selectedSubtitleIndex < 0 || _upstreamUrl.isEmpty) return null;
    final uri = Uri.tryParse(_upstreamUrl);
    if (uri == null) return null;
    final segs = List<String>.from(uri.pathSegments);
    final vIdx = segs.indexWhere((s) => s.toLowerCase() == 'videos');
    if (vIdx < 0 || vIdx + 1 >= segs.length) return null;
    final itemId = segs[vIdx + 1];
    final mediaSourceId = uri.queryParameters['MediaSourceId'] ??
        uri.queryParameters['mediaSourceId'] ??
        itemId;
    final prefix = segs.sublist(0, vIdx);
    String? token;
    uri.queryParameters.forEach((k, v) {
      if ((k.toLowerCase() == 'api_key' || k.toLowerCase() == 'apikey') &&
          v.isNotEmpty) {
        token ??= v;
      }
    });
    return uri
        .replace(
          pathSegments: [
            ...prefix,
            'Videos',
            itemId,
            mediaSourceId,
            'Subtitles',
            _selectedSubtitleIndex.toString(),
            'Stream.vtt',
          ],
          queryParameters: token != null ? {'ApiKey': token!} : null,
        )
        .toString();
  }

  Future<List<int>?> _fetchUpstreamSubtitleBytes() async {
    if (_selectedSubtitleIndex < 0) return null;
    final rawSubUrl = (_subtitleUpstreamUrl != null && _subtitleUpstreamUrl!.isNotEmpty)
        ? _subtitleUpstreamUrl!
        : _deriveSubtitleUrlFromUpstream();
    if (rawSubUrl == null || rawSubUrl.isEmpty) {
      return null;
    }
    final auth = stripTokenAndBuildAuth(rawSubUrl);
    final streamExtRe = RegExp(r'(?:/0)?/Stream\.[a-zA-Z0-9]+', caseSensitive: false);
    final candidates = <String>[];
    void addCandidate(String u) {
      if (!candidates.contains(u)) candidates.add(u);
    }

    if (streamExtRe.hasMatch(auth.cleanUrl)) {
      addCandidate(auth.cleanUrl.replaceFirst(streamExtRe, '/Stream.vtt'));
      addCandidate(auth.cleanUrl.replaceFirst(streamExtRe, '/0/Stream.vtt'));
      addCandidate(auth.cleanUrl.replaceFirst(streamExtRe, '/Stream.srt'));
      addCandidate(auth.cleanUrl.replaceFirst(streamExtRe, '/0/Stream.srt'));
    } else {
      addCandidate(auth.cleanUrl);
    }

    for (final candidate in candidates) {
      try {
        final client = _httpClient ?? HttpClient();
        final r = await client.getUrl(Uri.parse(candidate));
        auth.headers.forEach((k, v) => r.headers.set(k, v));
        final resp = await r.close().timeout(const Duration(seconds: 10));
        final bytes = await resp.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
        _log('[SUB-RELAY] fetch url=${_maskUrl(candidate)} status=${resp.statusCode} bytes=${bytes.length}');
        if (resp.statusCode == HttpStatus.ok && bytes.isNotEmpty) {
          final decoded = SubtitleConverter.decodeText(bytes);
          if (decoded.contains('-->')) {
            return bytes;
          }
        }
        if (resp.statusCode != HttpStatus.badRequest &&
            resp.statusCode != HttpStatus.notFound) {
          break;
        }
      } catch (e) {
        _log('[SUB-RELAY] fetch url=${_maskUrl(candidate)} error=$e');
      }
    }
    return null;
  }

  /// Serves `/subtitles.vtt` from keyed 24h cache, upstream `Stream.vtt`/`Stream.srt`,
  /// or on-device FFmpeg extraction (`<tempDir>/cracker_cast_subs/<uid>_<idx>.vtt`).
  Future<void> _serveSubtitles(HttpRequest req) async {
    final reqUid = req.uri.queryParameters['uid'];
    if (reqUid != null && reqUid.isNotEmpty && _sanitizeUid(reqUid) != _mediaUid) {
      _log('[SUB-RELAY] uid mismatch req=$reqUid active=$_mediaUid');
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    if (_selectedSubtitleIndex < 0 || _subtitleWarning != null) {
      _log('[SUB-RELAY] idx=$_selectedSubtitleIndex enabled=false upstream=0 bytes=0');
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    final subsDir = await _ensureSubsCacheDir();
    final localSubFile = _subCacheFile(subsDir, _mediaUid, _selectedSubtitleIndex, 'vtt');
    List<int>? outBytes;

    if (await localSubFile.exists()) {
      final localBytes = await localSubFile.readAsBytes();
      final decoded = utf8.decode(localBytes, allowMalformed: true);
      if (localBytes.isNotEmpty && decoded.contains('-->')) {
        outBytes = localBytes;
      }
    }

    if (outBytes == null) {
      var fetchedBytes = await _fetchUpstreamSubtitleBytes();
      if (fetchedBytes == null &&
          _activeSubSession == null &&
          await _extractLocalSubtitle() &&
          await localSubFile.exists()) {
        outBytes = await localSubFile.readAsBytes();
      } else if (fetchedBytes != null) {
        final decoded = SubtitleConverter.decodeText(fetchedBytes);
        final trimmed = decoded.trimLeft();
        final vtt = trimmed.startsWith('WEBVTT')
            ? decoded
            : SubtitleConverter.srtToVtt(decoded);
        if (vtt.contains('-->')) {
          outBytes = utf8.encode(vtt);
          await localSubFile.writeAsBytes(outBytes);
        }
      }
    }

    if (outBytes == null || outBytes.isEmpty) {
      _log('[SUB-RELAY] idx=$_selectedSubtitleIndex enabled=false bytes=0');
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    _log('[SUB-RELAY] uid=$_mediaUid idx=$_selectedSubtitleIndex enabled=true bytes=${outBytes.length}');

    req.response.statusCode = HttpStatus.ok;
    req.response.headers.contentType = ContentType('text', 'vtt', charset: 'utf-8');
    req.response.headers.set('Cache-Control', 'no-store');
    req.response.headers.set('Content-Length', outBytes.length.toString());
    if (req.method != 'HEAD') {
      req.response.add(outBytes);
    }
    await req.response.close();
  }

  Future<void> _proxySimpleAsset(
    HttpRequest req,
    String rawUrl,
    String defaultMime,
  ) async {
    final auth = stripTokenAndBuildAuth(rawUrl);
    final client = _httpClient ?? HttpClient();
    final r = await client.getUrl(Uri.parse(auth.cleanUrl));
    auth.headers.forEach((k, v) => r.headers.set(k, v));
    final resp = await r.close().timeout(const Duration(seconds: 10));
    req.response.statusCode = resp.statusCode;
    req.response.headers.contentType =
        resp.headers.contentType ?? ContentType.parse(defaultMime);
    await req.response.addStream(resp);
    await req.response.close();
  }

  Future<void> _handleWebSocket(HttpRequest req) async {
    final ws = await WebSocketTransformer.upgrade(req);
    _browserSockets.add(ws);
    onBrowserConnectedChanged?.call(true);

    ws.listen(
      (msg) {
        if (msg is String) {
          try {
            final map = jsonDecode(msg);
            if (map is Map<String, dynamic>) {
              final isPlaying = map['isPlaying'] == true || map['playing'] == true;
              final pos = (map['position'] as num?)?.toDouble() ??
                  (map['positionSec'] as num?)?.toDouble();
              if (pos != null && pos.isFinite && pos >= 0) {
                updateSyncState(playing: isPlaying, positionSec: pos);
              }
              onBrowserState?.call(map);
            }
          } catch (_) {}
        }
      },
      onDone: () {
        _browserSockets.remove(ws);
        if (_browserSockets.isEmpty) {
          onBrowserConnectedChanged?.call(false);
        }
      },
      onError: (_) {
        _browserSockets.remove(ws);
        if (_browserSockets.isEmpty) {
          onBrowserConnectedChanged?.call(false);
        }
      },
    );
  }

  Future<void> _serveHtmlPlayer(HttpRequest req) async {
    final html = _buildHtml();
    final bytes = utf8.encode(html);
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.contentType = ContentType.html;
    req.response.headers.set('Cache-Control', 'no-store');
    req.response.headers.set('Content-Length', bytes.length.toString());
    if (req.method != 'HEAD') {
      req.response.add(bytes);
    }
    await req.response.close();
  }

  String _escHtml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  String _buildHtml() {
    final safeTitle = _escHtml(_title);
    final safeMedia = _escHtml(_browserMediaPath());
    final safeHost = _escHtml(_mdnsHostLabel);
    final safeUid = _escHtml(_mediaUid);
    final initialSubEnabled = _isSubtitleEnabled;
    final themeJson = jsonEncode(_theme);
    final tPrimary = _escHtml((_theme['primary'] ?? '#f59e0b').toString());
    final tSurface = _escHtml((_theme['surface'] ?? '#121212').toString());
    final tOnSurface = _escHtml((_theme['onSurface'] ?? '#ffffff').toString());
    final tBg = _escHtml((_theme['background'] ?? '#000000').toString());

    const svgPlay =
        '<svg width="24" height="24" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M8 5v14l11-7z"/></svg>';
    const svgPause =
        '<svg width="24" height="24" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M6 19h4V5H6v14zm8-14v14h4V5h-4z"/></svg>';
    const svgCenterPlay =
        '<svg width="36" height="36" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M8 5v14l11-7z"/></svg>';
    const svgCenterPause =
        '<svg width="36" height="36" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M6 19h4V5H6v14zm8-14v14h4V5h-4z"/></svg>';
    const svgRew10 =
        '<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/><text x="12" y="15" text-anchor="middle" font-size="7" font-weight="700" fill="currentColor" stroke="none">10</text></svg>';
    const svgFwd10 =
        '<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/><text x="12" y="15" text-anchor="middle" font-size="7" font-weight="700" fill="currentColor" stroke="none">10</text></svg>';
    const svgVolOn =
        '<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="M15.54 8.46a5 5 0 0 1 0 7.07"/><path d="M19.07 4.93a10 10 0 0 1 0 14.14"/></svg>';
    const svgVolMute =
        '<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><line x1="23" y1="9" x2="17" y2="15"/><line x1="17" y1="9" x2="23" y2="15"/></svg>';
    const svgCc =
        '<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2" y="4" width="20" height="16" rx="2"/><path d="M10 9.5a2.5 2.5 0 0 0-3.5 0 2.5 2.5 0 0 0 0 5 2.5 2.5 0 0 0 3.5 0"/><path d="M17.5 9.5a2.5 2.5 0 0 0-3.5 0 2.5 2.5 0 0 0 0 5 2.5 2.5 0 0 0 3.5 0"/></svg>';
    const svgFsEnter =
        '<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="15 3 21 3 21 9"/><polyline points="9 21 3 21 3 15"/><line x1="21" y1="3" x2="14" y2="10"/><line x1="3" y1="21" x2="10" y2="14"/></svg>';
    const svgFsExit =
        '<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="4 14 10 14 10 20"/><polyline points="20 10 14 10 14 4"/><line x1="14" y1="10" x2="21" y2="3"/><line x1="3" y1="21" x2="10" y2="14"/></svg>';
    const svgUnlock =
        '<svg width="42" height="42" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="M15.54 8.46a5 5 0 0 1 0 7.07"/><path d="M19.07 4.93a10 10 0 0 1 0 14.14"/></svg>';

    return '''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<link rel="icon" href="/favicon.png">
<title>$safeTitle — $safeHost.local</title>
<script src="https://cdn.jsdelivr.net/npm/hls.js@1/dist/hls.min.js"></script>
<script src="https://cdn.jsdelivr.net/npm/libpgs@0.3.2/dist/libpgs.min.js"></script>
<style>
:root{--cracker-primary:$tPrimary;--cracker-surface:$tSurface;--cracker-on-surface:$tOnSurface;--cracker-background:$tBg}
*{box-sizing:border-box;margin:0;padding:0}
html,body{background:var(--cracker-background,#000);color:var(--cracker-on-surface,#fff);font-family:system-ui,-apple-system,sans-serif;height:100%;overflow:hidden}
#player-root{position:fixed;inset:0;width:100vw;height:100vh;background:#000;overflow:hidden;cursor:default;z-index:1;user-select:none;-webkit-tap-highlight-color:transparent}
#player-root.controls-hidden{cursor:none}
#player-root.controls-hidden #controls,#player-root.controls-hidden #center-pp{opacity:0;pointer-events:none}
#player-root:not(.controls-hidden) #controls,#player-root:not(.controls-hidden) #center-pp{opacity:1;visibility:visible;pointer-events:auto}
#bar{display:none}
video{position:relative;z-index:1;width:100%;height:100%;object-fit:contain;background:#000;outline:none;display:block}
#subtitle-overlay{position:absolute;left:0;right:0;bottom:13%;z-index:20;pointer-events:none;text-align:center;padding:0 7.5%;transition:bottom .2s ease}
#player-root.controls-hidden #subtitle-overlay{bottom:8%}
#subtitle-text{display:none;max-width:100%;font-size:clamp(16px,2.2vw,28px);line-height:1.4;color:var(--cracker-on-surface,#fff);background:color-mix(in srgb,var(--cracker-surface,#121212) 82%,transparent);padding:5px 14px;border-radius:8px;white-space:pre-line;text-shadow:0 1px 3px rgba(0,0,0,0.9);border:1px solid rgba(255,255,255,0.12)}
#center-pp{position:absolute;top:50%;left:50%;transform:translate(-50%,-50%);z-index:35;width:72px;height:72px;border-radius:50%;border:1px solid rgba(255,255,255,0.18);background:rgba(0,0,0,0.58);color:var(--cracker-on-surface,#fff);display:inline-flex;align-items:center;justify-content:center;cursor:pointer;transition:opacity .22s ease,transform .15s ease,background .15s ease;backdrop-filter:blur(6px)}
#center-pp:hover{background:color-mix(in srgb,var(--cracker-primary,#f59e0b) 28%,rgba(0,0,0,0.75));transform:translate(-50%,-50%) scale(1.06)}
.tap-ripple{position:absolute;top:50%;transform:translateY(-50%);z-index:28;pointer-events:none;display:flex;flex-direction:column;align-items:center;justify-content:center;width:110px;height:110px;border-radius:50%;background:color-mix(in srgb,var(--cracker-primary,#f59e0b) 26%,rgba(0,0,0,0.55));color:#fff;font-size:15px;font-weight:700;opacity:0;transition:opacity .18s ease}
#ripple-left{left:14%}
#ripple-right{right:14%}
.tap-ripple.show{opacity:1}
#controls{position:absolute;left:0;right:0;bottom:0;z-index:40;padding:34px 18px 14px;background:linear-gradient(transparent,rgba(0,0,0,0.88));display:flex;flex-direction:column;gap:10px;transition:opacity .25s ease}
#seek-bar{display:flex;align-items:center;gap:12px;font-size:12px;font-variant-numeric:tabular-nums}
#seek-bar.hidden{display:none}
#seek-wrap{position:relative;flex:1;height:22px;display:flex;align-items:center;cursor:pointer}
#seek-track{position:relative;width:100%;height:5px;border-radius:999px;background:rgba(255,255,255,0.22);overflow:visible;transition:height .12s ease}
#seek-wrap:hover #seek-track,#seek-wrap:focus-within #seek-track{height:7px}
#seek-buffered{position:absolute;left:0;top:0;bottom:0;width:0%;border-radius:999px;background:rgba(255,255,255,0.42);pointer-events:none}
#seek-played{position:absolute;left:0;top:0;bottom:0;width:0%;border-radius:999px;background:var(--cracker-primary,#f59e0b);pointer-events:none}
#seek-thumb{position:absolute;top:50%;left:0%;width:14px;height:14px;border-radius:50%;background:var(--cracker-primary,#f59e0b);transform:translate(-50%,-50%);box-shadow:0 0 0 2px rgba(0,0,0,0.45);pointer-events:none;transition:transform .12s ease}
#seek-wrap:hover #seek-thumb,#seek-wrap:focus-within #seek-thumb{transform:translate(-50%,-50%) scale(1.2)}
#seek{position:absolute;inset:0;width:100%;height:100%;opacity:0;cursor:pointer;margin:0}
#time-label{color:var(--cracker-on-surface,#e5e7eb);min-width:108px;text-align:right;font-weight:500}
#icon-row{display:flex;align-items:center;justify-content:space-between}
.ctrl-group{display:flex;align-items:center;gap:6px}
.icon-btn{background:transparent;color:var(--cracker-on-surface,#fff);border:none;border-radius:8px;padding:7px;display:inline-flex;align-items:center;justify-content:center;cursor:pointer;opacity:.92;transition:opacity .15s,color .15s,background .15s}
.icon-btn:hover{background:rgba(255,255,255,0.14);opacity:1}
.icon-btn.cc-off{opacity:.42}
.icon-btn.cc-on{color:var(--cracker-primary,#f59e0b);opacity:1}
:focus-visible{outline:2.5px solid var(--cracker-primary,#f59e0b);outline-offset:3px;border-radius:8px}
#unlock-overlay{position:absolute;inset:0;display:none;align-items:center;justify-content:center;background:rgba(0,0,0,0.35);z-index:25;pointer-events:auto}
#unlock-overlay.show{display:flex}
@keyframes pulseGlow{0%,100%{transform:scale(1);opacity:.92}50%{transform:scale(1.08);opacity:.68}}
#unlock{background:var(--cracker-primary,#f59e0b);color:#111;border:none;border-radius:50%;width:84px;height:84px;display:inline-flex;align-items:center;justify-content:center;cursor:pointer;box-shadow:0 12px 32px rgba(0,0,0,0.6);animation:pulseGlow 1.8s ease-in-out infinite}
</style>
</head>
<body>
<div id="player-root">
  <div id="bar"></div>
  <video id="v" autoplay playsinline preload="metadata" crossorigin="anonymous"></video>
  <div id="subtitle-overlay"><span id="subtitle-text"></span></div>
  <div id="ripple-left" class="tap-ripple" aria-hidden="true">-10s</div>
  <div id="ripple-right" class="tap-ripple" aria-hidden="true">+10s</div>
  <button id="center-pp" type="button" tabindex="0" aria-label="Pause" title="Play / Pause">$svgCenterPause</button>
  <div id="unlock-overlay" role="dialog" aria-label="Unmute and Play">
    <button id="unlock" type="button" tabindex="0" aria-label="Unmute and Play" title="Unmute and Play">$svgUnlock</button>
  </div>
  <div id="controls">
    <div id="seek-bar" class="${_totalDurationSec > 0 ? '' : 'hidden'}">
      <div id="seek-wrap">
        <div id="seek-track">
          <div id="seek-buffered"></div>
          <div id="seek-played"></div>
          <div id="seek-thumb"></div>
        </div>
        <input id="seek" type="range" min="0" max="1000" value="0" tabindex="0" aria-label="Seek">
      </div>
      <span id="time-label">00:00 / 00:00</span>
    </div>
    <div id="icon-row">
      <div class="ctrl-group">
        <button id="pp" class="icon-btn" type="button" tabindex="0" aria-label="Pause" title="Play / Pause">$svgPause</button>
        <button id="rew-btn" class="icon-btn" type="button" tabindex="0" aria-label="Rewind 10 seconds" title="Rewind 10s">$svgRew10</button>
        <button id="fwd-btn" class="icon-btn" type="button" tabindex="0" aria-label="Forward 10 seconds" title="Forward 10s">$svgFwd10</button>
        <button id="mute-btn" class="icon-btn" type="button" tabindex="0" aria-label="Mute" title="Mute / Unmute">$svgVolOn</button>
      </div>
      <div class="ctrl-group">
        <button id="cc-btn" class="icon-btn ${initialSubEnabled ? 'cc-on' : 'cc-off'}" type="button" tabindex="0" aria-label="Subtitles" title="Subtitles (CC)">$svgCc</button>
        <button id="fs" class="icon-btn" type="button" tabindex="0" aria-label="Fullscreen" title="Fullscreen">$svgFsEnter</button>
      </div>
    </div>
  </div>
</div>
<script>
window.MEDIA_UID='$safeUid';
window.MEDIA_DURATION_SEC=$_totalDurationSec;
window.BROWSER_MEDIA_URL='$safeMedia';
window.CRACKER_THEME=$themeJson;
(function(){
  const root=document.getElementById('player-root'),v=document.getElementById('v'),controls=document.getElementById('controls'),f=document.getElementById('fs'),uWrap=document.getElementById('unlock-overlay'),uBtn=document.getElementById('unlock'),subOverlay=document.getElementById('subtitle-overlay'),subText=document.getElementById('subtitle-text'),seekBar=document.getElementById('seek-bar'),seekWrap=document.getElementById('seek-wrap'),seekEl=document.getElementById('seek'),seekBuf=document.getElementById('seek-buffered'),seekPlayed=document.getElementById('seek-played'),seekThumb=document.getElementById('seek-thumb'),timeLbl=document.getElementById('time-label'),ppBtn=document.getElementById('pp'),centerPp=document.getElementById('center-pp'),rewBtn=document.getElementById('rew-btn'),fwdBtn=document.getElementById('fwd-btn'),muteBtn=document.getElementById('mute-btn'),ccBtn=document.getElementById('cc-btn'),ripLeft=document.getElementById('ripple-left'),ripRight=document.getElementById('ripple-right');
  const SVG_PLAY='$svgPlay',SVG_PAUSE='$svgPause',SVG_CPLAY='$svgCenterPlay',SVG_CPAUSE='$svgCenterPause',SVG_VOL_ON='$svgVolOn',SVG_VOL_MUTE='$svgVolMute',SVG_FS_ENTER='$svgFsEnter',SVG_FS_EXIT='$svgFsExit';
  v.muted=false;v.playsInline=true;
  let ws=null,rt=null,hls=null,pgsRenderer=null,buf=false,isApplyingRemoteSync=false,isScrubbing=false,currentUid=window.MEDIA_UID,lastMediaVer=$_mediaVersion,lastSubVer=-1,subEnabled=$initialSubEnabled,subUserHidden=false,subFormat='$_localSubtitleFormat',vttCues=[],hideTimer=null,tapTimer=null,lastTapTime=0,lastTapX=0,ripTimerL=null,ripTimerR=null;
  function applyTheme(th){
    if(!th||typeof th!=='object')return;
    const st=document.documentElement.style;
    if(th.primary)st.setProperty('--cracker-primary',th.primary);
    if(th.surface)st.setProperty('--cracker-surface',th.surface);
    if(th.onSurface)st.setProperty('--cracker-on-surface',th.onSurface);
    if(th.background)st.setProperty('--cracker-background',th.background);
  }
  applyTheme(window.CRACKER_THEME);
  function updatePlayIcon(){
    const paused=v.paused||v.ended;
    ppBtn.innerHTML=paused?SVG_PLAY:SVG_PAUSE;
    ppBtn.setAttribute('aria-label',paused?'Play':'Pause');
    centerPp.innerHTML=paused?SVG_CPLAY:SVG_CPAUSE;
    centerPp.setAttribute('aria-label',paused?'Play':'Pause');
  }
  function updateMuteIcon(){
    const muted=v.muted||v.volume===0;
    muteBtn.innerHTML=muted?SVG_VOL_MUTE:SVG_VOL_ON;
    muteBtn.setAttribute('aria-label',muted?'Unmute':'Mute');
  }
  function updateCcIcon(){
    const active=subEnabled&&!subUserHidden;
    ccBtn.classList.toggle('cc-on',active);
    ccBtn.classList.toggle('cc-off',!active);
  }
  function updateFsIcon(){
    const inFs=!!(document.fullscreenElement||document.webkitFullscreenElement||document.mozFullScreenElement);
    f.innerHTML=inFs?SVG_FS_EXIT:SVG_FS_ENTER;
    f.setAttribute('aria-label',inFs?'Exit Fullscreen':'Fullscreen');
  }
  function scheduleHide(){
    clearTimeout(hideTimer);
    if(!v.paused&&!v.ended){
      hideTimer=setTimeout(function(){root.classList.add('controls-hidden');},2500);
    }
  }
  function showControls(){
    root.classList.remove('controls-hidden');
    scheduleHide();
  }
  function hideControlsNow(){
    clearTimeout(hideTimer);
    if(!v.paused&&!v.ended){
      root.classList.add('controls-hidden');
    }
  }
  function toggleControlsVisibility(){
    if(root.classList.contains('controls-hidden')){showControls();}
    else{hideControlsNow();}
  }
  function showRipple(isRight){
    const el=isRight?ripRight:ripLeft;
    el.classList.add('show');
    if(isRight){clearTimeout(ripTimerR);ripTimerR=setTimeout(function(){el.classList.remove('show');},550);}
    else{clearTimeout(ripTimerL);ripTimerL=setTimeout(function(){el.classList.remove('show');},550);}
  }
  function seekBy(deltaSec){
    const dur=effDur();
    const next=Math.max(0,dur>0?Math.min(dur,absPos()+deltaSec):absPos()+deltaSec);
    v.currentTime=next;
    updateTimeline();
    renderSubOverlay();
    postSyncAction('seek');
    sendState();
    showRipple(deltaSec>0);
  }
  function tryFullscreen(){
    if(document.fullscreenElement||document.webkitFullscreenElement||document.mozFullScreenElement)return;
    try{
      if(root.requestFullscreen){root.requestFullscreen().catch(function(){});}
      else if(root.webkitRequestFullscreen){root.webkitRequestFullscreen();}
      else if(root.mozRequestFullScreen){root.mozRequestFullScreen();}
    }catch(_){}
  }
  function clearTrackElements(){
    const tracks=v.querySelectorAll('track');
    for(let i=0;i<tracks.length;i++){try{tracks[i].remove();}catch(_){}}
    if(v.textTracks){
      for(let i=0;i<v.textTracks.length;i++){
        try{v.textTracks[i].mode='disabled';}catch(_){}
      }
    }
  }
  function destroyPgs(){
    if(pgsRenderer){
      try{pgsRenderer.dispose();}catch(e){}
      pgsRenderer=null;
    }
  }
  function resetForNewMedia(nextUid,nextMediaVer){
    if(hls){try{hls.destroy();}catch(_){}hls=null;}
    try{v.pause();v.removeAttribute('src');v.load();}catch(_){}
    clearTrackElements();
    destroyPgs();
    vttCues=[];
    renderSubOverlay();
    currentUid=nextUid;
    lastMediaVer=nextMediaVer||0;
    lastSubVer=-1;
    subUserHidden=false;
    updateCcIcon();
    updateTimeline();
  }
  function loadPgsSubtitles(ver,uid){
    destroyPgs();
    clearTrackElements();
    vttCues=[];
    renderSubOverlay();
    if(subUserHidden)return;
    const videoEl=document.getElementById('v');
    if(!window.libpgs||!window.libpgs.PgsRenderer){
      console.warn('[SUB-UI] libpgs not loaded');
      return;
    }
    const url='/subtitles.sup?uid='+encodeURIComponent(uid||currentUid)+'&v='+ver;
    pgsRenderer=new window.libpgs.PgsRenderer({
      video:videoEl,
      subUrl:url,
    });
    console.log('[SUB-UI] subtitleEnabled='+subEnabled+' subtitleFormat=pgs uid='+(uid||currentUid)+' subtitleVersion='+ver+' libpgs=attached');
  }
  function fmtTime(sec){
    if(!Number.isFinite(sec)||sec<0)sec=0;
    const tot=Math.floor(sec),h=Math.floor(tot/3600),m=Math.floor((tot%3600)/60),sc=tot%60;
    const pad=function(n){return n<10?'0'+n:''+n;};
    return h>0?(h+':'+pad(m)+':'+pad(sc)):(pad(m)+':'+pad(sc));
  }
  function absPos(){return Number.isFinite(v.currentTime)?v.currentTime:0;}
  function effDur(){
    const full=(window.MEDIA_DURATION_SEC&&window.MEDIA_DURATION_SEC>0)?window.MEDIA_DURATION_SEC:0;
    const vd=(Number.isFinite(v.duration)&&v.duration>0)?v.duration:0;
    return full>0?full:vd;
  }
  function bufferedEndSec(){
    let maxEnd=0;
    if(v.buffered&&v.buffered.length>0){
      for(let i=0;i<v.buffered.length;i++){
        if(v.buffered.end(i)>maxEnd)maxEnd=v.buffered.end(i);
      }
    }
    if(Number.isFinite(v.duration)&&v.duration>maxEnd&&window.MEDIA_DURATION_SEC>0&&v.duration<window.MEDIA_DURATION_SEC){
      maxEnd=v.duration;
    }
    return maxEnd;
  }
  function updateTimeline(){
    const dur=effDur(),pos=Math.min(dur>0?dur:1e9,absPos());
    if(dur>0){
      seekBar.classList.remove('hidden');
      const pct=Math.max(0,Math.min(100,(pos/dur)*100));
      const bufPct=Math.max(pct,Math.min(100,(bufferedEndSec()/dur)*100));
      if(!isScrubbing){
        seekEl.value=Math.round((pos/dur)*1000);
        seekPlayed.style.width=pct+'%';
        seekThumb.style.left=pct+'%';
      }
      seekBuf.style.width=bufPct+'%';
      timeLbl.textContent=fmtTime(pos)+' / '+fmtTime(dur);
    }else{
      seekBuf.style.width='0%';
      seekPlayed.style.width='0%';
      seekThumb.style.left='0%';
      timeLbl.textContent=fmtTime(pos)+' / --:--';
    }
  }
  function parseVttTime(ts){
    const parts=ts.trim().replace(',','.').split(':');
    if(parts.length===3)return (parseFloat(parts[0])*3600)+(parseFloat(parts[1])*60)+parseFloat(parts[2]);
    if(parts.length===2)return (parseFloat(parts[0])*60)+parseFloat(parts[1]);
    return NaN;
  }
  function parseVtt(text){
    const cues=[];
    const blocks=String(text||'').replace(/\\uFEFF/g,'').replace(/\\r\\n/g,'\\n').split(/\\n{2,}/);
    const timeRe=/((?:\\d{1,2}:)?\\d{2}:\\d{2}[.,]\\d{3})\\s*-->\\s*((?:\\d{1,2}:)?\\d{2}:\\d{2}[.,]\\d{3})/;
    for(let i=0;i<blocks.length;i++){
      const lines=blocks[i].trim().split('\\n');
      let tIdx=-1,m=null;
      for(let j=0;j<lines.length;j++){m=lines[j].match(timeRe);if(m){tIdx=j;break;}}
      if(tIdx===-1||!m)continue;
      const start=parseVttTime(m[1]),end=parseVttTime(m[2]);
      if(!Number.isFinite(start)||!Number.isFinite(end))continue;
      const txt=lines.slice(tIdx+1).join('\\n').replace(/\\{\\\\an\\d+\\}/gi,'').replace(/<\\/?[^>]+>/g,'').trim();
      if(txt)cues.push({start:start,end:end,text:txt});
    }
    return cues;
  }
  function renderSubOverlay(){
    if(!subOverlay||!subText)return;
    if(!subEnabled||subUserHidden){subText.innerText='';subText.style.display='none';return;}
    const cur=absPos(),active=[];
    for(let i=0;i<vttCues.length;i++){
      if(cur>=vttCues[i].start&&cur<=vttCues[i].end)active.push(vttCues[i].text);
    }
    if(active.length>0){subText.innerText=active.join('\\n');subText.style.display='inline-block';}
    else{subText.innerText='';subText.style.display='none';}
  }
  function reportSubWarning(msg,uid){
    console.warn('[SUB-UI] subtitleWarning:',msg);
    fetch('/subtitle-warning',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({warning:msg,mediaUid:uid})}).catch(function(){});
  }
  function fetchSubtitles(ver,uid){
    const targetUid=uid||currentUid;
    clearTrackElements();
    if(!subEnabled||subUserHidden){vttCues=[];renderSubOverlay();return;}
    const url='/subtitles.vtt?uid='+encodeURIComponent(targetUid)+'&v='+ver;
    fetch(url,{cache:'no-store'}).then(function(res){
      return res.text().then(function(body){
        if(targetUid!==currentUid||ver!==lastSubVer)return;
        const cues=res.ok?parseVtt(body):[];
        vttCues=cues;
        console.log('[SUB-UI] subtitleEnabled='+subEnabled+' subtitleFormat=vtt uid='+targetUid+' subtitleVersion='+ver+' status='+res.status+' cues='+cues.length);
        if(!res.ok||cues.length===0){
          reportSubWarning('Browser subtitle fetch returned status='+res.status+' cues='+cues.length,targetUid);
        }
        renderSubOverlay();
      });
    }).catch(function(err){
      if(targetUid!==currentUid)return;
      reportSubWarning('Browser subtitle fetch error: '+(err&&err.message?err.message:err),targetUid);
      vttCues=[];renderSubOverlay();
    });
  }
  function attachMedia(src,resumeSec,shouldPlay){
    if(hls){try{hls.destroy();}catch(_){}hls=null;}
    const isHls=src&&src.toLowerCase().indexOf('.m3u8')!==-1;
    if(isHls&&window.Hls&&window.Hls.isSupported()){
      hls=new window.Hls({enableWorker:true,lowLatencyMode:false,enableCEA708Captions:false,maxBufferLength:20,maxMaxBufferLength:40,backBufferLength:30});
      hls.loadSource(src);
      hls.attachMedia(v);
      hls.on(window.Hls.Events.MANIFEST_PARSED,function(){
        clearTrackElements();
        if(resumeSec>0)v.currentTime=resumeSec;
        updateTimeline();
        renderSubOverlay();
        tryFullscreen();
        if(shouldPlay)safePlay();
      });
      hls.on(window.Hls.Events.ERROR,function(ev,data){
        console.warn('[HLS-ERR]',data&&data.type,data&&data.details,'fatal='+(data&&data.fatal));
        if(!data||!data.fatal)return;
        if(data.type===window.Hls.ErrorTypes.NETWORK_ERROR){
          hls.startLoad();
        }else if(data.type===window.Hls.ErrorTypes.MEDIA_ERROR){
          hls.recoverMediaError();
        }else{
          try{hls.destroy();}catch(_){}
        }
      });
    }else{
      v.src=src;
      v.addEventListener('loadedmetadata',function onMeta(){
        v.removeEventListener('loadedmetadata',onMeta);
        clearTrackElements();
        if(resumeSec>0)v.currentTime=resumeSec;
        updateTimeline();
        renderSubOverlay();
        tryFullscreen();
        if(shouldPlay)safePlay();
      });
      v.load();
    }
  }
  v.addEventListener('timeupdate',function(){updateTimeline();renderSubOverlay();});
  v.addEventListener('progress',updateTimeline);
  seekEl.addEventListener('input',function(){
    isScrubbing=true;showControls();
    const dur=effDur(),pct=Number(seekEl.value)/10;
    seekPlayed.style.width=pct+'%';
    seekThumb.style.left=pct+'%';
    if(dur>0)timeLbl.textContent=fmtTime((Number(seekEl.value)/1000)*dur)+' / '+fmtTime(dur);
  });
  seekEl.addEventListener('change',function(){
    isScrubbing=false;showControls();
    const dur=effDur();
    if(dur<=0)return;
    v.currentTime=(Number(seekEl.value)/1000)*dur;
    updateTimeline();
    renderSubOverlay();
    postSyncAction('seek');sendState();
  });
  function showUnlock(){uWrap.classList.add('show');try{uBtn.focus();}catch(_){}}
  function hideUnlock(){uWrap.classList.remove('show');}
  function safePlay(){
    v.muted=false;v.volume=1;updateMuteIcon();
    const p=v.play();
    if(p&&typeof p.then==='function'){
      p.then(function(){hideUnlock();updatePlayIcon();scheduleHide();}).catch(function(err){
        if(err&&err.name==='NotAllowedError'){
          v.muted=true;updateMuteIcon();
          const mp=v.play();
          if(mp&&typeof mp.then==='function'){
            mp.then(function(){updatePlayIcon();showUnlock();scheduleHide();}).catch(function(){showUnlock();});
          }else{showUnlock();}
        }
      });
    }
  }
  uBtn.addEventListener('click',function(e){e.stopPropagation();hideUnlock();v.muted=false;v.volume=1;updateMuteIcon();v.play().catch(function(){});tryFullscreen();showControls();});
  function sendState(){
    const payload=JSON.stringify({mediaUid:currentUid,isPlaying:!v.paused&&!v.ended,playing:!v.paused&&!v.ended,buffering:buf,position:absPos(),positionSec:absPos(),duration:effDur(),volume:v.volume,muted:v.muted});
    if(ws&&ws.readyState===1){
      ws.send(payload);
    }else{
      fetch('/state',{method:'POST',headers:{'Content-Type':'application/json'},body:payload}).catch(function(){});
    }
  }
  function postSyncAction(type){
    if(isApplyingRemoteSync)return;
    fetch('/sync/action',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({type:type,positionSec:absPos(),mediaUid:currentUid})}).catch(function(){});
  }
  function applySubtitleState(enabled,fmt,ver,uid){
    subEnabled=!!enabled;
    subFormat=fmt||'vtt';
    lastSubVer=(ver!==undefined&&ver!==null)?ver:lastSubVer;
    const targetUid=uid||currentUid;
    updateCcIcon();
    if(!subEnabled||subUserHidden){
      clearTrackElements();
      destroyPgs();
      vttCues=[];
      renderSubOverlay();
      console.log('[SUB-UI] subtitleEnabled='+subEnabled+' subtitleFormat='+subFormat+' uid='+targetUid+' subtitleVersion='+lastSubVer+' hidden='+subUserHidden);
      return;
    }
    if(subFormat==='pgs'){
      loadPgsSubtitles(lastSubVer,targetUid);
    }else{
      destroyPgs();
      fetchSubtitles(lastSubVer,targetUid);
    }
  }
  function pollSyncState(){
    fetch('/sync/state',{cache:'no-store'}).then(function(r){return r.json();}).then(function(st){
      if(st.theme)applyTheme(st.theme);
      if(typeof st.durationSec==='number'&&st.durationSec>0&&st.durationSec!==window.MEDIA_DURATION_SEC){
        window.MEDIA_DURATION_SEC=st.durationSec;
        updateTimeline();
      }
      if(st.mediaUid&&st.mediaUid!==currentUid){
        resetForNewMedia(st.mediaUid,st.mediaVersion);
        attachMedia(st.mediaUrl||window.BROWSER_MEDIA_URL,0,true);
      }else if(st.mediaVersion&&st.mediaVersion!==lastMediaVer){
        lastMediaVer=st.mediaVersion;
        const resume=absPos(),wasPlaying=!v.paused;
        attachMedia(st.mediaUrl||window.BROWSER_MEDIA_URL,resume,wasPlaying);
      }
      const nextFmt=st.subtitleFormat||'vtt';
      const activeUid=st.mediaUid||currentUid;
      if(typeof st.subtitleEnabled==='boolean'&&(st.subtitleEnabled!==subEnabled||st.subtitleVersion!==lastSubVer||nextFmt!==subFormat)){
        applySubtitleState(st.subtitleEnabled,nextFmt,st.subtitleVersion,activeUid);
      }
    }).catch(function(){});
  }
  function connectWs(){
    const proto=location.protocol==='https:'?'wss://':'ws://';
    ws=new WebSocket(proto+location.host+'/ws');
    ws.onopen=function(){sendState();};
    ws.onclose=function(){clearTimeout(rt);rt=setTimeout(connectWs,2000);};
    ws.onmessage=function(e){
      try{
        const m=JSON.parse(e.data);
        if(m.cmd==='play')safePlay();
        else if(m.cmd==='pause')v.pause();
        else if(m.cmd==='seek'&&typeof m.value==='number')v.currentTime=m.value;
        else if(m.cmd==='volume'&&typeof m.value==='number'){v.volume=Math.min(1,Math.max(0,m.value));updateMuteIcon();}
        else if(m.cmd==='mute'){v.muted=!!m.value;updateMuteIcon();}
        else if(m.cmd==='updateTheme'&&m.theme){applyTheme(m.theme);}
        else if(m.cmd==='stop'){clearTrackElements();destroyPgs();v.pause();v.removeAttribute('src');v.load();}
        else if(m.cmd==='reloadMedia'){
          if(m.mediaUid&&m.mediaUid!==currentUid){
            resetForNewMedia(m.mediaUid,0);
            attachMedia(m.mediaUrl||window.BROWSER_MEDIA_URL,0,true);
            if(typeof m.subtitleEnabled==='boolean'){
              applySubtitleState(m.subtitleEnabled,m.subtitleFormat||'vtt',m.subtitleVersion||1,m.mediaUid);
            }
          }else{
            const r=(typeof m.resumeSec==='number')?m.resumeSec:absPos();
            attachMedia(m.mediaUrl||window.BROWSER_MEDIA_URL,r,!v.paused);
          }
        }
        else if(m.cmd==='reloadSubtitles'){
          if(!m.mediaUid||m.mediaUid===currentUid){
            applySubtitleState(m.subtitleEnabled,m.subtitleFormat,m.subtitleVersion,m.mediaUid||currentUid);
          }
        }
      }catch(_){}
    };
  }
  function togglePlay(){if(v.paused||v.ended)safePlay();else v.pause();showControls();}
  function toggleCc(){
    subUserHidden=!subUserHidden;
    updateCcIcon();
    applySubtitleState(subEnabled,subFormat,lastSubVer,currentUid);
    showControls();
  }
  function toggleFullscreen(){
    if(!(document.fullscreenElement||document.webkitFullscreenElement||document.mozFullScreenElement)){tryFullscreen();}
    else if(document.exitFullscreen){document.exitFullscreen().catch(function(){});}
    else if(document.webkitExitFullscreen){document.webkitExitFullscreen();}
    else if(document.mozCancelFullScreen){document.mozCancelFullScreen();}
    showControls();
  }
  controls.addEventListener('click',function(e){e.stopPropagation();showControls();});
  ppBtn.addEventListener('click',function(e){e.stopPropagation();togglePlay();});
  centerPp.addEventListener('click',function(e){e.stopPropagation();togglePlay();});
  rewBtn.addEventListener('click',function(e){e.stopPropagation();seekBy(-10);showControls();});
  fwdBtn.addEventListener('click',function(e){e.stopPropagation();seekBy(10);showControls();});
  muteBtn.addEventListener('click',function(e){e.stopPropagation();v.muted=!v.muted;if(!v.muted&&v.volume===0)v.volume=1;updateMuteIcon();sendState();showControls();});
  ccBtn.addEventListener('click',function(e){e.stopPropagation();toggleCc();});
  f.addEventListener('click',function(e){e.stopPropagation();toggleFullscreen();});
  function handleSurfaceTap(clientX){
    tryFullscreen();
    const now=Date.now();
    const w=root.clientWidth||window.innerWidth||1;
    if(now-lastTapTime<300){
      clearTimeout(tapTimer);
      lastTapTime=0;
      if(clientX<w*0.45){seekBy(-10);}
      else if(clientX>w*0.55){seekBy(10);}
      return;
    }
    lastTapTime=now;
    lastTapX=clientX;
    clearTimeout(tapTimer);
    tapTimer=setTimeout(function(){
      toggleControlsVisibility();
    },260);
  }
  root.addEventListener('click',function(e){
    if(controls.contains(e.target)||centerPp.contains(e.target)||uWrap.contains(e.target))return;
    handleSurfaceTap(e.clientX||0);
  });
  v.addEventListener('play',function(){updatePlayIcon();sendState();postSyncAction('play');scheduleHide();});
  v.addEventListener('pause',function(){updatePlayIcon();sendState();postSyncAction('pause');showControls();});
  v.addEventListener('seeked',function(){updateTimeline();renderSubOverlay();sendState();postSyncAction('seek');});
  function onFullscreenChange(){
    updateFsIcon();
    showControls();
    setTimeout(showControls,50);
  }
  document.addEventListener('fullscreenchange',onFullscreenChange);
  document.addEventListener('webkitfullscreenchange',onFullscreenChange);
  document.addEventListener('mozfullscreenchange',onFullscreenChange);
  const focusOrder=[centerPp,seekEl,ppBtn,rewBtn,fwdBtn,muteBtn,ccBtn,f];
  const btnRow=[ppBtn,rewBtn,fwdBtn,muteBtn,ccBtn,f];
  document.addEventListener('keydown',function(e){
    showControls();
    const k=e.key;
    const ae=document.activeElement;
    if(k===' '||k==='k'||k==='K'||k==='MediaPlayPause'){
      e.preventDefault();togglePlay();return;
    }
    if(k==='f'||k==='F'){e.preventDefault();toggleFullscreen();return;}
    if(k==='c'||k==='C'){e.preventDefault();toggleCc();return;}
    if(k==='MediaFastForward'){e.preventDefault();seekBy(10);return;}
    if(k==='MediaRewind'){e.preventDefault();seekBy(-10);return;}
    if(k==='ArrowLeft'){
      e.preventDefault();
      if(btnRow.indexOf(ae)>0){btnRow[btnRow.indexOf(ae)-1].focus();}
      else{seekBy(-10);}
      return;
    }
    if(k==='ArrowRight'){
      e.preventDefault();
      const idx=btnRow.indexOf(ae);
      if(idx>=0&&idx<btnRow.length-1){btnRow[idx+1].focus();}
      else{seekBy(10);}
      return;
    }
    if(k==='ArrowUp'){
      e.preventDefault();
      if(btnRow.indexOf(ae)>=0){seekEl.focus();}
      else{centerPp.focus();}
      return;
    }
    if(k==='ArrowDown'){
      e.preventDefault();
      if(ae===centerPp){seekEl.focus();}
      else if(ae===seekEl){ppBtn.focus();}
      else if(focusOrder.indexOf(ae)===-1){ppBtn.focus();}
      return;
    }
    if(k==='Enter'||k==='Select'){
      if(ae&&typeof ae.click==='function'&&ae!==document.body&&ae!==root){
        e.preventDefault();ae.click();
      }else{
        e.preventDefault();togglePlay();
      }
    }
  });
  root.addEventListener('mousemove',showControls);
  root.addEventListener('pointermove',showControls);
  root.addEventListener('touchstart',showControls,{passive:true});
  function startPlayer(){
    updatePlayIcon();updateMuteIcon();updateCcIcon();updateFsIcon();
    attachMedia(window.BROWSER_MEDIA_URL,0,true);
    if(subEnabled)applySubtitleState(subEnabled,subFormat,$_subtitleVersion,currentUid);
    updateTimeline();
    connectWs();
    pollSyncState();
    tryFullscreen();
    showControls();
    setInterval(sendState,1500);
    setInterval(pollSyncState,1500);
  }
  if(document.readyState==='loading'){document.addEventListener('DOMContentLoaded',startPlayer);}
  else{startPlayer();}
})();
</script>
</body>
</html>''';
  }

  void _addCors(HttpResponse res) {
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS, HEAD');
    res.headers.set('Access-Control-Allow-Headers', '*');
  }

  Future<void> stop() async {
    await _cancelAndCleanLocalHls();
    await _cancelAndCleanSubtitles();
    final dir = _hlsDir;
    _hlsDir = null;
    if (dir != null && await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
    for (final ws in _browserSockets.toList()) {
      try {
        await ws.close();
      } catch (_) {}
    }
    _browserSockets.clear();
    await _webServer?.close(force: true);
    _webServer = null;
    await _mediaProxy.stop();
    _httpClient?.close(force: true);
    _httpClient = null;
    _proxiedDirectUrl = null;
    _proxiedBrowserUrl = null;
    _useLocalHls = false;
    _log('CastWebRelayServer stopped');
  }
}
