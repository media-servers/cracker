import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fladder/providers/branding_provider.dart';
import 'package:fladder/screens/settings/settings_list_tile.dart';
import 'package:fladder/screens/settings/widgets/settings_label_divider.dart';
import 'package:fladder/screens/settings/widgets/settings_list_group.dart';
import 'package:fladder/util/option_dialogue.dart';

List<Widget> buildBrandingSettingsSection(BuildContext context, WidgetRef ref) {
  final branding = ref.watch(brandingProvider);
  final notifier = ref.read(brandingProvider.notifier);
  final theme = Theme.of(context);
  final isIos = !kIsWeb && Platform.isIOS;
  final hostPreview = isIos
      ? 'http://${branding.relayHostname}.local:<port>'
      : 'http://${branding.relayHostname}.local';

  return settingsListGroup(
    context,
    const SettingsLabelDivider(label: 'Branding & Local Relay'),
    [
      SettingsListTile(
        label: const Text('Local Relay Hostname'),
        subLabel: Text(hostPreview),
        trailing: const Icon(IconsaxPlusLinear.edit_2, size: 18),
        onTap: () => showRelayHostnameDialog(context, branding.relayHostname, notifier),
      ),
      SettingsListTile(
        label: const Text('Launcher Icon Preset'),
        subLabel: Text(branding.iconPreset.label),
        trailing: _PresetSwatch(preset: branding.iconPreset),
        onTap: () => openMultiSelectOptions<LauncherIconPreset>(
          context,
          label: 'Launcher Icon Preset',
          items: LauncherIconPreset.values,
          selected: [branding.iconPreset],
          onChanged: (values) {
            if (values.isNotEmpty) {
              notifier.setLauncherIconPreset(values.first);
            }
          },
          itemBuilder: (preset, selected, tap) => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: selected,
            onChanged: (_) => tap(),
            title: Row(
              children: [
                _PresetSwatch(preset: preset),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(preset.label),
                      Text(
                        preset.description,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      SettingsListTile(
        label: const Text('Custom App Logo'),
        subLabel: Text(
          branding.processingLogo
              ? 'Extracting Material You palette...'
              : (branding.customLogoPath != null
                  ? 'Custom logo active (header, Cast sheet & favicon)'
                  : 'Using default Cracker logo (PNG / JPEG / WebP)'),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (branding.customLogoPath != null)
              IconButton(
                tooltip: 'Reset to Default',
                icon: const Icon(IconsaxPlusLinear.refresh, size: 18),
                onPressed: () => notifier.resetCustomLogo(),
              ),
            const Icon(IconsaxPlusLinear.gallery_add, size: 20),
          ],
        ),
        onTap: () async {
          await notifier.pickAndApplyCustomLogo();
        },
      ),
      if (!kIsWeb && branding.customLogoPath != null && File(branding.customLogoPath!).existsSync())
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              _LogoPreviewBox(
                title: 'Logo',
                child: Image.file(
                  File(branding.customLogoPath!),
                  width: 48,
                  height: 48,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 12),
              if (branding.monochromePreviewPath != null &&
                  File(branding.monochromePreviewPath!).existsSync())
                _LogoPreviewBox(
                  title: 'Monochrome',
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: ColorFiltered(
                    colorFilter: ColorFilter.mode(
                      theme.colorScheme.onPrimaryContainer,
                      BlendMode.srcIn,
                    ),
                    child: Image.file(
                      File(branding.monochromePreviewPath!),
                      width: 48,
                      height: 48,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              const Spacer(),
              TextButton.icon(
                onPressed: () => notifier.resetCustomLogo(),
                icon: const Icon(IconsaxPlusLinear.trash, size: 16),
                label: const Text('Reset'),
              ),
            ],
          ),
        ),
      if (branding.customLogoPath != null)
        SettingsListTile(
          label: const Text('Use Logo Colors (Material You)'),
          subLabel: const Text('Adapt light & dark theme from uploaded logo'),
          onTap: () => notifier.setUseLogoColors(!branding.useLogoColors),
          trailing: Switch(
            value: branding.useLogoColors,
            onChanged: (v) => notifier.setUseLogoColors(v),
          ),
        ),
    ],
  );
}

Future<void> showRelayHostnameDialog(
  BuildContext context,
  String currentHostname,
  BrandingNotifier notifier,
) async {
  final controller = TextEditingController(text: currentHostname);
  final isIos = !kIsWeb && Platform.isIOS;
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setState) {
          final sanitized = sanitizeRelayHostname(controller.text);
          final preview = isIos ? 'http://$sanitized.local:<port>' : 'http://$sanitized.local';
          return AlertDialog(
            title: const Text('Local Relay Hostname'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  maxLength: 63,
                  decoration: const InputDecoration(
                    labelText: 'Hostname label',
                    hintText: 'cracker',
                    suffixText: '.local',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 8),
                Text(
                  'Preview: $preview',
                  style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                        fontFamily: 'monospace',
                        color: Theme.of(ctx).colorScheme.primary,
                      ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () async {
                  await notifier.setRelayHostname(controller.text);
                  if (ctx.mounted) Navigator.of(ctx).pop();
                },
                child: const Text('Save'),
              ),
            ],
          );
        },
      );
    },
  );
  controller.dispose();
}

class _PresetSwatch extends StatelessWidget {
  const _PresetSwatch({required this.preset});

  final LauncherIconPreset preset;

  @override
  Widget build(BuildContext context) {
    final colors = switch (preset) {
      LauncherIconPreset.classic => const [Color(0xFFFFD166), Color(0xFFFF7B39), Color(0xFFE6482E)],
      LauncherIconPreset.amoled => const [Color(0xFF262A34), Color(0xFFFFB703)],
      LauncherIconPreset.sunset => const [Color(0xFFFF5E8E), Color(0xFFFF9F43)],
      LauncherIconPreset.monochrome => const [Color(0xFFFFFFFF), Color(0xFF27272A)],
    };
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(7),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
        ),
        border: Border.all(color: Colors.white24),
      ),
    );
  }
}

class _LogoPreviewBox extends StatelessWidget {
  const _LogoPreviewBox({
    required this.title,
    required this.child,
    this.backgroundColor,
  });

  final String title;
  final Widget child;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 56,
          height: 56,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: backgroundColor ?? Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: child,
          ),
        ),
        const SizedBox(height: 4),
        Text(title, style: Theme.of(context).textTheme.labelSmall),
      ],
    );
  }
}
