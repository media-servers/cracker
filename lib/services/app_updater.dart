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
  static const String latestReleaseApi =
      'https://api.github.com/repos/media-servers/cracker/releases/latest';

  final _installResults = StreamController<({bool success, String? message})>.broadcast();
  Stream<({bool success, String? message})> get onInstallResult => _installResults.stream;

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
    final currentVersion = info.version;

    final response = await http.get(
      Uri.parse(latestReleaseApi),
      headers: const {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'Cracker-Updater',
      },
    ).timeout(timeout);

    if (response.statusCode != 200) {
      throw HttpException('GitHub API returned HTTP ${response.statusCode}');
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final rawTag = (json['tag_name'] as String? ?? '').trim();
    final remoteVersion = rawTag.replaceFirst(RegExp(r'^v', caseSensitive: false), '').split('+').first.trim();
    if (remoteVersion.isEmpty) return null;

    final assets = (json['assets'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>();
    final apkAsset = _selectApkAsset(assets);

    return AppUpdateRelease(
      version: remoteVersion,
      currentVersion: currentVersion,
      tagName: rawTag,
      changelog: (json['body'] as String? ?? '').trim(),
      htmlUrl: (json['html_url'] as String? ?? '').isNotEmpty
          ? json['html_url'] as String
          : 'https://github.com/media-servers/cracker/releases/latest',
      apkUrl: apkAsset?['browser_download_url'] as String?,
      apkName: apkAsset?['name'] as String?,
      apkSizeBytes: (apkAsset?['size'] as num?)?.toInt(),
      isNewer: isRemoteNewer(remoteVersion, currentVersion),
    );
  }

  Map<String, dynamic>? _selectApkAsset(List<Map<String, dynamic>> assets) {
    final apks = assets.where((a) {
      final name = (a['name'] as String? ?? '').toLowerCase();
      return name.endsWith('.apk');
    }).toList();
    if (apks.isEmpty) return null;

    for (final a in apks) {
      final name = (a['name'] as String? ?? '').toLowerCase();
      if (name.contains('arm64-v8a') || name.contains('arm64')) {
        return a;
      }
    }
    for (final a in apks) {
      final name = (a['name'] as String? ?? '').toLowerCase();
      if (name.contains('universal')) return a;
    }
    return apks.first;
  }

  static bool isRemoteNewer(String remote, String current) {
    final rParts = remote.split('.').map((s) => int.tryParse(s.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0).toList();
    final cParts = current.split('.').map((s) => int.tryParse(s.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0).toList();
    final len = rParts.length > cParts.length ? rParts.length : cParts.length;
    for (var i = 0; i < len; i++) {
      final r = i < rParts.length ? rParts[i] : 0;
      final c = i < cParts.length ? cParts[i] : 0;
      if (r != c) return r > c;
    }
    return false;
  }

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
