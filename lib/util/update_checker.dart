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
    final currentVersion = info.version;

    final url = Uri.parse('https://api.github.com/repos/$owner/$repo/releases?per_page=$count');
    final response = await http.get(
      url,
      headers: const {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'Cracker',
      },
    ).timeout(const Duration(seconds: 15));

    if (response.statusCode != 200) {
      debugPrint('Failed to fetch releases from $owner/$repo: ${response.statusCode}');
      return [];
    }

    final List<dynamic> releases = jsonDecode(response.body);
    final semverRegex = RegExp(r'^\d+(\.\d+)+$');
    return releases
        .where((json) => json is Map<String, dynamic> && json['draft'] != true)
        .map((raw) {
          final json = raw as Map<String, dynamic>;
          final tag = (json['tag_name'] as String?)?.replaceFirst(RegExp(r'^v'), '').trim();
          if (tag == null || !semverRegex.hasMatch(tag)) return null;
          final rawBody = (json['body'] as String? ?? '').trim();
          final changelog = AppUpdaterService.parseChangelogOnly(rawBody);
          final htmlUrl = (json['html_url'] as String? ?? '').isNotEmpty
              ? json['html_url'] as String
              : 'https://github.com/$owner/$repo/releases/tag/v$tag';
          final assets = (json['assets'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
          final matchedAsset = AppUpdaterService.selectPlatformAsset(assets);

          final Map<String, String> downloads = {};
          final matchedUrl = matchedAsset?['browser_download_url'] as String?;
          if (matchedUrl != null && matchedUrl.isNotEmpty) {
            downloads[Platform.operatingSystem] = matchedUrl;
          }

          final isNewer = _compareVersions(tag, currentVersion) > 0;

          return ReleaseInfo(
            version: tag,
            changelog: changelog.isNotEmpty ? changelog : 'Cracker release v$tag',
            url: htmlUrl,
            isNewerThanCurrent: isNewer,
            downloads: downloads,
            matchedAssetName: matchedAsset?['name'] as String?,
            matchedAssetSizeBytes: (matchedAsset?['size'] as num?)?.toInt(),
          );
        })
        .nonNulls
        .toList();
  }

  Future<bool> isUpToDate() async {
    final releases = await fetchRecentReleases(count: 1);
    if (releases.isEmpty) return true;
    return !releases.first.isNewerThanCurrent;
  }

  static int _compareVersions(String a, String b) {
    final aParts = a.split('.').map(int.tryParse).toList();
    final bParts = b.split('.').map(int.tryParse).toList();

    for (var i = 0; i < aParts.length || i < bParts.length; i++) {
      final aVal = i < aParts.length ? (aParts[i] ?? 0) : 0;
      final bVal = i < bParts.length ? (bParts[i] ?? 0) : 0;
      if (aVal != bVal) return aVal.compareTo(bVal);
    }
    return 0;
  }
}
