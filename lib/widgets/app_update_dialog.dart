import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:markdown_widget/widget/markdown.dart';

import 'package:fladder/screens/shared/media/external_urls.dart';
import 'package:fladder/services/app_updater.dart';
import 'package:fladder/widgets/update_progress_indicators.dart';

enum _UpdatePhase {
  checking,
  available,
  permissionNeeded,
  downloading,
  installing,
  upToDate,
  error,
}

/// Opens the full-screen Metrolist-style Material 3 Expressive [UpdateScreen].
Future<void> showAppUpdateDialog(
  BuildContext context, {
  AppUpdateRelease? initialRelease,
}) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => UpdateScreen(initialRelease: initialRelease),
    ),
  );
}

class UpdateScreen extends StatefulWidget {
  const UpdateScreen({super.key, this.initialRelease});

  final AppUpdateRelease? initialRelease;

  @override
  State<UpdateScreen> createState() => _UpdateScreenState();
}

class _UpdateScreenState extends State<UpdateScreen> with WidgetsBindingObserver {
  final _updater = AppUpdaterService.instance;

  _UpdatePhase _phase = _UpdatePhase.checking;
  AppUpdateRelease? _release;
  int _bytesRead = 0;
  int _totalBytes = 0;
  String? _errorMessage;
  bool _waitingForInstallPermission = false;
  StreamSubscription<({bool success, String? message})>? _installSub;
  StreamSubscription<Map<String, dynamic>>? _progressSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _installSub = _updater.onInstallResult.listen((res) {
      if (!mounted) return;
      if (res.success) {
        Navigator.of(context).pop();
      } else {
        setState(() {
          _errorMessage = res.message ?? 'Installation failed.';
          _phase = _UpdatePhase.error;
        });
      }
    });

    if (Platform.isAndroid) {
      _progressSub = _updater.nativeProgressStream.listen(_handleNativeProgress);
    }

