import 'package:auto_route/auto_route.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/routes/auto_router.gr.dart';

export 'package:fladder/screens/admin/admin_forbidden_page.dart';

/// Route guard strictly limiting access to Jellyfin server administrators.
class AdminGuard extends AutoRouteGuard {
  const AdminGuard({required this.ref});

  final WidgetRef ref;

  @override
  void onNavigation(NavigationResolver resolver, StackRouter router) {
    final isAdmin = ref.read(userProvider)?.policy?.isAdministrator == true;
    if (isAdmin) {
      resolver.next(true);
      return;
    }
    router.replace(const AdminForbiddenRoute());
  }
}
