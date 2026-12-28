import 'package:auto_route/auto_route.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/routes/auto_router.gr.dart';

export 'package:fladder/screens/control_panel/control_forbidden_page.dart';

/// Strict route guard allowing access only when `currentUser.policy.isAdministrator == true`.
class ControlGuard extends AutoRouteGuard {
  const ControlGuard({required this.ref});

  final WidgetRef ref;

  @override
  void onNavigation(NavigationResolver resolver, StackRouter router) {
    final user = ref.read(userProvider);
    final isAdmin = user?.policy?.isAdministrator ?? false;
    if (isAdmin) {
      resolver.next(true);
      return;
    }
    router.replace(const ControlForbiddenRoute());
  }
}
