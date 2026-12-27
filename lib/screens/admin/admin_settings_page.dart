import 'package:material_ui/material_ui.dart';

import 'package:auto_route/auto_route.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/providers/admin/admin_provider.dart';

@RoutePage()
class AdminSettingsPage extends ConsumerStatefulWidget {
  const AdminSettingsPage({super.key});

  @override
  ConsumerState<AdminSettingsPage> createState() => _AdminSettingsPageState();
}

class _AdminSettingsPageState extends ConsumerState<AdminSettingsPage> {
  final _serverNameCtrl = TextEditingController();
  final _metadataPathCtrl = TextEditingController();
  final _cachePathCtrl = TextEditingController();
  final _uiCultureCtrl = TextEditingController();
  bool _quickConnect = false;
  bool _initializedFromConfig = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(adminProvider.notifier).refreshSettings());
  }

  @override
  void dispose() {
    _serverNameCtrl.dispose();
    _metadataPathCtrl.dispose();
    _cachePathCtrl.dispose();
    _uiCultureCtrl.dispose();
    super.dispose();
  }

  void _syncControllers(ServerConfiguration? config) {
    if (config == null || _initializedFromConfig) return;
    _serverNameCtrl.text = config.serverName ?? '';
    _metadataPathCtrl.text = config.metadataPath ?? '';
    _cachePathCtrl.text = config.cachePath ?? '';
    _uiCultureCtrl.text = config.uICulture ?? '';
    _quickConnect = config.quickConnectAvailable ?? false;
    _initializedFromConfig = true;
  }

  Future<void> _saveConfiguration(ServerConfiguration base) async {
    setState(() => _saving = true);
    final updated = base.copyWith(
      serverName: _serverNameCtrl.text.trim(),
      metadataPath: _metadataPathCtrl.text.trim(),
      cachePath: _cachePathCtrl.text.trim(),
      uICulture: _uiCultureCtrl.text.trim(),
      quickConnectAvailable: _quickConnect,
    );
    final ok = await ref.read(adminProvider.notifier).updateServerConfiguration(updated);
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? 'Server configuration saved.' : 'Failed to save configuration.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(adminProvider);
    final notifier = ref.read(adminProvider.notifier);
    final theme = Theme.of(context);
    _syncControllers(state.serverConfiguration);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Libraries & Server Settings'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(IconsaxPlusLinear.refresh),
            onPressed: () {
              _initializedFromConfig = false;
              notifier.refreshSettings();
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          _initializedFromConfig = false;
          await notifier.refreshSettings();
        },
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (state.loading) const LinearProgressIndicator(),
            // Virtual Folders / Libraries
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Libraries (${state.virtualFolders.length})', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (state.virtualFolders.isEmpty)
                      const Text('No virtual folders reported.')
                    else
                      ...state.virtualFolders.map((folder) {
                        final paths = folder.locations?.join(', ') ?? '';
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(IconsaxPlusLinear.folder_2),
                          title: Text(folder.name ?? 'Unnamed Library'),
                          subtitle: Text([
                            if (folder.collectionType?.value != null) folder.collectionType!.value!,
                            if (paths.isNotEmpty) paths,
                          ].join(' • ')),
                          trailing: folder.itemId == null
                              ? null
                              : IconButton(
                                  tooltip: 'Refresh Library',
                                  icon: const Icon(IconsaxPlusLinear.refresh_2),
                                  onPressed: () async {
                                    final ok = await notifier.refreshLibrary(folder.itemId!);
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            ok
                                                ? 'Refreshing ${folder.name ?? 'library'}...'
                                                : 'Failed to refresh library.',
                                          ),
                                        ),
                                      );
                                    }
                                  },
                                ),
                        );
                      }),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // Server Configuration Editor
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Server Configuration', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _serverNameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Server Name',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _metadataPathCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Metadata Path',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _cachePathCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Cache Path',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _uiCultureCtrl,
                      decoration: const InputDecoration(
                        labelText: 'UI Culture (e.g. en-US)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Quick Connect Available'),
                      value: _quickConnect,
                      onChanged: (v) => setState(() => _quickConnect = v),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: (state.serverConfiguration == null || _saving)
                          ? null
                          : () => _saveConfiguration(state.serverConfiguration!),
                      icon: const Icon(IconsaxPlusLinear.save_2),
                      label: const Text('Save Configuration'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // Recent Activity Log
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Recent Activity & Errors', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (state.activityLog.isEmpty)
                      const Text('No recent activity entries.')
                    else
                      ...state.activityLog.map((entry) {
                        final isError = entry.severity == LogLevel.error || entry.severity == LogLevel.critical;
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            isError ? IconsaxPlusLinear.warning_2 : IconsaxPlusLinear.activity,
                            color: isError ? theme.colorScheme.error : theme.colorScheme.primary,
                          ),
                          title: Text(entry.name ?? entry.type ?? 'Event'),
                          subtitle: Text(entry.overview ?? entry.shortOverview ?? ''),
                          trailing: entry.severity?.value != null
                              ? Chip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(entry.severity!.value!),
                                )
                              : null,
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
