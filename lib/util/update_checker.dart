import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'package:fladder/services/app_updater.dart';

class ReleaseInfo {
  final String version;
  final String changelog;
  final String url;
  final bool isNewerThanCurrent;
  final Map<String, String> downloads;
  final String? matchedAssetName;
  final int? matchedAssetSizeBytes;

  ReleaseInfo({
    required this.version,
    required this.changelog,
    required this.url,
    required this.isNewerThanCurrent,
    required this.downloads,
    this.matchedAssetName,
    this.matchedAssetSizeBytes,
  });

  String? downloadUrlFor(String platform) => downloads[platform];

  Map<String, String> get preferredDownloads => downloads;

  Map<String, String> get otherDownloads => const {};
}

extension DownloadLabelFormatter on String {
  String prettifyKey() {
    final parts = split('_');
    if (parts.isEmpty) return this;

    final base = parts.first.capitalize();
    if (parts.length == 1) return base;

    final variant = parts.sublist(1).join(' ').capitalize();
    return '$base ($variant)';
  }

  String capitalize() => isEmpty ? this : '${this[0].toUpperCase()}${substring(1)}';
}

class UpdateChecker {
  final String owner = 'media-servers';
  final String repo = 'cracker';

  Future<List<ReleaseInfo>> fetchRecentReleases({int count = 10}) async {
    final info = await PackageInfo.fromPlatform();
    final currentVersion = info.version.trim();
    final currentBuild = info.buildNumber.trim();
    final installedFull = currentBuild.isNotEmpty ? '$currentVersion+$currentBuild' : currentVersion;

    final latestUrl = Uri.parse('https://api.github.com/repos/$owner/$repo/releases/latest');
    final response = await http.get(
      latestUrl,
      headers: const {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'Cracker-Updater',
      },
    ).timeout(const Duration(seconds: 15));

    if (response.statusCode != 200) {
      debugPrint('[UpdateChecker] Failed to fetch $latestUrl: HTTP ${response.statusCode}');
      throw HttpException('GitHub API returned HTTP ${response.statusCode}');
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final rawTag = (json['tag_name'] as String? ?? '').trim();
    final tag = rawTag.replaceFirst(RegExp(r'^v', caseSensitive: false), '').split('+').first.trim();
    if (tag.isEmpty) {
      throw const FormatException('Latest GitHub release is missing tag_name');
    }

    final cmp = AppUpdaterService.compareVersions(rawTag, installedFull);
    final isNewer = cmp > 0;
    debugPrint('[UpdateChecker] installed=$installedFull remoteTag=$rawTag cmp=$cmp isNewer=$isNewer');

    final rawBody = (json['body'] as String? ?? '').trim();
    final changelog = AppUpdaterService.parseChangelogOnly(rawBody);
    final htmlUrl = (json['html_url'] as String? ?? '').isNotEmpty
        ? json['html_url'] as String
        : 'https://github.com/$owner/$repo/releases/latest';
    final assets = (json['assets'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final matchedAsset = AppUpdaterService.selectPlatformAsset(assets);

    final Map<String, String> downloads = {};
    final matchedUrl = matchedAsset?['browser_download_url'] as String?;
    if (matchedUrl != null && matchedUrl.isNotEmpty) {
      downloads[Platform.operatingSystem] = matchedUrl;
    }

    return [
      ReleaseInfo(
        version: tag,
        changelog: changelog.isNotEmpty ? changelog : 'Cracker release $rawTag',
        url: htmlUrl,
        isNewerThanCurrent: isNewer,
        downloads: downloads,
        matchedAssetName: matchedAsset?['name'] as String?,
        matchedAssetSizeBytes: (matchedAsset?['size'] as num?)?.toInt(),
      ),
    ];
  }

  Future<bool> isUpToDate() async {
    final releases = await fetchRecentReleases(count: 1);
    if (releases.isEmpty) {
      throw const FormatException('No release information returned by GitHub');
    }
    return !releases.first.isNewerThanCurrent;
  }
}
