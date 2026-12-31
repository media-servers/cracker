import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class AppUpdateRelease {
  const AppUpdateRelease({
    required this.version,
    required this.currentVersion,
    required this.tagName,
    required this.changelog,
    required this.htmlUrl,
    required this.apkUrl,
    required this.apkName,
    required this.apkSizeBytes,
    required this.isNewer,
  });

  final String version;
  final String currentVersion;
  final String tagName;
  final String changelog;
  final String htmlUrl;
  final String? apkUrl;
  final String? apkName;
  final int? apkSizeBytes;
  final bool isNewer;
}

class AppDownloadProgress {
  const AppDownloadProgress({
    required this.bytesReceived,
    required this.totalBytes,
    required this.bytesPerSecond,
  });

  final int bytesReceived;
  final int totalBytes;
  final double bytesPerSecond;

  double get fraction => totalBytes > 0 ? (bytesReceived / totalBytes).clamp(0.0, 1.0) : 0.0;

  int? get etaSeconds {
    if (totalBytes <= 0 || bytesPerSecond <= 1) return null;
    final remaining = totalBytes - bytesReceived;
    if (remaining <= 0) return 0;
    return (remaining / bytesPerSecond).ceil();
  }
}

class AppUpdaterService {
  AppUpdaterService._() {
    if (!kIsWeb && Platform.isAndroid) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onInstallResult' && call.arguments is Map) {
          final args = call.arguments as Map;
          final success = args['success'] == true;
          final message = args['message'] as String?;
          _installResults.add((success: success, message: message));
        }
      });
    }
  }
  static final AppUpdaterService instance = AppUpdaterService._();

  static const MethodChannel _channel = MethodChannel('com.cheesy.cracker/app_updater');
  static const EventChannel _progressChannel = EventChannel('com.cheesy.cracker/app_updater_progress');
  static const String latestReleaseApi =
      'https://api.github.com/repos/media-servers/cracker/releases/latest';

  final _installResults = StreamController<({bool success, String? message})>.broadcast();
  Stream<({bool success, String? message})> get onInstallResult => _installResults.stream;

  Stream<Map<String, dynamic>> get nativeProgressStream => _progressChannel
      .receiveBroadcastStream()
      .where((event) => event is Map)
      .map((event) => Map<String, dynamic>.from(event as Map));

  Future<bool> startNativeDownload({
    required String url,
    required String version,
    int expectedBytes = 0,
  }) async {
    if (!Platform.isAndroid) return false;
    return (await _channel.invokeMethod<bool>('startUpdateDownload', {
          'url': url,
          'version': version,
          'expectedBytes': expectedBytes,
        })) ??
        false;
  }

  Future<void> cancelNativeDownload() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('cancelUpdateDownload');
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> getNativeDownloadState() async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('getUpdateDownloadState');
      return raw;
    } catch (_) {
      return null;
    }
  }

  Future<bool> canRequestPackageInstalls() async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('canRequestPackageInstalls')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openInstallUnknownAppsSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('openInstallUnknownAppsSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> installApk(String filePath) async {
    if (!Platform.isAndroid) return false;
    final res = await _channel.invokeMethod<bool>('installApk', {'filePath': filePath});
    return res == true;
  }

  Future<void> cleanupStaleApks() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final cacheDir = await getTemporaryDirectory();
      final updatesDir = Directory(p.join(cacheDir.path, 'updates'));
      if (await updatesDir.exists()) {
        await for (final entity in updatesDir.list()) {
          if (entity is File && (entity.path.endsWith('.apk') || entity.path.endsWith('.part'))) {
            await entity.delete();
          }
        }
      }
    } catch (e) {
      debugPrint('[AppUpdater] Stale APK cleanup skipped: $e');
    }
  }

  /// Checks `releases/latest` on GitHub. Uses a short timeout so offline or
  /// LAN-only app launches never stall.
  Future<AppUpdateRelease?> checkForLatestUpdate({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final info = await PackageInfo.fromPlatform();
    final currentVersion = info.version.trim();
    final currentBuild = info.buildNumber.trim();
    final installedFull = currentBuild.isNotEmpty ? '$currentVersion+$currentBuild' : currentVersion;

    final response = await http.get(
      Uri.parse(latestReleaseApi),
      headers: const {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'Cracker-Updater',
      },
    ).timeout(timeout);

    if (response.statusCode != 200) {
      debugPrint('[AppUpdater] GitHub API error: HTTP ${response.statusCode}');
      throw HttpException('GitHub API returned HTTP ${response.statusCode}');
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final rawTag = (json['tag_name'] as String? ?? '').trim();
    final remoteVersion = rawTag.replaceFirst(RegExp(r'^v', caseSensitive: false), '').split('+').first.trim();
    if (remoteVersion.isEmpty) {
      throw const FormatException('Latest GitHub release is missing tag_name');
    }

    final cmp = compareVersions(rawTag, installedFull);
    final isNewer = cmp > 0;
    debugPrint(
      '[AppUpdater] installed=$installedFull remoteTag=$rawTag cmp=$cmp isNewer=$isNewer',
    );

    final assets = (json['assets'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>();
    final matchedAsset = selectPlatformAsset(assets);
    final rawBody = (json['body'] as String? ?? '').trim();

    return AppUpdateRelease(
      version: remoteVersion,
      currentVersion: currentVersion,
      tagName: rawTag,
      changelog: parseChangelogOnly(rawBody),
      htmlUrl: (json['html_url'] as String? ?? '').isNotEmpty
          ? json['html_url'] as String
          : 'https://github.com/media-servers/cracker/releases/latest',
      apkUrl: matchedAsset?['browser_download_url'] as String?,
      apkName: matchedAsset?['name'] as String?,
      apkSizeBytes: (matchedAsset?['size'] as num?)?.toInt(),
      isNewer: isNewer,
    );
  }

  /// Strips GitHub Release boilerplate (HTML comments, badges, checksums tables,
  /// Full Changelog compare links, and download/docker sections) so only the
  /// changelog notes remain.
  static String parseChangelogOnly(String rawBody) {
    if (rawBody.trim().isEmpty) return '';
    var text = rawBody
        .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
        .replaceAll(RegExp(r'\[!\[[^\]]*\]\([^)]*\)\]\([^)]*\)'), '')
        .replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '')
        .replaceAll(
          RegExp(
            r'^#{1,3}\s*(?:Checksums|SHA-?256|Assets|Downloads|Docker|Self-Hosting|Verification|Installation)\b[\s\S]*?(?=^#{1,3}\s|\Z)',
            multiLine: true,
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(r'^\*\*Full Changelog\*\*:.*$', multiLine: true, caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'^Full Changelog:.*$', multiLine: true, caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    return text;
  }

  /// Selects strictly the matching binary asset for the running OS/arch,
  /// ignoring checksums, signatures, and other platform packages.
  static Map<String, dynamic>? selectPlatformAsset(List<Map<String, dynamic>> assets) {
    final valid = assets.where((a) {
      final name = (a['name'] as String? ?? '').toLowerCase();
      return name.isNotEmpty &&
          !name.endsWith('.sha256') &&
          !name.endsWith('.sha512') &&
          !name.endsWith('.sig') &&
          !name.endsWith('.asc') &&
          !name.endsWith('.blockmap') &&
          !name.endsWith('.zsync');
    }).toList();
    if (valid.isEmpty) return null;

    if (Platform.isAndroid) {
      final apks = valid.where((a) => (a['name'] as String).toLowerCase().endsWith('.apk')).toList();
      if (apks.isEmpty) return null;
      return apks.firstWhere(
        (a) {
          final n = (a['name'] as String).toLowerCase();
          return n.contains('arm64-v8a') || n.contains('arm64');
        },
        orElse: () => apks.firstWhere(
          (a) => (a['name'] as String).toLowerCase().contains('universal'),
          orElse: () => apks.first,
        ),
      );
    }

    if (Platform.isWindows) {
      final win = valid.where((a) {
        final n = (a['name'] as String).toLowerCase();
        return n.endsWith('.exe') || n.endsWith('.msi') || (n.contains('windows') && n.endsWith('.zip'));
      }).toList();
      if (win.isEmpty) return null;
      return win.firstWhere(
        (a) => (a['name'] as String).toLowerCase().endsWith('.exe'),
        orElse: () => win.first,
      );
    }

    if (Platform.isLinux) {
      final linux = valid.where((a) {
        final n = (a['name'] as String).toLowerCase();
        return n.endsWith('.appimage') ||
            n.endsWith('.deb') ||
            n.endsWith('.rpm') ||
            (n.contains('linux') && n.endsWith('.tar.gz'));
      }).toList();
      if (linux.isEmpty) return null;
      return linux.firstWhere(
        (a) => (a['name'] as String).toLowerCase().endsWith('.appimage'),
        orElse: () => linux.first,
      );
    }

    if (Platform.isMacOS) {
      final mac = valid.where((a) {
        final n = (a['name'] as String).toLowerCase();
        return n.endsWith('.dmg') || (n.contains('macos') && n.endsWith('.zip'));
      }).toList();
      if (mac.isEmpty) return null;
      return mac.firstWhere(
        (a) => (a['name'] as String).toLowerCase().endsWith('.dmg'),
        orElse: () => mac.first,
      );
    }

    return null;
  }

  /// Parses `vX.Y.Z+build` (or `X.Y.Z`) and compares major -> minor -> patch -> buildNumber.
  static int compareVersions(String remoteRaw, String currentRaw) {
    ({List<int> core, int? build}) parse(String raw) {
      var s = raw.trim();
      final match = RegExp(r'(\d+(?:\.\d+)+(?:\+\d+)?)').firstMatch(s);
      if (match != null) {
        s = match.group(1)!;
      } else {
        s = s.replaceFirst(RegExp(r'^v', caseSensitive: false), '');
      }
      final plusIdx = s.indexOf('+');
      final coreStr = plusIdx >= 0 ? s.substring(0, plusIdx) : s;
      final buildStr = plusIdx >= 0 ? s.substring(plusIdx + 1) : null;
      final core = coreStr
          .split('.')
          .map((p) => int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
          .toList();
      final build = buildStr != null ? int.tryParse(buildStr.replaceAll(RegExp(r'[^0-9]'), '')) : null;
      return (core: core, build: build);
    }

    final r = parse(remoteRaw);
    final c = parse(currentRaw);
    final len = r.core.length > c.core.length ? r.core.length : c.core.length;
    for (var i = 0; i < len; i++) {
      final rv = i < r.core.length ? r.core[i] : 0;
      final cv = i < c.core.length ? c.core[i] : 0;
      if (rv != cv) return rv.compareTo(cv);
    }
    if (r.build != null && c.build != null && r.build != c.build) {
      return r.build!.compareTo(c.build!);
    }
    return 0;
  }

  static bool isRemoteNewer(String remote, String current) => compareVersions(remote, current) > 0;

  /// Downloads [apkUrl] to `<cacheDir>/updates/cracker-latest.apk` while
  /// emitting live [AppDownloadProgress] updates.
  Future<File> downloadApk(
    String apkUrl, {
    int? expectedSizeBytes,
    required void Function(AppDownloadProgress progress) onProgress,
  }) async {
    final cacheDir = await getTemporaryDirectory();
    final updatesDir = Directory(p.join(cacheDir.path, 'updates'));
    if (!await updatesDir.exists()) {
      await updatesDir.create(recursive: true);
    }
    final targetFile = File(p.join(updatesDir.path, 'cracker-latest.apk'));
    final partFile = File('${targetFile.path}.part');
    if (await partFile.exists()) await partFile.delete();

    final client = http.Client();
    IOSink? sink;
    try {
      final req = http.Request('GET', Uri.parse(apkUrl));
      req.headers['User-Agent'] = 'Cracker-Updater';
      final resp = await client.send(req).timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('APK download failed (HTTP ${resp.statusCode})');
      }

      final totalBytes = (resp.contentLength ?? 0) > 0 ? resp.contentLength! : (expectedSizeBytes ?? 0);
      sink = partFile.openWrite();
      var received = 0;
      final sw = Stopwatch()..start();
      var lastEmitMs = 0;

      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        final elapsedMs = sw.elapsedMilliseconds;
        if (elapsedMs - lastEmitMs >= 80 || (totalBytes > 0 && received >= totalBytes)) {
          lastEmitMs = elapsedMs;
          final secs = elapsedMs / 1000.0;
          final bps = secs > 0.05 ? received / secs : 0.0;
          onProgress(AppDownloadProgress(
            bytesReceived: received,
            totalBytes: totalBytes,
            bytesPerSecond: bps,
          ));
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (await targetFile.exists()) await targetFile.delete();
      return await partFile.rename(targetFile.path);
    } catch (e) {
      await sink?.close();
      if (await partFile.exists()) {
        await partFile.delete();
      }
      rethrow;
    } finally {
      client.close();
    }
  }
}
