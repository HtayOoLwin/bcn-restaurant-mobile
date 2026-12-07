import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../layout/adaptive_orientation.dart';

import '../../features/auth/presentation/auth_controller.dart';
import '../../features/auth/presentation/login_screen.dart';
import '../../features/cart/presentation/cart_screen.dart';
import '../../features/cashier/presentation/cashier_screen.dart';
import '../../features/cashier/presentation/cashier_daily_report_screen.dart';
import '../../features/cashier/presentation/cashier_sales_summary_screen.dart';
import '../../features/credit/presentation/credit_customers_screen.dart';
import '../../features/menu/presentation/menu_screen.dart';
import '../../features/room/presentation/room_timer_demo_screen.dart';
import '../../features/printing/domain/windows_print_status.dart';
import '../../features/printing/presentation/printer_settings_screen.dart';
import '../../features/settings/presentation/settings_screen.dart';
import '../../features/waiter/presentation/waiter_tables_screen.dart';
import '../../features/waiter_progress/presentation/waiter_progress_screen.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final auth = ref.watch(authControllerProvider);
  final authState = auth.asData?.value;

  return GoRouter(
    initialLocation: '/loading',
    redirect: (context, state) {
      if (auth.isLoading) {
        return state.matchedLocation == '/loading' ? null : '/loading';
      }

      final authenticated = authState?.isAuthenticated == true;
      if (!authenticated) {
        return state.matchedLocation == '/login' ? null : '/login';
      }

      final canWaiter = authState?.bootstrap?.permissions.waiter == true;
      final canCashier = authState?.bootstrap?.permissions.cashier == true;
      final canViewPrintStatus =
          authState?.bootstrap?.permissions.canViewPrintStatus == true;

      String defaultLocation() {
        if (canWaiter) return '/tables';
        if (canCashier) return '/cashier';
        if (canViewPrintStatus) return '/settings';
        return '/unsupported';
      }

      if (!canWaiter && !canCashier && !canViewPrintStatus) {
        return state.matchedLocation == '/unsupported' ? null : '/unsupported';
      }

      if (state.matchedLocation == '/login' ||
          state.matchedLocation == '/loading' ||
          state.matchedLocation == '/unsupported') {
        return defaultLocation();
      }

      if (state.matchedLocation.startsWith('/cashier') && !canCashier) {
        return defaultLocation();
      }
      if ((state.matchedLocation.startsWith('/tables') ||
              state.matchedLocation.startsWith('/menu') ||
              state.matchedLocation.startsWith('/cart') ||
              state.matchedLocation.startsWith('/waiter-progress')) &&
          !canWaiter) {
        return defaultLocation();
      }
      if (state.matchedLocation.startsWith('/printer-settings') &&
          !canViewPrintStatus) {
        return '/settings';
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/loading',
        builder: (context, state) => const BcnLoadingScreen(),
      ),
      GoRoute(path: '/login', builder: (context, state) => const LoginScreen()),
      ShellRoute(builder: (context, state, child) => _OurCityWideShell(path: state.uri.path, child: child), routes: [
      GoRoute(
        path: '/tables',
        builder: (context, state) => const WaiterTablesScreen(),
      ),
      GoRoute(
        path: '/waiter-progress',
        builder: (context, state) => const WaiterProgressScreen(),
      ),
      GoRoute(
        path: '/cashier',
        builder: (context, state) => const CashierScreen(),
      ),
      GoRoute(
        path: '/cashier/credits',
        builder: (context, state) => const CreditCustomersScreen(),
      ),
      GoRoute(
        path: '/cashier/reports/daily',
        builder: (context, state) => Consumer(
          builder: (context, ref, child) => CashierDailyReportScreen(
            repository: ref.watch(cashierRepositoryProvider),
          ),
        ),
      ),
      GoRoute(
        path: '/cashier/reports/items',
        builder: (context, state) => Consumer(
          builder: (context, ref, child) => CashierSalesSummaryScreen(
            repository: ref.watch(cashierRepositoryProvider),
          ),
        ),
      ),
      GoRoute(
        path: '/printer-settings',
        builder: (context, state) => PrinterSettingsScreen(
          initialJobContext: state.extra is KnownPrintJobContext
              ? state.extra as KnownPrintJobContext
              : null,
        ),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/menu/:customer',
        builder: (context, state) => MenuScreen(
          customer: Uri.decodeComponent(state.pathParameters['customer'] ?? ''),
        ),
      ),
      GoRoute(path: '/cart', builder: (context, state) => const CartScreen()),
      GoRoute(path: '/room-timer-demo', builder: (context, state) => const RoomTimerDemoScreen()),
      ]),
      GoRoute(
        path: '/unsupported',
        builder: (context, state) => UnsupportedRoleScreen(
          onLogout: () => ref.read(authControllerProvider.notifier).logout(),
        ),
      ),
    ],
  );
});

