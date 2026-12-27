import 'package:material_ui/material_ui.dart';

import 'package:auto_route/auto_route.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/providers/admin/admin_provider.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/screens/admin/admin_forbidden_page.dart';
import 'package:fladder/screens/shared/media/external_urls.dart';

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
    Future.microtask(() {
      if (ref.read(userProvider)?.policy?.isAdministrator == true) {
        ref.read(adminProvider.notifier).refreshSettings();
      }
    });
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

  Future<void> _openInBrowser(BuildContext context, String hashPath) async {
    final baseUrl = (ref.read(serverUrlProvider) ?? '').replaceAll(RegExp(r'/+$'), '');
    if (baseUrl.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No server URL configured.')),
      );
      return;
    }
    await launchUrl(context, '$baseUrl/web/#$hashPath');
  }

  Future<void> _confirmDeletePlugin(BuildContext context, PluginInfo plugin) async {
    final id = plugin.id;
    if (id == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Uninstall Plugin'),
        content: Text('Remove "${plugin.name ?? id}" from the Jellyfin server?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Uninstall'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final ok = await ref.read(adminProvider.notifier).deletePlugin(id);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? 'Plugin removed.' : 'Failed to remove plugin.')),
    );
  }

  Future<void> _viewLogFile(BuildContext context, String name) async {
    final content = await ref.read(adminProvider.notifier).fetchLogFile(name);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(name),
        content: SizedBox(
          width: double.maxFinite,
          height: 400,
          child: SingleChildScrollView(
            child: SelectableText(
              content?.isNotEmpty == true ? content! : 'Unable to load log file.',
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = ref.watch(userProvider.select((u) => u?.policy?.isAdministrator ?? false));
    if (!isAdmin) {
      return const AdminForbiddenPage();
    }

    final state = ref.watch(adminProvider);
    final notifier = ref.read(adminProvider.notifier);
    final theme = Theme.of(context);
    _syncControllers(state.serverConfiguration);

    const webSections = <(String, String, String, IconData)>[
      ('General Settings', 'Server name, cache, paths & defaults', '/dashboard/settings', IconsaxPlusLinear.setting_2),
      ('Transcoding & Playback', 'Hardware acceleration, FFmpeg & codecs', '/dashboard/playback/transcoding', IconsaxPlusLinear.video_square),
      ('Networking', 'Ports, HTTPS, remote access & proxies', '/dashboard/networking', IconsaxPlusLinear.global),
      ('Branding', 'Login disclaimer & custom CSS', '/dashboard/branding', IconsaxPlusLinear.brush_1),
      ('API Keys', 'Manage external app tokens', '/dashboard/keys', IconsaxPlusLinear.key),
      ('Plugins Catalog', 'Browse and install Jellyfin plugins', '/dashboard/plugins/add', IconsaxPlusLinear.add_circle),
      ('Plugin Repositories', 'Add or edit plugin repo URLs', '/dashboard/plugins/repositories', IconsaxPlusLinear.folder_connection),
      ('Scheduled Tasks', 'Edit triggers & task schedules', '/dashboard/tasks', IconsaxPlusLinear.timer_1),
      ('Logs', 'Full server log archive', '/dashboard/logs', IconsaxPlusLinear.document_text),
    ];

    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Jellyfin Settings & Plugins'),
          actions: [
            IconButton(
              tooltip: 'Open Web Dashboard',
              icon: const Icon(IconsaxPlusLinear.export_1),
              onPressed: () => _openInBrowser(context, '/dashboard'),
            ),
            IconButton(
              tooltip: 'Refresh',
              icon: const Icon(IconsaxPlusLinear.refresh),
              onPressed: () {
                _initializedFromConfig = false;
                notifier.refreshSettings();
              },
            ),
          ],
          bottom: const TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(icon: Icon(IconsaxPlusLinear.cpu_setting), text: 'Plugins'),
              Tab(icon: Icon(IconsaxPlusLinear.setting_2), text: 'Server Config'),
              Tab(icon: Icon(IconsaxPlusLinear.folder_2), text: 'Libraries'),
              Tab(icon: Icon(IconsaxPlusLinear.activity), text: 'Devices & Logs'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            // TAB 1: Plugins & Repositories
            RefreshIndicator(
              onRefresh: notifier.refreshSettings,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (state.loading) const LinearProgressIndicator(),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Installed Plugins (${state.plugins.length})',
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      FilledButton.tonalIcon(
                        icon: const Icon(IconsaxPlusLinear.add_circle, size: 18),
                        label: const Text('Catalog'),
                        onPressed: () => _openInBrowser(context, '/dashboard/plugins/add'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Plugin configuration pages are HTML — tap Configure to open them in your browser.',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                  if (state.plugins.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(20),
                        child: Text('No plugins reported by the server.'),
                      ),
                    )
                  else
                    ...state.plugins.map((plugin) {
                      final id = plugin.id;
                      final version = plugin.version;
                      final isDisabled = plugin.status == PluginStatus.disabled;
                      final configPath = id != null ? '/dashboard/plugins/$id' : '/dashboard/plugins';
                      return Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Padding(
                                    padding: EdgeInsets.only(top: 2, right: 12),
                                    child: Icon(IconsaxPlusLinear.cpu_setting),
                                  ),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${plugin.name ?? 'Plugin'}${version != null ? '  v$version' : ''}',
                                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                                        ),
                                        if (plugin.description?.isNotEmpty == true) ...[
                                          const SizedBox(height: 4),
                                          Text(
                                            plugin.description!,
                                            maxLines: 3,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall?.copyWith(
                                              color: theme.colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (plugin.status?.value != null)
                                    Chip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text(plugin.status!.value!),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  FilledButton.tonalIcon(
                                    icon: const Icon(IconsaxPlusLinear.export_1, size: 18),
                                    label: const Text('Configure'),
                                    onPressed: () => _openInBrowser(context, configPath),
                                  ),
                                  if (id != null && version != null)
                                    OutlinedButton.icon(
                                      icon: Icon(
                                        isDisabled ? IconsaxPlusLinear.play_circle : IconsaxPlusLinear.pause_circle,
                                        size: 18,
                                      ),
                                      label: Text(isDisabled ? 'Enable' : 'Disable'),
                                      onPressed: () async {
                                        final ok = isDisabled
                                            ? await notifier.enablePlugin(id, version)
                                            : await notifier.disablePlugin(id, version);
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                ok
                                                    ? '${isDisabled ? 'Enabled' : 'Disabled'} ${plugin.name ?? 'plugin'}.'
                                                    : 'Plugin update failed.',
                                              ),
                                            ),
                                          );
                                        }
                                      },
                                    ),
                                  if (plugin.canUninstall == true)
                                    IconButton(
                                      tooltip: 'Uninstall Plugin',
                                      icon: Icon(IconsaxPlusLinear.trash, color: theme.colorScheme.error),
                                      onPressed: () => _confirmDeletePlugin(context, plugin),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                  if (state.repositories.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Plugin Repositories (${state.repositories.length})',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        TextButton.icon(
                          icon: const Icon(IconsaxPlusLinear.export_1, size: 16),
                          label: const Text('Manage'),
                          onPressed: () => _openInBrowser(context, '/dashboard/plugins/repositories'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    ...state.repositories.map(
                      (repo) => Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          leading: const Icon(IconsaxPlusLinear.folder_connection),
                          title: Text(repo.name ?? 'Repository'),
                          subtitle: Text(repo.url ?? ''),
                          trailing: Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(repo.enabled == false ? 'Disabled' : 'Enabled'),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),

            // TAB 2: Server Configuration + All Jellyfin Settings (Browser)
            RefreshIndicator(
              onRefresh: () async {
                _initializedFromConfig = false;
                await notifier.refreshSettings();
              },
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (state.loading) const LinearProgressIndicator(),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Core Server Configuration', style: theme.textTheme.titleMedium),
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
                  const SizedBox(height: 16),
                  Text('All Jellyfin Dashboard Settings (Browser)', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'Opens Jellyfin’s native HTML settings pages in your browser (admin role required).',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 8),
                  ...webSections.map(
                    (entry) => Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: Icon(entry.$4),
                        title: Text(entry.$1),
                        subtitle: Text(entry.$2),
                        trailing: const Icon(IconsaxPlusLinear.export_1),
                        onTap: () => _openInBrowser(context, entry.$3),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // TAB 3: Libraries / Virtual Folders
            RefreshIndicator(
              onRefresh: notifier.refreshSettings,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (state.loading) const LinearProgressIndicator(),
                  Row(
                    children: [
                      Expanded(
                        child: Text('Libraries (${state.virtualFolders.length})', style: theme.textTheme.titleMedium),
                      ),
                      FilledButton.tonalIcon(
                        icon: const Icon(IconsaxPlusLinear.refresh_2, size: 18),
                        label: const Text('Scan All'),
                        onPressed: () async {
                          final ok = await notifier.scanAllLibraries();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(ok ? 'Scanning all libraries...' : 'Scan failed.')),
                            );
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (state.virtualFolders.isEmpty)
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(20),
                        child: Text('No virtual folders reported.'),
                      ),
                    )
                  else
                    ...state.virtualFolders.map((folder) {
                      final paths = folder.locations?.join(', ') ?? '';
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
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
                        ),
                      );
                    }),
                ],
              ),
            ),

            // TAB 4: Devices & Logs
            RefreshIndicator(
              onRefresh: notifier.refreshSettings,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (state.loading) const LinearProgressIndicator(),
                  if (state.devices.isNotEmpty) ...[
                    Text('Connected Devices (${state.devices.length})', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    ...state.devices.take(25).map(
                      (d) => Card(
                        margin: const EdgeInsets.only(bottom: 6),
                        child: ListTile(
                          leading: const Icon(IconsaxPlusLinear.monitor),
                          title: Text(d.name ?? d.appName ?? 'Device'),
                          subtitle: Text([
                            if (d.lastUserName?.isNotEmpty == true) d.lastUserName!,
                            if (d.appName?.isNotEmpty == true) d.appName!,
                            if (d.appVersion?.isNotEmpty == true) d.appVersion!,
                          ].join(' • ')),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (state.logFiles.isNotEmpty) ...[
                    Text('Server Log Files (${state.logFiles.length})', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    ...state.logFiles.take(15).map(
                      (logFile) => Card(
                        margin: const EdgeInsets.only(bottom: 6),
                        child: ListTile(
                          leading: const Icon(IconsaxPlusLinear.document_text),
                          title: Text(logFile.name ?? 'Log file'),
                          subtitle: logFile.dateModified != null ? Text(logFile.dateModified.toString()) : null,
                          trailing: const Icon(IconsaxPlusLinear.eye),
                          onTap: logFile.name == null ? null : () => _viewLogFile(context, logFile.name!),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  Text('Recent Activity & Errors', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  if (state.activityLog.isEmpty)
                    const Text('No recent activity entries.')
                  else
                    ...state.activityLog.map((entry) {
                      final isError = entry.severity == LogLevel.error || entry.severity == LogLevel.critical;
                      return Card(
                        margin: const EdgeInsets.only(bottom: 6),
                        child: ListTile(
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
                        ),
                      );
                    }),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
