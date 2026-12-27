import 'package:material_ui/material_ui.dart';

import 'package:auto_route/auto_route.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/providers/admin/admin_provider.dart';

@RoutePage()
class AdminUsersPage extends ConsumerStatefulWidget {
  const AdminUsersPage({super.key});

  @override
  ConsumerState<AdminUsersPage> createState() => _AdminUsersPageState();
}

class _AdminUsersPageState extends ConsumerState<AdminUsersPage> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(adminProvider.notifier).refreshUsers());
  }

  Future<void> _showCreateUserDialog() async {
    final nameCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final create = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create User'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Username')),
            const SizedBox(height: 12),
            TextField(
              controller: passCtrl,
              decoration: const InputDecoration(labelText: 'Password (optional)'),
              obscureText: true,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create')),
        ],
      ),
    );
    if (create == true && nameCtrl.text.trim().isNotEmpty) {
      final ok = await ref.read(adminProvider.notifier).createUser(
            name: nameCtrl.text.trim(),
            password: passCtrl.text,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ok ? 'User created.' : 'Failed to create user.')),
        );
      }
    }
    nameCtrl.dispose();
    passCtrl.dispose();
  }

  Future<void> _confirmDeleteUser(UserDto user) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete User'),
        content: Text('Delete "${user.name ?? user.id}"? This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true && user.id != null) {
      final ok = await ref.read(adminProvider.notifier).deleteUser(user.id!);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ok ? 'User deleted.' : 'Failed to delete user.')),
        );
      }
    }
  }

  Future<void> _showPolicyEditor(UserDto user, List<VirtualFolderInfo> folders) async {
    final basePolicy = user.policy;
    if (basePolicy == null || user.id == null) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => _UserPolicyEditorSheet(
        user: user,
        initialPolicy: basePolicy,
        virtualFolders: folders,
        onSave: (updated) async {
          final ok = await ref.read(adminProvider.notifier).updateUserPolicy(user.id!, updated);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(ok ? 'Policy saved.' : 'Failed to update policy.')),
            );
          }
          if (ok && ctx.mounted) Navigator.pop(ctx);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(adminProvider);
    final notifier = ref.read(adminProvider.notifier);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Users & Permissions'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(IconsaxPlusLinear.refresh),
            onPressed: notifier.refreshUsers,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showCreateUserDialog,
        icon: const Icon(IconsaxPlusLinear.user_add),
        label: const Text('New User'),
      ),
      body: RefreshIndicator(
        onRefresh: notifier.refreshUsers,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            if (state.loading) const LinearProgressIndicator(),
            if (state.users.isEmpty && !state.loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: Text('No users found.')),
              ),
            ...state.users.map((user) {
              final policy = user.policy;
              final badges = <String>[
                if (policy?.isAdministrator == true) 'Admin',
                if (policy?.isDisabled == true) 'Disabled',
                if (policy?.isHidden == true) 'Hidden',
              ];
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: CircleAvatar(
                    child: Text((user.name ?? '?').isNotEmpty ? (user.name ?? '?')[0].toUpperCase() : '?'),
                  ),
                  title: Text(user.name ?? 'Unnamed User'),
                  subtitle: badges.isEmpty
                      ? const Text('Standard User')
                      : Wrap(
                          spacing: 6,
                          children: badges
                              .map((b) => Chip(visualDensity: VisualDensity.compact, label: Text(b)))
                              .toList(),
                        ),
                  trailing: Wrap(
                    spacing: 4,
                    children: [
                      IconButton(
                        tooltip: 'Edit Policy',
                        icon: const Icon(IconsaxPlusLinear.security_user),
                        onPressed: () => _showPolicyEditor(user, state.virtualFolders),
                      ),
                      IconButton(
                        tooltip: 'Delete User',
                        icon: Icon(IconsaxPlusLinear.trash, color: Theme.of(context).colorScheme.error),
                        onPressed: () => _confirmDeleteUser(user),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }
}

class _UserPolicyEditorSheet extends StatefulWidget {
  const _UserPolicyEditorSheet({
    required this.user,
    required this.initialPolicy,
    required this.virtualFolders,
    required this.onSave,
  });

  final UserDto user;
  final UserPolicy initialPolicy;
  final List<VirtualFolderInfo> virtualFolders;
  final Future<void> Function(UserPolicy updated) onSave;

  @override
  State<_UserPolicyEditorSheet> createState() => _UserPolicyEditorSheetState();
}

class _UserPolicyEditorSheetState extends State<_UserPolicyEditorSheet> {
  late bool isAdministrator = widget.initialPolicy.isAdministrator ?? false;
  late bool isDisabled = widget.initialPolicy.isDisabled ?? false;
  late bool isHidden = widget.initialPolicy.isHidden ?? false;
  late bool enableContentDownloading = widget.initialPolicy.enableContentDownloading ?? false;
  late bool enableContentDeletion = widget.initialPolicy.enableContentDeletion ?? false;
  late bool enableMediaPlayback = widget.initialPolicy.enableMediaPlayback ?? false;
  late bool enableVideoPlaybackTranscoding = widget.initialPolicy.enableVideoPlaybackTranscoding ?? false;
  late bool enableAudioPlaybackTranscoding = widget.initialPolicy.enableAudioPlaybackTranscoding ?? false;
  late bool enableAllFolders = widget.initialPolicy.enableAllFolders ?? true;
  late Set<String> enabledFolders = {...?widget.initialPolicy.enabledFolders};
  late final TextEditingController maxRatingCtrl = TextEditingController(
    text: widget.initialPolicy.maxParentalRating?.toString() ?? '',
  );
  bool saving = false;

  @override
  void dispose() {
    maxRatingCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => saving = true);
    final rating = int.tryParse(maxRatingCtrl.text.trim());
    final updated = widget.initialPolicy.copyWith(
      isAdministrator: isAdministrator,
      isDisabled: isDisabled,
      isHidden: isHidden,
      enableContentDownloading: enableContentDownloading,
      enableContentDeletion: enableContentDeletion,
      enableMediaPlayback: enableMediaPlayback,
      enableVideoPlaybackTranscoding: enableVideoPlaybackTranscoding,
      enableAudioPlaybackTranscoding: enableAudioPlaybackTranscoding,
      enableAllFolders: enableAllFolders,
      enabledFolders: enabledFolders.toList(),
      maxParentalRating: rating,
    );
    await widget.onSave(updated);
    if (mounted) setState(() => saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      maxChildSize: 0.95,
      builder: (ctx, scrollCtrl) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text('Policy: ${widget.user.name ?? ''}', style: theme.textTheme.titleLarge),
                ),
                IconButton(
                  icon: const Icon(IconsaxPlusLinear.close_circle),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.all(16),
              children: [
                SwitchListTile(
                  title: const Text('Administrator'),
                  value: isAdministrator,
                  onChanged: (v) => setState(() => isAdministrator = v),
                ),
                SwitchListTile(
                  title: const Text('Disabled'),
                  value: isDisabled,
                  onChanged: (v) => setState(() => isDisabled = v),
                ),
                SwitchListTile(
                  title: const Text('Hidden from login screen'),
                  value: isHidden,
                  onChanged: (v) => setState(() => isHidden = v),
                ),
                const Divider(),
                SwitchListTile(
                  title: const Text('Enable Media Playback'),
                  value: enableMediaPlayback,
                  onChanged: (v) => setState(() => enableMediaPlayback = v),
                ),
                SwitchListTile(
                  title: const Text('Enable Video Playback Transcoding'),
                  value: enableVideoPlaybackTranscoding,
                  onChanged: (v) => setState(() => enableVideoPlaybackTranscoding = v),
                ),
                SwitchListTile(
                  title: const Text('Enable Audio Playback Transcoding'),
                  value: enableAudioPlaybackTranscoding,
                  onChanged: (v) => setState(() => enableAudioPlaybackTranscoding = v),
                ),
                SwitchListTile(
                  title: const Text('Enable Content Downloading'),
                  value: enableContentDownloading,
                  onChanged: (v) => setState(() => enableContentDownloading = v),
                ),
                SwitchListTile(
                  title: const Text('Enable Content Deletion'),
                  value: enableContentDeletion,
                  onChanged: (v) => setState(() => enableContentDeletion = v),
                ),
                const Divider(),
                SwitchListTile(
                  title: const Text('Enable All Folders'),
                  value: enableAllFolders,
                  onChanged: (v) => setState(() => enableAllFolders = v),
                ),
                if (!enableAllFolders && widget.virtualFolders.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Text('Enabled Folders', style: theme.textTheme.titleSmall),
                  ),
                  ...widget.virtualFolders.where((f) => f.itemId != null).map((folder) {
                    final id = folder.itemId!;
                    return CheckboxListTile(
                      title: Text(folder.name ?? id),
                      value: enabledFolders.contains(id),
                      onChanged: (checked) => setState(() {
                        if (checked == true) {
                          enabledFolders.add(id);
                        } else {
                          enabledFolders.remove(id);
                        }
                      }),
                    );
                  }),
                ],
                const Divider(),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: TextField(
                    controller: maxRatingCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Max Parental Rating (optional numeric value)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: saving ? null : _save,
                  icon: saving
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(IconsaxPlusLinear.tick_circle),
                  label: const Text('Save Policy'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
