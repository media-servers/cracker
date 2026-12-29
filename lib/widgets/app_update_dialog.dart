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

Future<void> showAppUpdateDialog(
  BuildContext context, {
  AppUpdateRelease? initialRelease,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AppUpdateDialog(initialRelease: initialRelease),
  );
}

class AppUpdateDialog extends StatefulWidget {
  const AppUpdateDialog({super.key, this.initialRelease});

  final AppUpdateRelease? initialRelease;

  @override
  State<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<AppUpdateDialog> with WidgetsBindingObserver {
  final _updater = AppUpdaterService.instance;

  _UpdatePhase _phase = _UpdatePhase.checking;
  AppUpdateRelease? _release;
  AppDownloadProgress _progress = const AppDownloadProgress(bytesReceived: 0, totalBytes: 0, bytesPerSecond: 0);
  String? _errorMessage;
  bool _waitingForInstallPermission = false;
  StreamSubscription<({bool success, String? message})>? _installSub;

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

    if (widget.initialRelease != null) {
      _release = widget.initialRelease;
      _phase = widget.initialRelease!.isNewer ? _UpdatePhase.available : _UpdatePhase.upToDate;
    } else {
      _check();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _waitingForInstallPermission) {
      _resumeAfterPermissionCheck();
    }
  }

  @override
  void dispose() {
    _installSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _resumeAfterPermissionCheck() async {
    final granted = await _updater.canRequestPackageInstalls();
    if (!mounted || !granted) return;
    _waitingForInstallPermission = false;
    await _startDownloadAndInstall();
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
        setState(() => _phase = _UpdatePhase.upToDate);
        return;
      }
      setState(() {
        _release = release;
        _phase = release.isNewer ? _UpdatePhase.available : _UpdatePhase.upToDate;
      });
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
    await _startDownloadAndInstall();
  }

  Future<void> _startDownloadAndInstall() async {
    final apkUrl = _release?.apkUrl;
    if (apkUrl == null || apkUrl.isEmpty) {
      setState(() {
        _errorMessage = 'No Android APK asset found in release ${_release?.tagName ?? ''}.';
        _phase = _UpdatePhase.error;
      });
      return;
    }

    setState(() {
      _phase = _UpdatePhase.downloading;
      _progress = AppDownloadProgress(
        bytesReceived: 0,
        totalBytes: _release?.apkSizeBytes ?? 0,
        bytesPerSecond: 0,
      );
      _errorMessage = null;
    });

    try {
      final file = await _updater.downloadApk(
        apkUrl,
        expectedSizeBytes: _release?.apkSizeBytes,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      setState(() => _phase = _UpdatePhase.installing);
      await _updater.installApk(file.path);
    } catch (e) {
      await _updater.cleanupStaleApks();
      if (!mounted) return;
      setState(() {
        _errorMessage = '$e';
        _phase = _UpdatePhase.error;
      });
    }
  }

  String _formatMb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    switch (_phase) {
      case _UpdatePhase.checking:
        return Column(
          key: const ValueKey('checking'),
          mainAxisSize: MainAxisSize.min,
          children: [
            const ExpressiveMorphingLoader(size: 56),
            const SizedBox(height: 18),
            Text('Checking for updates...', style: theme.textTheme.titleMedium),
          ],
        );

      case _UpdatePhase.upToDate:
        return Column(
          key: const ValueKey('upToDate'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_rounded, size: 48, color: cs.primary),
            const SizedBox(height: 12),
            Text('You’re up to date', style: theme.textTheme.titleMedium),
            if (_release != null) ...[
              const SizedBox(height: 4),
              Text('Latest release: v${_release!.version}', style: theme.textTheme.bodySmall),
            ],
            const SizedBox(height: 18),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        );

      case _UpdatePhase.available:
        final rel = _release!;
        return Column(
          key: const ValueKey('available'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: cs.primaryContainer, shape: BoxShape.circle),
                  child: Icon(Icons.system_update_rounded, color: cs.onPrimaryContainer, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text('Update available', style: theme.textTheme.titleLarge),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    'v${rel.currentVersion} → v${rel.version}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: cs.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            if (rel.changelog.isNotEmpty) ...[
              const SizedBox(height: 14),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: SingleChildScrollView(
                    child: MarkdownWidget(data: rel.changelog, shrinkWrap: true),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Later'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _onUpdateNow,
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: Text(
                    rel.apkSizeBytes != null && rel.apkSizeBytes! > 0
                        ? 'Update now · ${_formatMb(rel.apkSizeBytes!)} MB'
                        : 'Update now',
                  ),
                ),
              ],
            ),
          ],
        );

      case _UpdatePhase.permissionNeeded:
        return Column(
          key: const ValueKey('permission'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: cs.secondaryContainer, shape: BoxShape.circle),
                  child: Icon(Icons.security_update_good_rounded, color: cs.onSecondaryContainer),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text('Allow app installs', style: theme.textTheme.titleMedium),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'Grant Cracker permission to install updates silently in the background.',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () {
                    _waitingForInstallPermission = false;
                    Navigator.of(context).pop();
                  },
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => _updater.openInstallUnknownAppsSettings(),
                  child: const Text('Allow installs'),
                ),
              ],
            ),
          ],
        );

      case _UpdatePhase.downloading:
        final pct = (_progress.fraction * 100).round();
        final recv = _formatMb(_progress.bytesReceived);
        final tot = _progress.totalBytes > 0 ? _formatMb(_progress.totalBytes) : '?';
        final readout = '$recv / $tot MB · $pct%';

        return Column(
          key: const ValueKey('downloading'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Downloading v${_release?.version ?? ''}', style: theme.textTheme.titleMedium),
            const SizedBox(height: 16),
            ExpressiveWavyLinearProgress(value: _progress.fraction),
            const SizedBox(height: 12),
            Text(
              readout,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        );

      case _UpdatePhase.installing:
        return Column(
          key: const ValueKey('installing'),
          mainAxisSize: MainAxisSize.min,
          children: [
            const ExpressiveMorphingLoader(size: 56),
            const SizedBox(height: 16),
            Text('Installing update...', style: theme.textTheme.titleMedium),
          ],
        );

      case _UpdatePhase.error:
        return Column(
          key: const ValueKey('error'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.error_outline_rounded, color: cs.error, size: 28),
                const SizedBox(width: 10),
                Expanded(child: Text('Update failed', style: theme.textTheme.titleMedium)),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              _errorMessage ?? 'Unknown update error.',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                if (_release?.htmlUrl != null)
                  TextButton(
                    onPressed: () => launchUrl(context, _release!.htmlUrl),
                    child: const Text('Open GitHub'),
                  ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Close'),
                ),
                FilledButton(
                  onPressed: _release?.apkUrl != null ? _onUpdateNow : _check,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ],
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 260),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, anim) => FadeTransition(
            opacity: anim,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.94, end: 1.0).animate(anim),
              child: child,
            ),
          ),
          child: _buildBody(context),
        ),
      ),
    );
  }
}
