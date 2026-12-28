import 'package:material_ui/material_ui.dart';

import 'package:auto_route/auto_route.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/control_panel/control_plugins_provider.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/screens/control_panel/control_forbidden_page.dart';
import 'package:fladder/screens/settings/settings_scaffold.dart';
import 'package:fladder/screens/shared/media/external_urls.dart';

@RoutePage()
class ControlPluginsPage extends ConsumerStatefulWidget {
  const ControlPluginsPage({super.key});

  @override
  ConsumerState<ControlPluginsPage> createState() => _ControlPluginsPageState();
}

class _ControlPluginsPageState extends ConsumerState<ControlPluginsPage> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (ref.read(userProvider)?.policy?.isAdministrator == true) {
        ref.read(controlPluginsProvider.notifier).refresh();
      }
    });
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
    final ok = await ref.read(controlPluginsProvider.notifier).deletePlugin(id);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? 'Plugin removed.' : 'Failed to remove plugin.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = ref.watch(userProvider.select((u) => u?.policy?.isAdministrator ?? false));
    if (!isAdmin) {
      return const ControlForbiddenPage();
    }

    final state = ref.watch(controlPluginsProvider);
    final notifier = ref.read(controlPluginsProvider.notifier);
    final theme = Theme.of(context);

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

    return SettingsScaffold(
      label: 'Plugins & Web Settings',
      itemSpacing: 12,
      items: [
        if (state.loading) const LinearProgressIndicator(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Installed Plugins (${state.plugins.length})',
                  style: theme.textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(IconsaxPlusLinear.refresh),
                onPressed: notifier.refresh,
              ),
              FilledButton.tonalIcon(
                icon: const Icon(IconsaxPlusLinear.add_circle, size: 18),
                label: const Text('Catalog'),
                onPressed: () => _openInBrowser(context, '/dashboard/plugins/add'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            'Plugin configuration pages are HTML — tap Configure to open them in your browser.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        if (state.error != null)
          Card(
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                state.error!,
                style: TextStyle(color: theme.colorScheme.onErrorContainer),
              ),
            ),
          ),
        if (!state.loading && state.plugins.isEmpty)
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
              margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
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
                                plugin.name ?? 'Plugin',
                                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  if (version != null && version.isNotEmpty) 'v$version',
                                  plugin.status?.value ?? 'Active',
                                ].join(' • '),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: isDisabled ? theme.colorScheme.error : theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              if (plugin.description?.isNotEmpty == true) ...[
                                const SizedBox(height: 6),
                                Text(
                                  plugin.description!,
                                  style: theme.textTheme.bodySmall,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        FilledButton.tonalIcon(
                          icon: const Icon(IconsaxPlusLinear.export_1, size: 16),
                          label: const Text('Configure'),
                          onPressed: () => _openInBrowser(context, configPath),
                        ),
                        if (id != null)
                          OutlinedButton.icon(
                            icon: Icon(IconsaxPlusLinear.trash, size: 16, color: theme.colorScheme.error),
                            label: Text('Uninstall', style: TextStyle(color: theme.colorScheme.error)),
                            onPressed: () => _confirmDeletePlugin(context, plugin),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
        const Divider(height: 28),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text('Jellyfin Web Dashboard Shortcuts', style: theme.textTheme.titleMedium),
        ),
        ...webSections.map(
          (entry) => Card(
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: ListTile(
              leading: Icon(entry.$4),
              title: Text(entry.$1),
              subtitle: Text(entry.$2),
              trailing: const Icon(IconsaxPlusLinear.export_1, size: 18),
              onTap: () => _openInBrowser(context, entry.$3),
            ),
          ),
        ),
      ],
    );
  }
}