    if (widget.initialRelease != null) {
      _release = widget.initialRelease;
      _phase = widget.initialRelease!.isNewer ? _UpdatePhase.available : _UpdatePhase.upToDate;
      unawaited(_syncInitialNativeState());
    } else {
      _check();
    }
  }

  Future<void> _syncInitialNativeState() async {
    if (!Platform.isAndroid) return;
    final stateMap = await _updater.getNativeDownloadState();
    if (!mounted || stateMap == null) return;
    _handleNativeProgress(stateMap);
  }

  void _handleNativeProgress(Map<String, dynamic> event) {
    if (!mounted) return;
    final nativeState = event['state'] as String? ?? 'idle';
    final read = (event['bytesRead'] as num?)?.toInt() ?? 0;
    final total = (event['totalBytes'] as num?)?.toInt() ?? (_release?.apkSizeBytes ?? 0);
    final err = event['error'] as String?;

    switch (nativeState) {
      case 'downloading':
        setState(() {
          _phase = _UpdatePhase.downloading;
          _bytesRead = read;
          _totalBytes = total;
          _errorMessage = null;
        });
        break;
      case 'installing':
        setState(() {
          _phase = _UpdatePhase.installing;
          _bytesRead = read;
          _totalBytes = total;
        });
        break;
      case 'cancelled':
        setState(() {
          _phase = _release != null && _release!.isNewer ? _UpdatePhase.available : _UpdatePhase.upToDate;
          _bytesRead = 0;
        });
        break;
      case 'error':
        setState(() {
          _errorMessage = err ?? 'Download failed.';
          _phase = _UpdatePhase.error;
        });
        break;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_waitingForInstallPermission) {
        _resumeAfterPermissionCheck();
      } else {
        unawaited(_syncInitialNativeState());
      }
    }
  }

  @override
  void dispose() {
    _progressSub?.cancel();
    _installSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _resumeAfterPermissionCheck() async {
    final granted = await _updater.canRequestPackageInstalls();
    if (!mounted || !granted) return;
    _waitingForInstallPermission = false;
    await _startNativeDownload();
  }

  Future<void> _check() async {
    setState(() {
      _phase = _UpdatePhase.checking;
      _errorMessage = null;
    });
    try {
      final release = await _updater.checkForLatestUpdate(timeout: const Duration(seconds: 10));
      if (!mounted) return;
      if (release == null) {
        setState(() {
          _errorMessage = 'No release metadata returned from GitHub.';
          _phase = _UpdatePhase.error;
        });
        return;
      }
      setState(() {
        _release = release;
        _phase = release.isNewer ? _UpdatePhase.available : _UpdatePhase.upToDate;
      });
      await _syncInitialNativeState();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Could not check for updates: $e';
        _phase = _UpdatePhase.error;
      });
    }
  }

  Future<void> _onUpdateNow() async {
    if (!Platform.isAndroid) {
      final url = _release?.htmlUrl;
      if (url != null) launchUrl(context, url);
      return;
    }
    final canInstall = await _updater.canRequestPackageInstalls();
    if (!mounted) return;
    if (!canInstall) {
      setState(() {
        _waitingForInstallPermission = true;
        _phase = _UpdatePhase.permissionNeeded;
      });
      return;
    }
    await _startNativeDownload();
  }

  Future<void> _startNativeDownload() async {
    final rel = _release;
    final apkUrl = rel?.apkUrl;
    if (rel == null || apkUrl == null || apkUrl.isEmpty) {
      setState(() {
        _errorMessage = 'No Android APK asset found in release ${rel?.tagName ?? ''}.';
        _phase = _UpdatePhase.error;
      });
      return;
    }

    setState(() {
      _phase = _UpdatePhase.downloading;
      _bytesRead = 0;
      _totalBytes = rel.apkSizeBytes ?? 0;
      _errorMessage = null;
    });

    await _updater.startNativeDownload(
      url: apkUrl,
      version: rel.version,
      expectedBytes: rel.apkSizeBytes ?? 0,
    );
  }

  String _formatMb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  Widget _buildHeroSection(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final rel = _release;

    final heroTitle = switch (_phase) {
      _UpdatePhase.checking => 'Checking for updates...',
      _UpdatePhase.available => 'Update available',
      _UpdatePhase.permissionNeeded => 'Permission needed',
      _UpdatePhase.downloading => 'Downloading update...',
      _UpdatePhase.installing => 'Installing update...',
      _UpdatePhase.upToDate => 'You’re up to date',
      _UpdatePhase.error => 'Update failed',
    };

    final assetSubtitle = rel == null
        ? null
        : [
            if (rel.apkName != null && rel.apkName!.isNotEmpty) rel.apkName!,
            if (rel.apkSizeBytes != null && rel.apkSizeBytes! > 0) '${_formatMb(rel.apkSizeBytes!)} MB',
          ].join(' · ');

    return Column(
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: cs.primaryContainer,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Icon(
            Icons.system_update_rounded,
            size: 36,
            color: cs.onPrimaryContainer,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          heroTitle,
          style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
          textAlign: TextAlign.center,
        ),
        if (rel != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: cs.secondaryContainer,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              rel.isNewer ? 'v${rel.currentVersion} → v${rel.version}' : 'v${rel.version}',
              style: theme.textTheme.labelLarge?.copyWith(
                color: cs.onSecondaryContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (assetSubtitle != null && assetSubtitle.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              assetSubtitle,
              style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildActionArea(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    switch (_phase) {
      case _UpdatePhase.checking:
        return const Center(
          key: ValueKey('checking'),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: ExpressiveMorphingLoader(size: 56),
          ),
        );

      case _UpdatePhase.upToDate:
        return Column(
          key: const ValueKey('upToDate'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                shape: const StadiumBorder(),
              ),
              child: const Text('Done'),
            ),
          ],
        );

      case _UpdatePhase.available:
        return Column(
          key: const ValueKey('available'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton.icon(
              onPressed: _onUpdateNow,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(54),
                shape: const StadiumBorder(),
              ),
              icon: const Icon(Icons.download_rounded, size: 20),
              label: const Text('Update Now', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Later'),
            ),
          ],
        );

      case _UpdatePhase.permissionNeeded:
        return Card(
          key: const ValueKey('permission'),
          color: cs.secondaryContainer,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Allow Cracker to install updates',
                  style: theme.textTheme.titleMedium?.copyWith(color: cs.onSecondaryContainer),
                ),
                const SizedBox(height: 6),
                Text(
                  'Enable “Allow from this source” so Cracker can update seamlessly in the background.',
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.onSecondaryContainer),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: () => _updater.openInstallUnknownAppsSettings(),
                  style: FilledButton.styleFrom(shape: const StadiumBorder()),
                  child: const Text('Open Settings'),
                ),
              ],
            ),
          ),
        );

      case _UpdatePhase.downloading:
        final fraction = _totalBytes > 0 ? (_bytesRead / _totalBytes).clamp(0.0, 1.0) : 0.0;
        final pct = (fraction * 100).round();
        final recv = _formatMb(_bytesRead);
        final tot = _totalBytes > 0 ? _formatMb(_totalBytes) : '?';
        final readout = '$recv / $tot MB · $pct%';

        return Column(
          key: const ValueKey('downloading'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExpressiveWavyLinearProgress(value: fraction, height: 18),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  readout,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: cs.onSurfaceVariant,
                  ),
                ),
                TextButton(
                  onPressed: () => _updater.cancelNativeDownload(),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ],
        );

      case _UpdatePhase.installing:
        return Column(
          key: const ValueKey('installing'),
          children: [
            const ExpressiveMorphingLoader(size: 56),
            const SizedBox(height: 12),
            Text(
              'Installing update...',
              style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        );

      case _UpdatePhase.error:
        return Card(
          key: const ValueKey('error'),
          color: cs.errorContainer,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _errorMessage ?? 'Unknown update error.',
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.onErrorContainer),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (_release?.htmlUrl != null)
                      TextButton(
                        onPressed: () => launchUrl(context, _release!.htmlUrl),
                        child: const Text('Open GitHub'),
                      ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _release?.apkUrl != null ? _onUpdateNow : _check,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final changelog = _release?.changelog ?? '';
    final isInstalling = _phase == _UpdatePhase.installing;

    return PopScope(
      canPop: !isInstalling,
      child: Scaffold(
        backgroundColor: cs.surface,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          automaticallyImplyLeading: !isInstalling,
        ),
        body: SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeroSection(context),
                    const SizedBox(height: 24),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 260),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, anim) => FadeTransition(
                        opacity: anim,
                        child: ScaleTransition(
                          scale: Tween<double>(begin: 0.96, end: 1.0).animate(anim),
                          child: child,
                        ),
                      ),
                      child: _buildActionArea(context),
                    ),
                  ],
                ),
              ),
              if (changelog.isNotEmpty)
                Expanded(
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
                    ),
                    padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          "What's New",
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 10),
                        Expanded(
                          child: SingleChildScrollView(
                            child: MarkdownWidget(data: changelog, shrinkWrap: true),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
