import 'package:material_ui/material_ui.dart';

import 'package:auto_route/auto_route.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/routes/auto_router.gr.dart';
import 'package:fladder/screens/admin/admin_guard.dart';

@RoutePage()
class AdminShellScreen extends ConsumerWidget {
  const AdminShellScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAdmin = ref.watch(userProvider.select((u) => u?.policy?.isAdministrator ?? false));
    if (!isAdmin) {
      return const AdminForbiddenPage();
    }

    return AutoTabsRouter(
      routes: const [
        AdminDashboardRoute(),
        AdminUsersRoute(),
        AdminSettingsRoute(),
      ],
      builder: (context, child) {
        final tabsRouter = AutoTabsRouter.of(context);
        final isWide = MediaQuery.sizeOf(context).width >= 720;

        if (isWide) {
          return Scaffold(
            body: Row(
              children: [
                NavigationRail(
                  selectedIndex: tabsRouter.activeIndex,
                  onDestinationSelected: tabsRouter.setActiveIndex,
                  labelType: NavigationRailLabelType.all,
                  leading: IconButton(
                    tooltip: 'Back',
                    icon: const Icon(IconsaxPlusLinear.arrow_left_2),
                    onPressed: () => context.router.maybePop(),
                  ),
                  destinations: const [
                    NavigationRailDestination(
                      icon: Icon(IconsaxPlusLinear.data_2),
                      selectedIcon: Icon(IconsaxPlusBold.data_2),
                      label: Text('Overview'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(IconsaxPlusLinear.profile_2user),
                      selectedIcon: Icon(IconsaxPlusBold.profile_2user),
                      label: Text('Users'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(IconsaxPlusLinear.setting_2),
                      selectedIcon: Icon(IconsaxPlusBold.setting_2),
                      label: Text('Settings'),
                    ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: child),
              ],
            ),
          );
        }

        return Scaffold(
          body: child,
          bottomNavigationBar: NavigationBar(
            selectedIndex: tabsRouter.activeIndex,
            onDestinationSelected: tabsRouter.setActiveIndex,
            destinations: const [
              NavigationDestination(
                icon: Icon(IconsaxPlusLinear.data_2),
                selectedIcon: Icon(IconsaxPlusBold.data_2),
                label: 'Overview',
              ),
              NavigationDestination(
                icon: Icon(IconsaxPlusLinear.profile_2user),
                selectedIcon: Icon(IconsaxPlusBold.profile_2user),
                label: 'Users',
              ),
              NavigationDestination(
                icon: Icon(IconsaxPlusLinear.setting_2),
                selectedIcon: Icon(IconsaxPlusBold.setting_2),
                label: 'Settings',
              ),
            ],
          ),
        );
      },
    );
  }
}