class BcnLoadingScreen extends StatelessWidget {
  const BcnLoadingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Color(0xFFF8F5F2),
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 180,
                height: 180,
                child: Image(
                  image: AssetImage('assets/images/OurCityLogo.png'),
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.high,
                ),
              ),
              SizedBox(height: 28),
              SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(
                  strokeWidth: 2.6,
                  color: Color(0xFF6B3A14),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class UnsupportedRoleScreen extends StatelessWidget {
  const UnsupportedRoleScreen({super.key, required this.onLogout});

  final VoidCallback onLogout;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('BCN Restaurant')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.construction, size: 64),
              const SizedBox(height: 16),
              const Text(
                'This role is recognized, but its mobile screen is planned for a later phase.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              OutlinedButton(onPressed: onLogout, child: const Text('Logout')),
            ],
          ),
        ),
      ),
    );
  }
}

class _OurCityWideShell extends ConsumerWidget {
  const _OurCityWideShell({required this.path, required this.child});
  final String path;
  final Widget child;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!usesWideRestaurantLayout(context, windowsMinWidth: 680)) return child;
    final permissions = ref.watch(authControllerProvider).asData?.value.bootstrap?.permissions;
    return Scaffold(body: Row(children: [
      Material(color: const Color(0xFF173A5E), child: SizedBox(width: 116, child: SafeArea(child: ListView(children: [
        const SizedBox(height: 12),
        const Image(image: AssetImage('assets/images/OurCityLogo.png'), width: 76, height: 76),
        if (permissions?.waiter == true) ...[
          _nav(context, '/tables', 'Tables', Icons.table_restaurant_outlined),
          _nav(context, '/waiter-progress', 'Orders', Icons.receipt_long_outlined),
        ],
        if (permissions?.cashier == true) ...[
          _nav(context, '/cashier', 'Cashier', Icons.point_of_sale),
          _nav(context, '/cashier/credits', 'Credit Customers', Icons.account_balance_wallet_outlined),
          const Divider(color: Colors.white24, indent: 10, endIndent: 10),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 4, horizontal: 8),
            child: Text('Reports', textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w700)),
          ),
          _nav(context, '/cashier/reports/daily', 'Daily Sales Report', Icons.calendar_today_outlined),
          _nav(context, '/cashier/reports/items', 'Sales Summary by Item', Icons.summarize_outlined),
        ],
        _nav(context, '/settings', 'Settings', Icons.settings_outlined),
      ])))),
      Expanded(child: child),
    ]));
  }
  Widget _nav(BuildContext context, String route, String label, IconData icon) {
    final active = path == route || (route == '/tables' && (path.startsWith('/menu/') || path == '/cart'));
    return Padding(padding: const EdgeInsets.all(5), child: Material(
      color: active ? const Color(0xFF205D91) : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(onTap: () => context.go(route), child: Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Column(children: [
        Icon(icon, color: Colors.white), const SizedBox(height: 4), Text(label, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 12)),
      ]))),
    ));
  }
}
