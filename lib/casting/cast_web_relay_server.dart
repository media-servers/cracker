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
  int _mediaVersion = 1;
  int _subtitleVersion = 1;
  int _selectedAudioIndex = -1;
  int _selectedSubtitleIndex = -1;
  double _totalDurationSec = 0;

  // On-device FFmpeg HLS + subtitle state
  Directory? _hlsDir;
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
                entity.path.endsWith('.m3u8') ||
                entity.path.endsWith('.vtt') ||
                entity.path.endsWith('.sup'))) {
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
    final dir = _hlsDir;
    if (dir != null) {
      for (final name in const ['subtitles.vtt', 'subtitles.sup']) {
        final subFile = File('${dir.path}/$name');
        if (await subFile.exists()) {
          try {
            await subFile.delete();
          } catch (_) {}
        }
      }
    }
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

  Future<bool> _extractLocalSubtitle() async {
    final targetSubIdx = _selectedSubtitleIndex;
    if (targetSubIdx < 0) return false;
    final dir = await _ensureHlsDir();
    final outFile = File('${dir.path}/subtitles.vtt');
    if (await outFile.exists()) {
      try {
        await outFile.delete();
      } catch (_) {}
    }

    final auth = stripTokenAndBuildAuth(_upstreamUrl);
    final ffmpegAuthHeader = _formatFfmpegAuthHeader(auth.headers['Authorization']);
    final inputUrl = _dedupeStaticQuery(auth.cleanUrl);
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
      '-i',
      inputUrl,
      '-map',
      '0:$targetSubIdx?',
      '-c:s',
      'webvtt',
      outFile.path,
    ];

    _lastSubCmd = _maskFfmpegArgs(args);
    _lastSubRc = null;
    _lastSubFailTrace = null;
    _lastSubLogs = const [];

    _log(
      '[FFMPEG-SUB] start subIdx=$targetSubIdx '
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
      const Duration(seconds: 25),
      onTimeout: () => null,
    );
    if (_activeSubSession == session) {
      _activeSubSession = null;
    }
    if (_selectedSubtitleIndex != targetSubIdx) return false;

    if (rcVal != null && ReturnCode.isSuccess(ReturnCode(rcVal)) && await outFile.exists()) {
      final bytes = await outFile.readAsBytes();
      final preview = utf8.decode(bytes.take(32).toList(), allowMalformed: true).trimLeft();
      if (bytes.isNotEmpty && preview.startsWith('WEBVTT')) {
        _localSubtitleReady = true;
        _subtitleWarning = null;
        _log('[FFMPEG-SUB] ready bytes=${bytes.length}');
        return true;
      }
    }

    _log('[FFMPEG-SUB] failed rc=$rcVal');
    _localSubtitleReady = false;
    return false;
  }

  Future<bool> _extractLocalPgsSubtitle() async {
    final targetSubIdx = _selectedSubtitleIndex;
    if (targetSubIdx < 0) return false;
    final dir = await _ensureHlsDir();
    final outFile = File('${dir.path}/subtitles.sup');
    if (await outFile.exists()) {
      try {
        await outFile.delete();
      } catch (_) {}
    }

    final auth = stripTokenAndBuildAuth(_upstreamUrl);
    final ffmpegAuthHeader = _formatFfmpegAuthHeader(auth.headers['Authorization']);
    final inputUrl = _dedupeStaticQuery(auth.cleanUrl);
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
      '2000000',
      '-probesize',
      '2000000',
      '-i',
      inputUrl,
      '-map',
      '0:$targetSubIdx?',
      '-c:s',
      'copy',
      outFile.path,
    ];

    _lastSubCmd = _maskFfmpegArgs(subArgs);
    _lastSubRc = null;
    _lastSubFailTrace = null;
    _lastSubLogs = const [];

    _log(
      '[FFMPEG-SUB] start PGS subIdx=$targetSubIdx '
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
    if (_selectedSubtitleIndex != targetSubIdx) return false;

    if (rcVal != null && ReturnCode.isSuccess(ReturnCode(rcVal)) && await outFile.exists()) {
      final len = await outFile.length();
      if (len > 0) {
        _localSubtitleFormat = 'pgs';
        _localSubtitleReady = true;
        _subtitleWarning = null;
        _log('[FFMPEG-SUB] PGS ready bytes=$len');
        return true;
      }
    }

    _log('[FFMPEG-SUB] PGS failed rc=$rcVal');
    _localSubtitleReady = false;
    return false;
  }

  Future<void> _prepareSubtitleState({bool asyncExtraction = true}) async {
    await _cancelAndCleanSubtitles();
    if (_selectedSubtitleIndex < 0) return;

    final codecLower = _subtitleCodec?.trim().toLowerCase() ?? '';
    if (_pgsSubtitleCodecs.contains(codecLower)) {
      _localSubtitleFormat = 'pgs';
      if (asyncExtraction) {
        unawaited(_extractLocalPgsSubtitle().then((ok) {
          if (ok) {
            _subtitleVersion++;
            _sendWsCommand('reloadSubtitles', extra: {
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
      _localSubtitleReady = true;
      _subtitleWarning = null;
      return;
    }

    if (asyncExtraction) {
      unawaited(_extractLocalSubtitle().then((ok) {
        if (ok) {
          _subtitleVersion++;
          _sendWsCommand('reloadSubtitles', extra: {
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
    String? title,
    String? subtitleUpstreamUrl,
    String? subtitleCodec,
    String? artUpstreamUrl,
    String mdnsHostLabel = 'cracker',
    String? customLogoPath,
    double totalDurationSec = 0,
    int audioIndex = -1,
    int subtitleIndex = -1,
    double startPositionSec = 0,
    bool useLocalHls = false,
    int audioCount = 0,
    String? detectedAudioCodec,
    String? targetDeviceIp,
  }) async {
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
    }

    final sameMedia = _webServer != null &&
        _upstreamUrl == upstreamUrl &&
        _browserMediaUrl == browserMediaUrl &&
        _selectedAudioIndex == audioIndex &&
        _useLocalHls == useLocalHls &&
        (!_useLocalHls || _activeAudioSession != null);
    final subChanged = _selectedSubtitleIndex != subtitleIndex ||
        _subtitleUpstreamUrl != subtitleUpstreamUrl ||
        _subtitleCodec != subtitleCodec;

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
          'subtitleEnabled': _isSubtitleEnabled,
          'subtitleFormat': _localSubtitleFormat,
          'subtitleVersion': _subtitleVersion,
        });
      }
      return;
    }

    _log(
      '[CAST-MODE] useLocalHls=$_useLocalHls '
      'audioCount=$audioCount detectedCodec=${(detectedAudioCodec?.isNotEmpty ?? false) ? detectedAudioCodec : "unknown"} '
      'subIdx=$_selectedSubtitleIndex subCodec=${_subtitleCodec ?? "none"}',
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
    _log('Registered media v$_mediaVersion (hls=$browserIsHls, localHls=$_useLocalHls, subIdx=$_selectedSubtitleIndex)');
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
    int? audioIndex,
    int? subtitleIndex,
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
        '[CAST-MODE] useLocalHls=$_useLocalHls '
        'audioCount=$audioCount detectedCodec=${(detectedAudioCodec?.isNotEmpty ?? false) ? detectedAudioCodec : "unknown"} '
        'subIdx=$_selectedSubtitleIndex subCodec=${_subtitleCodec ?? "none"}',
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
        'mediaUrl': _browserMediaPath(),
        'resumeSec': _useLocalHls ? 0 : null,
        'subtitleUrl': _isSubtitleEnabled
            ? (_localSubtitleFormat == 'pgs'
                ? '/subtitles.sup?v=$_subtitleVersion'
                : '/subtitles.vtt?v=$_subtitleVersion')
            : '',
      });
    } else if (subChanged) {
      _sendWsCommand('reloadSubtitles', extra: {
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
    if (_useLocalHls) {
      return '/local-hls/master.m3u8?v=$_mediaVersion';
    }
    final isHls = _browserMediaUrl.toLowerCase().contains('.m3u8');
    return isHls
        ? '/media/master.m3u8?v=$_mediaVersion'
        : '/media/stream.mp4?v=$_mediaVersion';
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

      if (path == '/sync/state' || path == '/state') {
        req.response.headers.contentType = ContentType.json;
        req.response.headers.set('Cache-Control', 'no-store');
        req.response.write(jsonEncode({
          'playing': _syncPlaying,
          'positionSec': _syncPositionSec,
          'updatedAt': _syncUpdatedAtMs,
          'mediaVersion': _mediaVersion,
          'subtitleVersion': _subtitleVersion,
          'subtitleEnabled': _isSubtitleEnabled,
          'subtitleFormat': _localSubtitleFormat,
          'subtitleWarning': _subtitleWarning,
          'mediaUrl': _browserMediaPath(),
        }));
        await req.response.close();
        return;
      }

      if (path == '/sync/action' && req.method == 'POST') {
        final body = await utf8.decoder.bind(req).join();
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
    }));
    await req.response.close();
  }

  Future<void> _servePgsSubtitles(HttpRequest req) async {
    final dir = await _ensureHlsDir();
    final file = File('${dir.path}/subtitles.sup');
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

  Future<List<int>?> _fetchUpstreamSubtitleBytes() async {
    final subUrl = _subtitleUpstreamUrl;
    if (subUrl == null || subUrl.isEmpty || _selectedSubtitleIndex < 0) {
      return null;
    }
    final auth = stripTokenAndBuildAuth(subUrl);
    final streamExtRe = RegExp(r'Stream\.[a-zA-Z0-9]+', caseSensitive: false);
    final candidates = <String>[];
    if (streamExtRe.hasMatch(auth.cleanUrl)) {
      final vttUrl = auth.cleanUrl.replaceFirst(streamExtRe, 'Stream.vtt');
      final srtUrl = auth.cleanUrl.replaceFirst(streamExtRe, 'Stream.srt');
      candidates.add(vttUrl);
      if (srtUrl != vttUrl) candidates.add(srtUrl);
    } else {
      candidates.add(auth.cleanUrl);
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
          return bytes;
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

  /// Serves `/subtitles.vtt` from upstream `Stream.vtt`/`Stream.srt` or
  /// on-device FFmpeg extraction (`<tempDir>/cracker_cast_hls/subtitles.vtt`).
  Future<void> _serveSubtitles(HttpRequest req) async {
    if (_selectedSubtitleIndex < 0 || _subtitleWarning != null) {
      _log('[SUB-RELAY] idx=$_selectedSubtitleIndex enabled=false upstream=0 bytes=0');
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    final dir = await _ensureHlsDir();
    final localSubFile = File('${dir.path}/subtitles.vtt');
    List<int>? outBytes;

    if (_localSubtitleReady && await localSubFile.exists()) {
      final localBytes = await localSubFile.readAsBytes();
      if (localBytes.isNotEmpty) {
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
        outBytes = utf8.encode(vtt);
      }
    }

    if (outBytes == null || outBytes.isEmpty) {
      _log('[SUB-RELAY] idx=$_selectedSubtitleIndex enabled=false bytes=0');
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    _log('[SUB-RELAY] idx=$_selectedSubtitleIndex enabled=true bytes=${outBytes.length}');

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
    final safeCode = _escHtml(_browserCode);
    final safeMedia = _escHtml(_browserMediaPath());
    final safeHost = _escHtml(_mdnsHostLabel);
    final initialSubEnabled =
        _selectedSubtitleIndex >= 0 && _subtitleUpstreamUrl != null;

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
#stage{position:relative;flex:1;min-height:0;display:flex;background:#000}
video{width:100%;height:100%;background:#000;outline:none;min-height:0}
#seek-bar{display:flex;align-items:center;gap:10px;padding:8px 14px;background:#0b0b0b;border-top:1px solid #222;font-size:12px;font-variant-numeric:tabular-nums}
#seek-bar.hidden{display:none}
#seek{flex:1;accent-color:#f59e0b;cursor:pointer}
#time-label{color:#d1d5db;min-width:110px;text-align:right}
#unlock-overlay{position:absolute;inset:0;display:none;align-items:center;justify-content:center;background:rgba(0,0,0,0.78);z-index:20}
#unlock-overlay.show{display:flex}
#unlock{background:#f59e0b;color:#111;border:3px solid transparent;border-radius:14px;padding:16px 28px;font-size:18px;font-weight:700;cursor:pointer;box-shadow:0 12px 32px rgba(0,0,0,0.6)}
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
  <div id="stage">
    <video id="v" autoplay playsinline preload="metadata" crossorigin="anonymous"></video>
    <div id="subtitle-overlay" style="position: absolute; bottom: 8%; left: 50%; transform: translateX(-50%); max-width: 85%; text-align: center; pointer-events: none; z-index: 9999; font-size: clamp(16px, 2.2vw, 28px); line-height: 1.4; color: #fff; background: rgba(0, 0, 0, 0.72); padding: 4px 12px; border-radius: 6px; display: none; white-space: pre-line;"></div>
    <div id="unlock-overlay" role="dialog" aria-label="Unlock Playback">
      <button id="unlock" type="button" tabindex="0">Press OK to Start Playback</button>
    </div>
  </div>
  <div id="seek-bar" class="${_totalDurationSec > 0 ? '' : 'hidden'}">
    <button id="pp" type="button">Pause</button>
    <input id="seek" type="range" min="0" max="1000" value="0" aria-label="Seek">
    <span id="time-label">00:00 / 00:00</span>
  </div>
</div>
<script>
window.MEDIA_DURATION_SEC=$_totalDurationSec;
window.BROWSER_MEDIA_URL='$safeMedia';
(function(){
  const v=document.getElementById('v'),t=document.getElementById('title'),s=document.getElementById('status'),f=document.getElementById('fs'),uWrap=document.getElementById('unlock-overlay'),uBtn=document.getElementById('unlock'),subOverlay=document.getElementById('subtitle-overlay'),seekBar=document.getElementById('seek-bar'),seekEl=document.getElementById('seek'),timeLbl=document.getElementById('time-label'),ppBtn=document.getElementById('pp');
  v.muted=false;v.playsInline=true;
  let ws=null,rt=null,hls=null,pgsRenderer=null,buf=false,isApplyingRemoteSync=false,isScrubbing=false,lastMediaVer=$_mediaVersion,lastSubVer=$_subtitleVersion,subEnabled=$initialSubEnabled,subFormat='$_localSubtitleFormat',vttCues=[];
  function destroyPgs(){
    if(pgsRenderer){
      try{pgsRenderer.dispose();}catch(e){}
      pgsRenderer=null;
    }
  }
  function loadPgsSubtitles(ver){
    destroyPgs();
    vttCues=[];
    renderSubOverlay();
    const videoEl=document.getElementById('v');
    if(!window.libpgs||!window.libpgs.PgsRenderer){
      console.warn('[SUB-UI] libpgs not loaded');
      return;
    }
    pgsRenderer=new window.libpgs.PgsRenderer({
      video:videoEl,
      subUrl:'/subtitles.sup?v='+ver,
    });
    console.log('[SUB-UI] libpgs attached /subtitles.sup?v='+ver);
  }
  function fmtTime(sec){
    if(!Number.isFinite(sec)||sec<0)sec=0;
    const tot=Math.floor(sec),h=Math.floor(tot/3600),m=Math.floor((tot%3600)/60),sc=tot%60;
    const pad=function(n){return n<10?'0'+n:''+n;};
    return h>0?(h+':'+pad(m)+':'+pad(sc)):(pad(m)+':'+pad(sc));
  }
  function absPos(){return Number.isFinite(v.currentTime)?v.currentTime:0;}
  function effDur(){
    const vd=(Number.isFinite(v.duration)&&v.duration>0)?v.duration:0;
    return vd>0?vd:(window.MEDIA_DURATION_SEC>0?window.MEDIA_DURATION_SEC:0);
  }
  function updateTimeline(){
    const dur=effDur(),pos=Math.min(dur>0?dur:1e9,absPos());
    if(dur>0){
      seekBar.classList.remove('hidden');
      if(!isScrubbing)seekEl.value=Math.round((pos/dur)*1000);
      timeLbl.textContent=fmtTime(pos)+' / '+fmtTime(dur);
    }else{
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
    if(!subOverlay)return;
    if(!subEnabled){subOverlay.innerText='';subOverlay.style.display='none';return;}
    const cur=absPos(),active=[];
    if(vttCues.length>0){
      for(let i=0;i<vttCues.length;i++){if(cur>=vttCues[i].start&&cur<=vttCues[i].end)active.push(vttCues[i].text);}
    }else if(v.textTracks&&v.textTracks.length>0){
      for(let tIdx=0;tIdx<v.textTracks.length;tIdx++){
        const tr=v.textTracks[tIdx];
        if(tr.mode==='disabled')tr.mode='hidden';
        if(tr.activeCues&&tr.activeCues.length>0){
          for(let cIdx=0;cIdx<tr.activeCues.length;cIdx++){
            const txt=(tr.activeCues[cIdx].text||'').replace(/\\{\\\\an\\d+\\}/gi,'').replace(/<[^>]+>/g,'').trim();
            if(txt)active.push(txt);
          }
          break;
        }
      }
    }
    if(active.length>0){subOverlay.innerText=active.join('\\n');subOverlay.style.display='block';}
    else{subOverlay.innerText='';subOverlay.style.display='none';}
  }
  function fetchSubtitles(ver){
    if(!subEnabled){vttCues=[];renderSubOverlay();return;}
    fetch('/subtitles.vtt?v='+ver,{cache:'no-store'}).then(function(res){
      return res.text().then(function(body){
        const cues=res.ok?parseVtt(body):[];
        vttCues=cues;
        console.log('[SUB-UI] enabled='+subEnabled+' status='+res.status+' cues='+cues.length);
        renderSubOverlay();
      });
    }).catch(function(){
      console.log('[SUB-UI] enabled='+subEnabled+' status=0 cues=0');
      vttCues=[];renderSubOverlay();
    });
  }
  function attachMedia(src,resumeSec,shouldPlay){
    if(hls){try{hls.destroy();}catch(_){}hls=null;}
    const isHls=src&&src.toLowerCase().indexOf('.m3u8')!==-1;
    if(isHls&&window.Hls&&window.Hls.isSupported()){
      hls=new window.Hls({enableWorker:true,lowLatencyMode:false,enableCEA708Captions:true,maxBufferLength:20,maxMaxBufferLength:40,backBufferLength:30});
      hls.loadSource(src);
      hls.attachMedia(v);
      hls.on(window.Hls.Events.MANIFEST_PARSED,function(){
        if(resumeSec>0)v.currentTime=resumeSec;
        renderSubOverlay();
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
        if(resumeSec>0)v.currentTime=resumeSec;
        renderSubOverlay();
        if(shouldPlay)safePlay();
      });
      v.load();
    }
  }
  v.addEventListener('timeupdate',function(){updateTimeline();renderSubOverlay();});
  seekEl.addEventListener('input',function(){
    isScrubbing=true;
    const dur=effDur();
    if(dur>0)timeLbl.textContent=fmtTime((Number(seekEl.value)/1000)*dur)+' / '+fmtTime(dur);
  });
  seekEl.addEventListener('change',function(){
    isScrubbing=false;
    const dur=effDur();
    if(dur<=0)return;
    v.currentTime=(Number(seekEl.value)/1000)*dur;
    postSyncAction('seek');sendState();
  });
  function showUnlock(){uWrap.classList.add('show');try{uBtn.focus();}catch(_){}}
  function hideUnlock(){uWrap.classList.remove('show');}
  function safePlay(){
    v.muted=false;v.volume=1;
    const p=v.play();
    if(p&&typeof p.then==='function'){
      p.then(function(){hideUnlock();}).catch(function(err){if(err&&err.name==='NotAllowedError')showUnlock();});
    }
  }
  uBtn.addEventListener('click',function(){hideUnlock();v.muted=false;v.volume=1;v.play().catch(function(){});});
  function sendState(){
    if(!ws||ws.readyState!==1)return;
    ws.send(JSON.stringify({isPlaying:!v.paused&&!v.ended,buffering:buf,position:absPos(),duration:effDur(),volume:v.volume,muted:v.muted}));
  }
  function postSyncAction(type){
    if(isApplyingRemoteSync)return;
    fetch('/sync/action',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({type:type,positionSec:absPos()})}).catch(function(){});
  }
  function applySubtitleState(enabled,fmt,ver){
    subEnabled=!!enabled;
    subFormat=fmt||'vtt';
    lastSubVer=ver||lastSubVer;
    if(!subEnabled){
      destroyPgs();
      vttCues=[];
      renderSubOverlay();
      return;
    }
    if(subFormat==='pgs'){
      loadPgsSubtitles(lastSubVer);
    }else{
      destroyPgs();
      fetchSubtitles(lastSubVer);
    }
  }
  function pollSyncState(){
    fetch('/sync/state',{cache:'no-store'}).then(function(r){return r.json();}).then(function(st){
      if(st.mediaVersion&&st.mediaVersion!==lastMediaVer){
        lastMediaVer=st.mediaVersion;
        const resume=absPos(),wasPlaying=!v.paused;
        attachMedia(st.mediaUrl||window.BROWSER_MEDIA_URL,resume,wasPlaying);
      }
      const nextFmt=st.subtitleFormat||'vtt';
      if(typeof st.subtitleEnabled==='boolean'&&(st.subtitleEnabled!==subEnabled||st.subtitleVersion!==lastSubVer||nextFmt!==subFormat)){
        applySubtitleState(st.subtitleEnabled,nextFmt,st.subtitleVersion);
      }
    }).catch(function(){});
  }
  function connectWs(){
    const proto=location.protocol==='https:'?'wss://':'ws://';
    ws=new WebSocket(proto+location.host+'/ws');
    ws.onopen=function(){s.textContent='Connected';s.className='ok';sendState();};
    ws.onclose=function(){s.textContent='Reconnecting...';s.className='';clearTimeout(rt);rt=setTimeout(connectWs,2000);};
    ws.onmessage=function(e){
      try{
        const m=JSON.parse(e.data);
        if(m.cmd==='play')safePlay();
        else if(m.cmd==='pause')v.pause();
        else if(m.cmd==='seek'&&typeof m.value==='number')v.currentTime=m.value;
        else if(m.cmd==='volume'&&typeof m.value==='number')v.volume=Math.min(1,Math.max(0,m.value));
        else if(m.cmd==='mute')v.muted=!!m.value;
        else if(m.cmd==='stop'){destroyPgs();v.pause();v.removeAttribute('src');v.load();}
        else if(m.cmd==='reloadMedia'){const r=(typeof m.resumeSec==='number')?m.resumeSec:absPos();attachMedia(m.mediaUrl||window.BROWSER_MEDIA_URL,r,!v.paused);}
        else if(m.cmd==='reloadSubtitles'){applySubtitleState(m.subtitleEnabled,m.subtitleFormat,m.subtitleVersion);}
      }catch(_){}
    };
  }
  function togglePlay(){if(v.paused||v.ended)safePlay();else v.pause();}
  ppBtn.addEventListener('click',togglePlay);
  v.addEventListener('click',togglePlay);
  v.addEventListener('play',function(){ppBtn.textContent='Pause';sendState();postSyncAction('play');});
  v.addEventListener('pause',function(){ppBtn.textContent='Play';sendState();postSyncAction('pause');});
  v.addEventListener('seeked',function(){sendState();postSyncAction('seek');});
  f.addEventListener('click',function(){if(!document.fullscreenElement)document.getElementById('wrap').requestFullscreen().catch(function(){});else document.exitFullscreen().catch(function(){});});
  attachMedia(window.BROWSER_MEDIA_URL,0,true);
  applySubtitleState(subEnabled,subFormat,lastSubVer);
  updateTimeline();
  connectWs();
  setInterval(sendState,1500);
  setInterval(pollSyncState,1500);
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
