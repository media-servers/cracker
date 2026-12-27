import 'package:material_ui/material_ui.dart';

import 'package:auto_route/auto_route.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/providers/admin/admin_provider.dart';
import 'package:fladder/routes/auto_router.gr.dart';

@RoutePage()
class AdminDashboardPage extends ConsumerStatefulWidget {
  const AdminDashboardPage({super.key});

  @override
  ConsumerState<AdminDashboardPage> createState() => _AdminDashboardPageState();
}

class _AdminDashboardPageState extends ConsumerState<AdminDashboardPage> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(adminProvider.notifier).refreshOverview());
  }

  Future<void> _confirmAction({
    required String title,
    required String message,
    required String confirmLabel,
    required Future<bool> Function() onConfirm,
    bool destructive = false,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(ctx).colorScheme.error,
                    foregroundColor: Theme.of(ctx).colorScheme.onError,
                  )
                : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ok = await onConfirm();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? '$title requested.' : '$title failed.')),
    );
  }

  Future<void> _showSendMessageDialog(SessionInfoDto session) async {
    final headerCtrl = TextEditingController(text: 'Cracker Admin');
    final textCtrl = TextEditingController();
    final send = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Message ${session.userName ?? session.deviceName ?? 'Session'}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: headerCtrl,
              decoration: const InputDecoration(labelText: 'Header'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: textCtrl,
              decoration: const InputDecoration(labelText: 'Message'),
              maxLines: 3,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Send')),
        ],
      ),
    );
    if (send == true && textCtrl.text.trim().isNotEmpty && session.id != null) {
      final ok = await ref.read(adminProvider.notifier).sendSessionMessage(
            session.id!,
            header: headerCtrl.text,
            text: textCtrl.text,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ok ? 'Message sent.' : 'Failed to send message.')),
        );
      }
    }
    headerCtrl.dispose();
    textCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(adminProvider);
    final notifier = ref.read(adminProvider.notifier);
    final theme = Theme.of(context);
    final info = state.systemInfo;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Admin Dashboard'),
        actions: [
          IconButton(
            tooltip: 'Open full Control Panel',
            icon: const Icon(IconsaxPlusLinear.chart_3),
            onPressed: () => const ControlPanelSelectionRoute().navigate(context),
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(IconsaxPlusLinear.refresh),
            onPressed: notifier.refreshOverview,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: notifier.refreshOverview,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (state.loading) const LinearProgressIndicator(),
            if (state.error != null) ...[
              Card(
                color: theme.colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(state.error!, style: TextStyle(color: theme.colorScheme.onErrorContainer)),
                ),
              ),
              const SizedBox(height: 12),
            ],
            // Server Info Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Server Info', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 12),
                    _InfoRow('Server Name', info?.serverName ?? '--'),
                    _InfoRow('Version', info?.version ?? '--'),
                    _InfoRow('Operating System', info?.operatingSystemDisplayName ?? info?.operatingSystem ?? '--'),
                    _InfoRow('Server ID', info?.id ?? '--'),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // Quick Actions Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Quick Actions', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          icon: const Icon(IconsaxPlusLinear.refresh_2),
                          label: const Text('Scan All Libraries'),
                          onPressed: () => _confirmAction(
                            title: 'Scan All Libraries',
                            message: 'Start a full refresh across all Jellyfin libraries?',
                            confirmLabel: 'Scan',
                            onConfirm: notifier.scanAllLibraries,
                          ),
                        ),
                        FilledButton.tonalIcon(
                          icon: const Icon(IconsaxPlusLinear.refresh_circle),
                          label: const Text('Restart Server'),
                          onPressed: () => _confirmAction(
                            title: 'Restart Server',
                            message: 'Restart the Jellyfin server? Active streams will be interrupted.',
                            confirmLabel: 'Restart',
                            destructive: true,
                            onConfirm: notifier.restartServer,
                          ),
                        ),
                        OutlinedButton.icon(
                          icon: Icon(IconsaxPlusLinear.close_circle, color: theme.colorScheme.error),
                          label: Text('Shutdown', style: TextStyle(color: theme.colorScheme.error)),
                          onPressed: () => _confirmAction(
                            title: 'Shutdown Server',
                            message: 'Shut down the Jellyfin server completely?',
                            confirmLabel: 'Shutdown',
                            destructive: true,
                            onConfirm: notifier.shutdownServer,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // Active Sessions Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Active Sessions (${state.sessions.length})', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (state.sessions.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('No active sessions.'),
                      )
                    else
                      ...state.sessions.map((session) {
                        final nowPlaying = session.nowPlayingItem;
                        final playMethod = session.playState?.playMethod;
                        final isTranscode = session.transcodingInfo != null || playMethod == PlayMethod.transcode;
                        final statusLabel = nowPlaying == null
                            ? 'Idle'
                            : (isTranscode ? 'Transcode' : 'Direct Play');
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            nowPlaying != null ? IconsaxPlusBold.play_circle : IconsaxPlusLinear.monitor,
                          ),
                          title: Text('${session.userName ?? 'Unknown'} • ${session.$Client ?? session.deviceName ?? ''}'),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(session.deviceName ?? 'Unknown device'),
                              if (nowPlaying != null) Text('Playing: ${nowPlaying.name ?? ''}'),
                              const SizedBox(height: 4),
                              Chip(
                                visualDensity: VisualDensity.compact,
                                label: Text(statusLabel),
                              ),
                            ],
                          ),
                          trailing: Wrap(
                            spacing: 4,
                            children: [
                              IconButton(
                                tooltip: 'Send Message',
                                icon: const Icon(IconsaxPlusLinear.message),
                                onPressed: () => _showSendMessageDialog(session),
                              ),
                              if (nowPlaying != null && session.id != null)
                                IconButton(
                                  tooltip: 'Stop Playback',
                                  icon: Icon(IconsaxPlusLinear.stop_circle, color: theme.colorScheme.error),
                                  onPressed: () => _confirmAction(
                                    title: 'Stop Stream',
                                    message: 'Stop playback for ${session.userName ?? 'this session'}?',
                                    confirmLabel: 'Stop',
                                    destructive: true,
                                    onConfirm: () => notifier.stopSession(session.id!),
                                  ),
                                ),
                            ],
                          ),
                        );
                      }),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // Scheduled Tasks Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Scheduled Tasks (${state.tasks.length})', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (state.tasks.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('No scheduled tasks reported.'),
                      )
                    else
                      ...state.tasks.map((task) {
                        final isRunning = task.state == TaskState.running;
                        final progress = task.currentProgressPercentage;
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(task.name ?? 'Unnamed task'),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(task.category ?? task.state?.value ?? ''),
                              if (isRunning) ...[
                                const SizedBox(height: 4),
                                LinearProgressIndicator(
                                  value: progress != null ? (progress / 100.0).clamp(0.0, 1.0) : null,
                                ),
                              ],
                            ],
                          ),
                          trailing: task.id == null
                              ? null
                              : (isRunning
                                  ? FilledButton.tonalIcon(
                                      icon: const Icon(IconsaxPlusLinear.stop),
                                      label: const Text('Stop'),
                                      onPressed: () => notifier.stopTask(task.id!),
                                    )
                                  : OutlinedButton.icon(
                                      icon: const Icon(IconsaxPlusLinear.play),
                                      label: const Text('Run Now'),
                                      onPressed: () => notifier.runTask(task.id!),
                                    )),
                        );
                      }),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          Expanded(
            child: SelectableText(value, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500)),
          ),
        ],
      ),
    );
  }
}
