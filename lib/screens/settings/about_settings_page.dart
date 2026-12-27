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
  const _Socials(
    'Sponsor',
    'https://github.com/sponsors/media-servers',
    IconsaxPlusLinear.heart,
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
