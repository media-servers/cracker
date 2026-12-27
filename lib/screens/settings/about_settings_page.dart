import 'package:material_ui/material_ui.dart';

import 'package:auto_route/auto_route.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import 'package:fladder/models/funding_model.dart' as funding;
import 'package:fladder/screens/crash_screen/crash_screen.dart';
import 'package:fladder/screens/settings/settings_scaffold.dart';
import 'package:fladder/screens/settings/widgets/settings_update_information.dart';
import 'package:fladder/screens/shared/fladder_icon.dart';
import 'package:fladder/screens/shared/fladder_logo.dart';
import 'package:fladder/screens/shared/media/external_urls.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/util/application_info.dart';
import 'package:fladder/util/list_padding.dart';
import 'package:fladder/util/localization_helper.dart';

class _Socials {
  final String label;
  final String url;
  final IconData icon;

  const _Socials(this.label, this.url, this.icon);
}

final socials = [
  _Socials(
    'Cracker Repo',
    'https://github.com/media-servers/cracker',
    FontAwesomeIcons.githubAlt.data,
  ),
  const _Socials(
    'Report Issue',
    'https://github.com/media-servers/cracker/issues',
    IconsaxPlusLinear.warning_2,
  ),
  const _Socials(
    'Releases',
    'https://github.com/media-servers/cracker/releases/latest',
    IconsaxPlusLinear.arrow_down_2,
  ),
  _Socials(
    'Fladder',
    'https://github.com/DonutWare/Fladder',
    FontAwesomeIcons.githubAlt.data,
  ),
];

@RoutePage()
class AboutSettingsPage extends ConsumerWidget {
  const AboutSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final applicationInfo = ref.watch(applicationInfoProvider);

    return SettingsScaffold(
      label: "",
      items: [
        const FladderLogo(),
        Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(context.localized.aboutVersion(applicationInfo.versionAndPlatform)),
            Text(context.localized.aboutBuild(applicationInfo.buildNumber)),
            const SizedBox(height: 16),
            const Text("Cracker — based on Fladder (GPL-3.0) by DonutWare"),
          ],
        ),
        const FractionallySizedBox(
          widthFactor: 0.25,
          child: Divider(
            indent: 16,
            endIndent: 16,
          ),
        ),
        const _SocialsSection(),
        const _DefaultLinksSection(),
        const _SponsorsSection(),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FilledButton.tonal(
              onPressed: () => showLicensePage(
                context: context,
                applicationIcon: const FladderIcon(size: 55),
                applicationName: "Cracker",
                applicationVersion: applicationInfo.versionPlatformBuild,
                applicationLegalese: "Cracker (GPL-3.0) — based on Fladder by DonutWare",
                useRootNavigator: true,
              ),
              child: Text(context.localized.aboutLicenses),
            )
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FilledButton.tonal(
              onPressed: () => showDialog(
                context: context,
                builder: (context) => const CrashScreen(),
              ),
              child: Text(context.localized.errorLogs),
            )
          ],
        ),
        const SettingsUpdateInformation(),
      ].addInBetween(const SizedBox(height: 16)),
    );
  }
}

class _SocialsSection extends StatelessWidget {
  const _SocialsSection();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          context.localized.aboutSocials,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          alignment: WrapAlignment.center,
          children: socials
              .map(
                (e) => IconButton.filledTonal(
                  onPressed: () => launchUrl(context, e.url),
                  icon: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(e.icon),
                        const SizedBox(height: 2),
                        Text(e.label, style: Theme.of(context).textTheme.labelSmall),
                      ],
                    ),
                  ),
                ),
              )
              .toList(),
        )
      ],
    );
  }
}

class _SponsorsSection extends StatelessWidget {
  const _SponsorsSection();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const FractionallySizedBox(
          widthFactor: 0.25,
          child: Divider(
            indent: 16,
            endIndent: 16,
          ),
        ),
        Column(
          spacing: 6,
          children: [
            Text(
              context.localized.sponsor,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: 600,
              ),
              child: Text(
                context.localized.sponsorMessage,
                style: Theme.of(context).textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: funding.sponsors
                  .map(
                    (sponsor) => Tooltip(
                      message: sponsor.platform,
                      child: IconButton.filledTonal(
                        onPressed: () => launchUrl(context, sponsor.url),
                        style: IconButton.styleFrom(
                          padding: const EdgeInsets.all(12),
                          minimumSize: const Size(64, 64),
                          backgroundColor: sponsor.color?.withAlpha(75),
                          side: BorderSide(
                            color: sponsor.color?.withAlpha(150) ?? Theme.of(context).colorScheme.primary,
                            width: 2,
                          ),
                        ),
                        icon: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              sponsor.icon,
                              color: sponsor.color,
                            ),
                            Flexible(
                              child: Text(
                                sponsor.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelSmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ),
      ],
    );
  }
}

class _DefaultLinksSection extends ConsumerStatefulWidget {
  const _DefaultLinksSection();

  @override
  ConsumerState<_DefaultLinksSection> createState() => _DefaultLinksSectionState();
}

class _DefaultLinksSectionState extends ConsumerState<_DefaultLinksSection> {
  static const _prefsKey = 'cracker_default_link_hosts';
  final _hostCtrl = TextEditingController();
  List<String> _hosts = const [];

  @override
  void initState() {
    super.initState();
    _loadHosts();
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadHosts() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _hosts = prefs.getStringList(_prefsKey) ?? const []);
  }

  Future<void> _addHost() async {
    final raw = _hostCtrl.text.trim().replaceAll(RegExp(r'^https?://'), '').replaceAll(RegExp(r'/.*$'), '');
    if (raw.isEmpty || _hosts.contains(raw)) return;
    final updated = [..._hosts, raw];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_prefsKey, updated);
    if (!mounted) return;
    setState(() {
      _hosts = updated;
      _hostCtrl.clear();
    });
  }

  Future<void> _removeHost(String host) async {
    final updated = _hosts.where((h) => h != host).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_prefsKey, updated);
    if (!mounted) return;
    setState(() => _hosts = updated);
  }

  @override
  Widget build(BuildContext context) {
    final serverUrl = ref.watch(serverUrlProvider);
    final serverHost = serverUrl != null ? Uri.tryParse(serverUrl)?.host : null;
    final allHosts = {
      if (serverHost != null && serverHost.isNotEmpty) serverHost,
      ..._hosts,
    }.toList();
    final theme = Theme.of(context);

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Open by Default (Links)', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                'Add your Jellyfin domains here and enable them under Android App Info → Open by default.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _hostCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Domain or IP (e.g. jellyfin.example.com)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onSubmitted: (_) => _addHost(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    onPressed: _addHost,
                    icon: const Icon(IconsaxPlusLinear.add, size: 18),
                    label: const Text('Add'),
                  ),
                ],
              ),
              if (allHosts.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: allHosts.map((host) {
                    final isCurrentServer = host == serverHost && !_hosts.contains(host);
                    return InputChip(
                      avatar: Icon(
                        isCurrentServer ? IconsaxPlusLinear.link : IconsaxPlusLinear.global,
                        size: 16,
                      ),
                      label: Text(host),
                      onDeleted: _hosts.contains(host) ? () => _removeHost(host) : null,
                    );
                  }).toList(),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
