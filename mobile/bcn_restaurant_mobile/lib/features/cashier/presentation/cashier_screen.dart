import '../../../core/router/app_router.dart' show DesktopConnectionStatus;
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/formatters/amount_format.dart';
import '../../../core/formatters/amount_input_formatter.dart';
import '../../../core/search/order_search.dart';
import '../../../core/widgets/operational_refresh_indicator.dart';
import '../../../core/widgets/order_search_field.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../orders/data/offline_sync_service.dart';
import '../../waiter_progress/presentation/waiter_ready_screen.dart';
import '../../printing/data/android_print_repository.dart';
import '../../printing/domain/cashier_bill_print_result.dart';
import '../../waiter/presentation/waiter_tables_screen.dart';
import '../data/cashier_repository.dart';
import '../data/offline_payment_service.dart';
import '../domain/cashier_models.dart';
import 'cashier_daily_report_screen.dart';
import 'cashier_sales_summary_screen.dart';

final cashierRepositoryProvider = Provider<CashierRepository>(
  (ref) => CashierRepository(ref.watch(apiClientProvider)),
);

final cashierBillingProvider = FutureProvider<CashierBillingResponse>(
  (ref) => ref.watch(cashierRepositoryProvider).getBilling(),
);

typedef CashierPrintRequestIdFactory = String Function();

final cashierPrintRequestIdFactoryProvider =
    Provider<CashierPrintRequestIdFactory>((ref) => _newPrintRequestId);

String _newPrintRequestId() {
  final entropy = Random.secure().nextInt(0x7fffffff).toRadixString(16);
  return 'cashier-${DateTime.now().microsecondsSinceEpoch}-$entropy';
}

class CashierScreen extends ConsumerStatefulWidget {
  const CashierScreen({super.key});

  @override
  ConsumerState<CashierScreen> createState() => _CashierScreenState();
}

class _CashierScreenState extends ConsumerState<CashierScreen> {
  String _searchQuery = '';
  String? _selectedBill;
  final Set<String> _pendingPrintSalesOrders = {};
  final Map<String, String> _retryPrintRequestIds = {};
  final Set<String> _receiptsPendingPrint = {};
  Timer? _autoRefreshTimer;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.invalidate(cashierBillingProvider);
    });

    _autoRefreshTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) {
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        if (_pendingPrintSalesOrders.isNotEmpty) return;

        final current = ref.read(cashierBillingProvider);
        if (current.isLoading) return;

        ref.invalidate(cashierBillingProvider);
      },
    );
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _showReports() async {
    final report = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                child: Text(
                  'Reports',
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
              ),
              ListTile(
                leading: const Icon(Icons.calendar_today_outlined),
                title: const Text('Daily Sales Report'),
                subtitle: const Text('Daily sales and payment summary'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(sheetContext).pop('daily'),
              ),
              ListTile(
                leading: const Icon(Icons.summarize_outlined),
                title: const Text('Sales Summary by Item'),
                subtitle: const Text('Total Qty, FOC Qty and sales amount'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(sheetContext).pop('summary'),
              ),
            ],
          ),
        ),
      ),
    );

    if (!mounted || report == null) return;
    if (report == 'daily') {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => CashierDailyReportScreen(
            repository: ref.read(cashierRepositoryProvider),
          ),
        ),
      );
    } else if (report == 'summary') {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => CashierSalesSummaryScreen(
            repository: ref.read(cashierRepositoryProvider),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bootstrap = ref.watch(authControllerProvider).asData?.value.bootstrap;
    final billing = ref.watch(cashierBillingProvider);
    final desktop = Theme.of(context).platform == TargetPlatform.windows && MediaQuery.sizeOf(context).width >= 900;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          desktop ? 'Cashier' : bootstrap?.fullName.isNotEmpty == true
              ? bootstrap!.fullName
              : 'Cashier',
        ),
        actions: [
          const DesktopConnectionStatus(),
          if (!desktop) IconButton(
            tooltip: 'Credit Customers',
            onPressed: () => context.push('/cashier/credits'),
            icon: const Icon(Icons.account_balance_wallet_outlined),
          ),
          if (!desktop) IconButton(
            tooltip: 'Reports',
            onPressed: _showReports,
            icon: const Icon(Icons.bar_chart_outlined),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: () => ref.invalidate(cashierBillingProvider),
            icon: const Icon(Icons.refresh),
          ),
          if (!desktop) PopupMenuButton<String>(
            tooltip: 'More options',
            icon: const Icon(Icons.more_vert),
            onSelected: (selection) async {
              if (selection == 'waiter') {
                if (!context.mounted) return;
                context.go('/tables');
              } else if (selection == 'settings') {
                await context.push('/settings');
                if (!mounted) return;
                ref.invalidate(cashierBillingProvider);
              }
            },
            itemBuilder: (context) => [
              if (bootstrap?.permissions.waiter == true)
                const PopupMenuItem(
                  value: 'waiter',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.table_restaurant_outlined),
                    title: Text('Waiter'),
                  ),
                ),
              const PopupMenuItem(
                value: 'settings',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.settings_outlined),
                  title: Text('Settings'),
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (_receiptsPendingPrint.isNotEmpty)
            ..._receiptsPendingPrint.map(
              (order) => ListTile(
                leading: const Icon(Icons.receipt_long),
                title: Text('Receipt not queued: $order'),
                subtitle: const Text('Payment is complete. Retry printing only.'),
                trailing: TextButton(
                  onPressed: _pendingPrintSalesOrders.contains(order)
                      ? null
                      : () => _printBill(context: context, salesOrder: order),
                  child: const Text('Retry Print'),
                ),
              ),
            ),
          OperationalRefreshIndicator(
            onRefresh: () => ref.invalidate(cashierBillingProvider),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: OrderSearchField(
              query: _searchQuery,
              onChanged: (value) => setState(() => _searchQuery = value),
            ),
          ),
          Expanded(
            child: billing.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(error.toString(), textAlign: TextAlign.center),
                ),
              ),
              data: (data) {
                final filteredBills = data.bills
                    .where(
                      (bill) => matchesOrderSearch(
                        queryText: _searchQuery,
                        tableName: bill.customerName,
                        orderNumbers: [bill.salesOrder],
                      ),
                    )
                    .toList();
                if (desktop && filteredBills.isNotEmpty) {
                  final selected = filteredBills.firstWhere(
                    (bill) => bill.salesOrder == _selectedBill,
                    orElse: () => filteredBills.first,
                  );
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          flex: 6,
                          child: Card(
                            color: Colors.white,
                            margin: EdgeInsets.zero,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Text('Bills (${filteredBills.length})',
                                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                                ),
                                const Divider(height: 1),
                                Expanded(
                                  child: ListView.separated(
                                    padding: const EdgeInsets.all(10),
                                    itemCount: filteredBills.length,
                                    separatorBuilder: (context, index) => const SizedBox(height: 6),
                                    itemBuilder: (context, index) {
                                      final bill = filteredBills[index];
                                      final active = bill.salesOrder == selected.salesOrder;
                                      return Material(
                                        color: active ? const Color(0xFFE3EFFC) : const Color(0xFFF4F7FB),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(9),
                                          side: BorderSide(color: active ? const Color(0xFF1E5E96) : const Color(0xFFDCE7F1)),
                                        ),
                                        child: ListTile(
                                          dense: true,
                                          leading: const Icon(Icons.receipt_long_outlined, color: Color(0xFF1E5E96)),
                                          title: Text(bill.customerName, maxLines: 1, overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontWeight: FontWeight.w800)),
                                          subtitle: Text(bill.salesOrder, maxLines: 1, overflow: TextOverflow.ellipsis),
                                          trailing: Column(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            crossAxisAlignment: CrossAxisAlignment.end,
                                            children: [
                                              Text(formatMoney(bill.grandTotal, bill.currency), style: const TextStyle(fontWeight: FontWeight.w800)),
                                              Text(bill.cashRecorded ? bill.restaurantStatus : bill.localPreview ? 'Offline preview' : bill.restaurantStatus, style: const TextStyle(fontSize: 11, color: Color(0xFF315F8E))),
                                            ],
                                          ),
                                          onTap: () => setState(() => _selectedBill = bill.salesOrder),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          flex: 5,
                          child: Card(
                            color: Colors.white,
                            margin: EdgeInsets.zero,
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  const Padding(
                                    padding: EdgeInsets.only(bottom: 8),
                                    child: Text('Bill Details', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                                  ),
                                  Expanded(
                                    child: _BillCard(
                                      key: ValueKey(selected.salesOrder),
                                      desktopDetails: true,
                                      bill: selected,
                                      onPayment: () => _prepareAndOpenPayment(
                                        context: this.context, billing: data, bill: selected, creditFlow: false),
                                      onCredit: () => _prepareAndOpenPayment(
                                        context: this.context, billing: data, bill: selected, creditFlow: true),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }
                return RefreshIndicator(
                  onRefresh: () => ref.refresh(cashierBillingProvider.future),
                  child: data.bills.isEmpty
                      ? ListView(
                          children: const [
                            SizedBox(height: 180),
                            Center(child: Text('No bills ready for payment.')),
                          ],
                        )
                      : filteredBills.isEmpty
                      ? ListView(
                          children: const [
                            SizedBox(height: 180),
                            Center(child: Text('No bills match your search.')),
                          ],
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.all(12),
                          itemCount: filteredBills.length,
                          itemBuilder: (context, index) {
                            final bill = filteredBills[index];
                            return _BillCard(
                              bill: bill,

                              onPayment: () => _prepareAndOpenPayment(
                                context: this.context,
                                billing: data,
                                bill: bill,
                                creditFlow: false,
                              ),
                              onCredit: () => _prepareAndOpenPayment(
                                context: this.context,
                                billing: data,
                                bill: bill,
                                creditFlow: true,
                              ),
                            );
                          },
                        ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _printBill({
    required BuildContext context,
    required String salesOrder,
  }) async {
    if (!mounted || _pendingPrintSalesOrders.contains(salesOrder)) return;
    setState(() => _pendingPrintSalesOrders.add(salesOrder));

    try {
      while (mounted && context.mounted) {
        final requestId = _retryPrintRequestIds[salesOrder] ??
            ref.read(cashierPrintRequestIdFactoryProvider)();
        try {
          final result = await ref
              .read(androidPrintRepositoryProvider)
              .requestCashierBill(
                salesOrder: salesOrder,
                requestId: requestId,
              );
          if (!mounted || !context.mounted) return;

          // A duplicate acknowledgement does not create another print job.
          // Never report a previously failed job as newly queued.
          if (result.status.trim().toLowerCase() == 'failed') {
            throw StateError(
              'Existing print job ${result.printJob} failed. '
              'Check Android Printer Worker before trying a new request.',
            );
          }
          setState(() {
            _retryPrintRequestIds.remove(salesOrder);
            _receiptsPendingPrint.remove(salesOrder);
          });
          ref.invalidate(cashierBillingProvider);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                result.duplicate
                    ? 'Existing print job · ${result.printJob} (${result.status})'
                    : 'Android print job queued · ${result.printJob} (${result.status})',
              ),
            ),
          );
          return;
        } catch (error) {
          if (!mounted || !context.mounted) return;
          setState(() {
            _receiptsPendingPrint.add(salesOrder);
            if (error is CashierPrintServerException) {
              // The server definitively rejected the call; a fresh
              // explicit retry can use a new request ID.
              _retryPrintRequestIds.remove(salesOrder);
            } else {
              // A timeout / malformed response may hide a committed job.
              // Reuse the ID until the server acknowledges the outcome.
              _retryPrintRequestIds[salesOrder] = requestId;
            }
          });

          final retry = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Cashier print failed'),
              content: SelectableText(
                'Sales Order: $salesOrder\n\n$error\n\n'
                'Payment is already completed. Do not pay again.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('Later'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text('Retry Print'),
                ),
              ],
            ),
          );
          if (retry != true || !mounted || !context.mounted) return;
        }
      }
    } finally {
      if (mounted) {
        setState(() => _pendingPrintSalesOrders.remove(salesOrder));
      }
    }
  }

  Future<String?> _chooseCreditCustomer(BuildContext context, {List<Map<String, dynamic>>? cachedCustomers}) async {
    final repository = ref.read(cashierRepositoryProvider);
    String query = '';
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, refresh) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
          ),
          titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
          contentPadding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
          actionsPadding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
          title: const Row(
            children: [
              Icon(Icons.people_outline, color: Color(0xFF27699B), size: 26),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Select Credit Customer',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 420,
            height: 330,
            child: Column(
              children: [
                TextField(
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: 'Search Customer...',
                    prefixIcon: const Icon(Icons.search),
                    isDense: true,
                    filled: true,
                    fillColor: const Color(0xFFF7F9FC),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 13,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onChanged: (value) => refresh(() => query = value.trim()),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: FutureBuilder<List<Map<String, dynamic>>>(
                    key: ValueKey(query),
                    future: cachedCustomers == null ? repository.searchCreditCustomers(query) : Future.value(cachedCustomers.where((row) => '${row['name']} ${row['customer_name']}'.toLowerCase().contains(query.toLowerCase())).toList()),
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return Center(
                          child: Text('Customer lookup failed: ${snapshot.error}'),
                        );
                      }
                      if (!snapshot.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final customers = snapshot.data!;
                      if (customers.isEmpty) {
                        return const Center(child: Text('No customers found.'));
                      }
                      return ListView.separated(
                        itemCount: customers.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 4),
                        itemBuilder: (context, index) {
                          final customer = customers[index];
                          final name = customer['name']?.toString() ?? '';
                          final display =
                              customer['customer_name']?.toString() ?? name;
                          return Material(
                            color: index.isEven
                                ? const Color(0xFFF1F5FA)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(10),
                            child: ListTile(
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 2,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              leading: const Icon(
                                Icons.person_outline,
                                color: Color(0xFF27699B),
                              ),
                              title: Text(
                                display,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: name == display ? null : Text(name),
                              onTap: name.isEmpty
                                  ? null
                                  : () => Navigator.pop(dialogContext, name),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _recordOfflineCredit(BuildContext context, CashierBillingResponse billing, CashierBill bill) async {
    final customer = await _chooseCreditCustomer(context, cachedCustomers: billing.creditCustomers);
    if (customer == null || !mounted || !context.mounted) return;
    await _openPaymentSheet(context: context, ref: ref, billing: billing, bill: bill,
      creditFlow: true, offline: true, offlineCreditCustomer: customer);
  }

  Future<void> _recordOfflineCash(BuildContext context, CashierBillingResponse billing, CashierBill bill) async {
    if (!billing.modes.any((mode) => mode.name.trim().toLowerCase() != 'credit')) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No cached payment methods. Refresh Cashier online first.')));
      return;
    }
    await _openPaymentSheet(context: context, ref: ref, billing: billing, bill: bill,
      creditFlow: false, offline: true);
  }

  Future<void> _ensureSyncedForPayment(CashierBill bill) async {
    if (ref.read(offlineSyncProvider).running) {
      throw StateError('Offline orders are syncing. Please retry after sync finishes.');
    }
    final api = ref.read(apiClientProvider);
    final cashRecords = await api.pendingPayments();
    for (final raw in cashRecords.values) {
      final payment = jsonDecode(raw) as Map;
      if (payment['customer'] == bill.customer || payment['sales_order'] == bill.salesOrder) {
        throw StateError('Checkout already recorded locally. Do not collect again.');
      }
    }
    final pending = await api.pendingOrders();
    for (final raw in pending.values) {
      final record = jsonDecode(raw);
      if (record is! Map || record['payload'] is! Map) {
        throw StateError('An unreadable offline order requires review before checkout.');
      }
      final payload = record['payload'] as Map;
      if (payload['customer'] == bill.customer ||
          payload['session'] == bill.salesOrder) {
        throw StateError('This table has pending offline orders. Sync them before payment.');
      }
    }
    if (!await api.canReachServer()) {
      throw StateError('Connect to ERPNext before taking payment.');
    }
    if (ref.read(offlineSyncProvider).running) {
      throw StateError('Offline orders are syncing. Please retry after sync finishes.');
    }
  }

  Future<void> _prepareAndOpenPayment({
    required BuildContext context,
    required CashierBillingResponse billing,
    required CashierBill bill,
    required bool creditFlow,
  }) async {
    if (bill.cashRecorded) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Checkout already recorded. Do not collect again.')));
      return;
    }
    if (bill.localPreview) {
      if (creditFlow && bill.offlineCashEligible) {
        await _recordOfflineCredit(context, billing, bill);
      } else if (!creditFlow && bill.offlineCashEligible) {
        await _recordOfflineCash(context, billing, bill);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Connect to ERPNext and sync all orders before payment.')));
      }
      return;
    }
    final status = bill.restaurantStatus.trim().toLowerCase();
    if (status != 'open' && status != 'billing' && status != 'payment pending') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Order is not ready for cashier checkout.')),
      );
      return;
    }
    try {
      await _ensureSyncedForPayment(bill);
      if (!mounted || !context.mounted) return;
      // The Pay/Credit tap itself starts checkout. Credit customer selection
      // happens only AFTER server-side checkout time and room rate are locked.
      // Closing a dialog must never roll back or reset this check-out time.
      await ref.read(cashierRepositoryProvider).startCheckout(bill.salesOrder);
      ref.invalidate(cashierBillingProvider);
      if (!mounted || !context.mounted) return;

      String? creditCustomer;
      if (creditFlow) {
        creditCustomer = await _chooseCreditCustomer(context);
        if (creditCustomer == null || !mounted || !context.mounted) return;
      }
      if (creditFlow && status == 'payment pending') {
        // Validate the selected customer against the submitted Sales Order.
        // A different customer cannot be assigned after submission.
        await ref.read(cashierRepositoryProvider).preparePayment(
          bill.salesOrder,
          creditCustomer: creditCustomer,
        );
      }
      if (status == 'open' || status == 'billing') {
        final prepared = await ref
            .read(cashierRepositoryProvider)
            .preparePayment(bill.salesOrder, creditCustomer: creditCustomer);
        final draftInvoice = prepared['sales_invoice']?.toString() ?? '';
        if (draftInvoice.isEmpty) {
          throw StateError(
            'Draft Sales Invoice was not returned. Payment has not started.',
          );
        }
        ref.invalidate(cashierBillingProvider);
      }
      if (!mounted || !context.mounted) return;
      // Refresh totals after checkout preparation (including room charges).
      final currentBilling = await ref.read(cashierRepositoryProvider).getBilling();
      CashierBill? preparedBill;
      for (final candidate in currentBilling.bills) {
        if (candidate.salesOrder == bill.salesOrder) {
          preparedBill = candidate;
          break;
        }
      }
      if (preparedBill == null) {
        throw StateError('Prepared Sales Order is not available for payment.');
      }
      if (!mounted || !context.mounted) return;
      await _openPaymentSheet(
        context: context,
        ref: ref,
        billing: currentBilling,
        bill: preparedBill,
        creditFlow: creditFlow,
      );
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.toString())),
        );
      }
    }
  }

  Future<void> _openPaymentSheet({
    required BuildContext context,
    required WidgetRef ref,
    required CashierBillingResponse billing,
    required CashierBill bill,
    required bool creditFlow,
    bool offline = false,
    String? offlineCreditCustomer,
  }) async {
    if (!offline && bill.restaurantStatus.trim().toLowerCase() != 'open' &&
        bill.restaurantStatus.trim().toLowerCase() != 'billing' &&
        bill.restaurantStatus.trim().toLowerCase() != 'payment pending') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Order is not ready for cashier checkout.')),
      );
      return;
    }

    final controllers = <String, TextEditingController>{};
    final discountController = TextEditingController();
    final creditRemarkController = TextEditingController();
    final creditAmountController = TextEditingController();
    controllers['__credit_remark__'] = creditRemarkController;
    controllers['__credit_amount__'] = creditAmountController;
    controllers['__discount__'] = discountController;
    for (final mode in billing.modes.where((mode) => mode.name.trim().toLowerCase() != 'credit')) {
      controllers[mode.name] = TextEditingController();
    }

    // Credit is an unpaid invoice action, not a tender mode.
    // ERPNext may also return a Mode of Payment named Credit.
    final tenderModes = billing.modes
        .where((mode) => mode.name.trim().toLowerCase() != 'credit')
        .toList();
    final cashMode = offline ? tenderModes.where((mode) => mode.isCash).firstOrNull : _findModeByName(tenderModes, 'Cash');
    final primaryMode = cashMode ?? (offline ? tenderModes.firstOrNull : null);
    // Split uses every configured POS Profile tender mode, selected by the cashier.
    final splitModeNames = <String>[];
    const partialCreditName = '__partial_credit__';

    bool busy = false;
    String selectedPaymentType = creditFlow ? 'Credit' : (primaryMode?.name ?? '');
    const creditPaymentType = 'Credit';
    String discountDigits() => discountController.text.trim().replaceAllMapped(
        RegExp(r'[၀-၉]'), (match) => (match.group(0)!.codeUnitAt(0) - 0x1040).toString());
    double discountAmount() => _parseTender(discountDigits());
    double splitCreditAmount() => selectedPaymentType == 'Split' &&
            splitModeNames.contains(partialCreditName)
        ? _parseTender(creditAmountController.text)
        : 0;
    double amountDue() => (bill.grandTotal - discountAmount()).clamp(0, double.infinity).toDouble();
    // Only a genuinely all-FOC Sales Order can use zero-tender checkout.
    final allFocOrder = bill.items.isNotEmpty &&
        bill.items.every((item) => item.isFoc);
    bool discountValid() => discountAmount() >= 0 &&
        (bill.grandTotal <= 0.01
            ? discountAmount() == 0
            : discountAmount() < bill.grandTotal) &&
        (discountDigits().isEmpty ||
            RegExp(r'^\d+(?:\.\d{0,2})?

    void setControllerAmount(TextEditingController? controller, double amount) {
      if (controller == null) return;
      final text = amount <= 0 ? '' : formatAmount(amount);
      controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }

    void setPaymentType(String type) {
      selectedPaymentType = type;
      for (final entry in controllers.entries) {
        if (entry.key != '__discount__') entry.value.clear();
      }
      if (type == 'Split') {
        splitModeNames
          ..clear()
          ..addAll([
            if (creditFlow) partialCreditName,
            if (!creditFlow && cashMode != null) cashMode.name,
          ]);
      }
      final target = type == creditPaymentType
          ? null
          : type == 'Split'
          ? (cashMode != null && splitModeNames.contains(cashMode.name)
              ? controllers[cashMode.name]
              : null)
          : controllers[type];
      if (target != null) {
        target.value = TextEditingValue(
          text: formatAmount(amountDue()),
          selection: TextSelection.collapsed(offset: formatAmount(amountDue()).length),
        );
      }
    }

    void recalculateCash() {
      if (selectedPaymentType != 'Split' || cashMode == null || creditFlow) return;
      final otherTotal = splitModeNames
          .where((name) => name != cashMode.name && name != partialCreditName)
          .fold<double>(
            0,
            (sum, name) => sum + _parseTender(controllers[name]?.text),
          ) + splitCreditAmount();
      setControllerAmount(
        controllers[cashMode.name],
        (amountDue() - otherTotal).clamp(0, double.infinity).toDouble(),
      );
    }

    void recalculateCredit() {
      if (!creditFlow || selectedPaymentType != 'Split') return;
      final paid = splitModeNames
          .where((name) => name != partialCreditName)
          .fold<double>(
            0,
            (sum, name) => sum + _parseTender(controllers[name]?.text),
          );
      setControllerAmount(
        creditAmountController,
        (amountDue() - paid).clamp(0, double.infinity).toDouble(),
      );
    }

    void recalculateSplit() {
      if (creditFlow) {
        recalculateCredit();
      } else {
        recalculateCash();
      }
    }

    if (selectedPaymentType.isNotEmpty) {
      setPaymentType(selectedPaymentType);
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: const Color(0xFFF7F9FC),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (sheetContext) => _PaymentControllerOwner(
        controllers: controllers,
        child: StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final visibleModes = <CashierPaymentMode>[];
            if (selectedPaymentType == 'Split') {
              for (final name in splitModeNames) {
                final mode = _findModeByName(tenderModes, name);
                if (mode != null) visibleModes.add(mode);
              }
            } else {
              final selectedMode = _findModeByName(
                tenderModes,
                selectedPaymentType,
              );
              if (selectedMode != null) visibleModes.add(selectedMode);
            }

            final tenders = <CashierPaymentTender>[];
            var totalTendered = 0.0;
            var nonCashTotal = 0.0;
            var cashTendered = 0.0;

            for (final mode in visibleModes) {
              final amount = _parseTender(controllers[mode.name]?.text);
              if (amount <= 0) continue;
              tenders.add(
                CashierPaymentTender(modeOfPayment: mode.name, amount: amount),
              );
              totalTendered += amount;
              if (offline ? mode.isCash : _isCashMode(mode.name)) {
                cashTendered += amount;
              } else {
                nonCashTotal += amount;
              }
            }

            final payable = amountDue();
            final creditAmount = selectedPaymentType == creditPaymentType
                ? payable
                : splitCreditAmount();
            final creditSelected = selectedPaymentType == creditPaymentType ||
                (selectedPaymentType == 'Split' &&
                    splitModeNames.contains(partialCreditName));
            final creditRemarkValid = offline || !creditSelected ||
                creditRemarkController.text.trim().isNotEmpty;
            final creditValid = creditAmount >= 0 &&
                creditAmount <= payable + 0.0001 &&
                (selectedPaymentType != 'Split' ||
                    !splitModeNames.contains(partialCreditName) ||
                    (creditAmount > 0.0001 && creditAmount < payable - 0.0001));
            final validDiscount = discountValid();
            final isFreeFoc = allFocOrder && bill.grandTotal.abs() <= 0.01 &&
                payable.abs() <= 0.01 && discountAmount() == 0;
            final remaining = totalTendered + creditAmount < payable
                ? payable - totalTendered - creditAmount
                : 0.0;
            final change = totalTendered + creditAmount > payable
                ? totalTendered + creditAmount - payable
                : 0.0;
            final nonCashOver = nonCashTotal + creditAmount > payable + 0.0001;
            final overWithoutCash = change > 0 && cashTendered <= 0;
            final canPay = isFreeFoc
                ? totalTendered <= 0.0001 && !busy
                : validDiscount && creditRemarkValid && creditValid &&
                    payable > 0 &&
                    (selectedPaymentType == creditPaymentType ||
                        (tenders.isNotEmpty && remaining <= 0.0001)) &&
                    !nonCashOver &&
                    !overWithoutCash &&
                    !busy;

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  20,
                  20,
                  20,
                  20 + MediaQuery.viewInsetsOf(sheetContext).bottom,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '${bill.customerName} · ${bill.salesOrder}',
                        style: Theme.of(sheetContext).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        offline ? 'Offline checkout · confirm actual receipt of funds before saving. Discounts require internet.' : 'Discount applies to the Draft Sales Invoice only.',
                        style: Theme.of(sheetContext).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      _AmountSummaryRow(
                        label: 'Original Total',
                        value: formatMoney(bill.grandTotal, bill.currency),
                      ),
                      const SizedBox(height: 10),
                      if (!offline) TextField(
                        controller: discountController,
                        enabled: !busy,
                        autofocus: Theme.of(sheetContext).platform == TargetPlatform.windows,
                        keyboardType: Theme.of(sheetContext).platform == TargetPlatform.windows
                            ? TextInputType.text
                            : const TextInputType.numberWithOptions(decimal: true),
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                          labelText: 'Discount Amount',
                          hintText: '0',
                          suffixText: bill.currency,
                          border: const OutlineInputBorder(),
                          errorText: validDiscount ? null : 'Discount must be less than Grand Total',
                        ),
                        onChanged: (_) => setSheetState(() {
                          if (selectedPaymentType == 'Split') {
                            recalculateSplit();
                          } else if (selectedPaymentType != creditPaymentType) {
                            setControllerAmount(controllers[selectedPaymentType], amountDue());
                          }
                        }),
                      ),
                      const SizedBox(height: 8),
                      _AmountSummaryRow(label: 'Net Payable', value: formatMoney(payable, bill.currency), emphasize: true),
                      if (isFreeFoc) ...[
                        const SizedBox(height: 12),
                        const Text(
                          'All items are FOC. No payment is required.',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                      if (!isFreeFoc) ...[
                      const SizedBox(height: 20),
                      Text(
                        'Payment Type',
                        style: Theme.of(sheetContext).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (!creditFlow) ...tenderModes.map(
                            (mode) => ChoiceChip(
                              label: Text(mode.name),
                              selected: selectedPaymentType == mode.name,
                              onSelected: busy
                                  ? null
                                  : (_) => setSheetState(
                                      () => setPaymentType(mode.name),
                                    ),
                            ),
                          ),
                          if (creditFlow) ChoiceChip(
                            label: const Text('Full Credit'),
                            selected: selectedPaymentType == creditPaymentType,
                            onSelected: busy
                                ? null
                                : (_) => setSheetState(
                                    () => setPaymentType(creditPaymentType),
                                  ),
                          ),
                          if ((cashMode != null || offline) && (creditFlow ? tenderModes.isNotEmpty : tenderModes.length > 1))
                            ChoiceChip(
                              label: Text(creditFlow ? 'Partial Credit' : 'Split'),
                              selected: selectedPaymentType == 'Split',
                              onSelected: busy
                                  ? null
                                  : (_) => setSheetState(() {
                                      setPaymentType('Split');
                                      recalculateCredit();
                                    }),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (selectedPaymentType == 'Split') ...[
                        OutlinedButton.icon(
                          onPressed: busy ||
                                  (tenderModes.every(
                                    (mode) => splitModeNames.contains(mode.name),
                                  ) && splitModeNames.contains(partialCreditName))
                              ? null
                              : () async {
                                  final available = tenderModes
                                      .where(
                                        (mode) =>
                                            !splitModeNames.contains(mode.name),
                                      )
                                      .toList();
                                  final selected = await showModalBottomSheet<String>(
                                    context: sheetContext,
                                    builder: (context) => SafeArea(
                                      child: ListView(
                                        shrinkWrap: true,
                                        children: [
                                          for (final mode in available)
                                            ListTile(
                                              title: Text(mode.name),
                                              onTap: () => Navigator.pop(
                                                context,
                                                mode.name,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  );
                                  if (selected == null || !sheetContext.mounted) {
                                    return;
                                  }
                                  setSheetState(() {
                                    splitModeNames.add(selected);
                                    recalculateSplit();
                                  });
                                },
                          icon: const Icon(Icons.add),
                          label: const Text('Add Payment Method'),
                        ),
                        const SizedBox(height: 12),
                      ],
                      ...visibleModes.map((mode) {
                        final isSplit = selectedPaymentType == 'Split';
                        final isCash = isSplit && !creditFlow && mode.name == cashMode?.name;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: const Color(0xFFD5E0EF)),
                                  ),
                                  child: Row(
                                    children: [
                                      SizedBox(
                                        width: 92,
                                        child: Text(
                                          mode.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 14,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: TextField(
                                          controller: controllers[mode.name],
                                          enabled: !busy,
                                          readOnly: isCash,
                                          textAlign: TextAlign.end,
                                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                          inputFormatters: const [ThousandsSeparatorInputFormatter()],
                                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                                          decoration: InputDecoration(
                                            isDense: true,
                                            contentPadding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 14,
                                            ),
                                            hintText: '0',
                                            suffixText: bill.currency,
                                            filled: true,
                                            fillColor: isCash
                                                ? const Color(0xFFF0F5FC)
                                                : const Color(0xFFFFFFFF),
                                            border: OutlineInputBorder(
                                              borderRadius: BorderRadius.circular(9),
                                            ),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius: BorderRadius.circular(9),
                                              borderSide: const BorderSide(color: Color(0xFFBDCEE5)),
                                            ),
                                            focusedBorder: OutlineInputBorder(
                                              borderRadius: BorderRadius.circular(9),
                                              borderSide: const BorderSide(color: Color(0xFF1769C2), width: 2),
                                            ),
                                          ),
                                          onChanged: (_) => setSheetState(recalculateSplit),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (isSplit && !isCash) ...[
                                const SizedBox(width: 6),
                                IconButton(
                                  tooltip: 'Remove ${mode.name}',
                                  icon: const Icon(Icons.delete_outline, color: Color(0xFFD32F2F)),
                                  onPressed: busy ? null : () => setSheetState(() {
                                    splitModeNames.remove(mode.name);
                                    controllers[mode.name]?.clear();
                                    recalculateSplit();
                                  }),
                                ),
                              ],
                            ],
                          ),
                        );
                      }),
                      if (selectedPaymentType == 'Split' &&
                          splitModeNames.contains(partialCreditName)) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: const Color(0xFFD5E0EF)),
                                  ),
                                  child: Row(
                                    children: [
                                      const SizedBox(
                                        width: 92,
                                        child: Text(
                                          'Credit',
                                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: TextField(
                                          controller: creditAmountController,
                                          enabled: true,
                                           readOnly: true,
                                          textAlign: TextAlign.end,
                                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                          inputFormatters: const [ThousandsSeparatorInputFormatter()],
                                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                                          decoration: InputDecoration(
                                            hintText: '0',
                                            suffixText: bill.currency,
                                            isDense: true,
                                            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
                                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(9)),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius: BorderRadius.circular(9),
                                              borderSide: const BorderSide(color: Color(0xFFBDCEE5)),
                                            ),
                                            focusedBorder: OutlineInputBorder(
                                              borderRadius: BorderRadius.circular(9),
                                              borderSide: const BorderSide(color: Color(0xFF1769C2), width: 2),
                                            ),
                                          ),
                                          
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),

                            ],
                          ),
                        ),
                      ],
                      if (creditSelected && offline)
                        _AmountSummaryRow(label: 'Credit Customer', value: offlineCreditCustomer ?? ''),
                      if (creditSelected && !offline) ...[
                        const Padding(
                          padding: EdgeInsets.only(bottom: 6),
                          child: Text('Credit customer name / remark *',
                            style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                        TextField(
                          controller: creditRemarkController,
                          enabled: !busy,
                          decoration: InputDecoration(
                            labelText: 'Credit Remark (Required) *',
                            hintText: 'Enter the name of the person taking credit',
                            border: const OutlineInputBorder(),
                          ),
                          onChanged: (_) => setSheetState(() {}),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (selectedPaymentType == creditPaymentType)
                        _AmountSummaryRow(
                          label: 'Credit Outstanding',
                          value: formatMoney(payable, bill.currency),
                          emphasize: true,
                        ),
                      if (selectedPaymentType == 'Split' && creditAmount > 0)
                        _AmountSummaryRow(label: 'Credit Outstanding', value: formatMoney(creditAmount, bill.currency)),
                      ], // Hide payment and credit inputs for free FOC orders.
                      _AmountSummaryRow(
                        label: 'Total Tendered',
                        value: formatMoney(totalTendered, bill.currency),
                      ),
                      if (selectedPaymentType != creditPaymentType) ...[
                        _AmountSummaryRow(
                          label: 'Remaining',
                          value: formatMoney(remaining, bill.currency),
                        ),
                        _AmountSummaryRow(
                          label: 'Change',
                          value: formatMoney(change, bill.currency),
                          emphasize: change > 0,
                        ),
                      ],
                      if (nonCashOver)
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: Text(
                            'Non-cash payment cannot exceed the outstanding amount.',
                          ),
                        ),
                      if (overWithoutCash)
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: Text(
                            'Only Cash can include an amount that will be returned as change.',
                          ),
                        ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: !canPay
                            ? null
                            : () async {
                                setSheetState(() => busy = true);
                                try {
                                  if (offline) {
                                    final service = ref.read(offlinePaymentProvider.notifier);
                                    await service.recordSettlement(bill, tenders, tenderModes,
                                      creditCustomer: creditSelected ? offlineCreditCustomer : null,
                                      creditAmount: creditAmount);
                                    ref.invalidate(cashierBillingProvider);
                                    ref.invalidate(tablesProvider);
                                    ref.invalidate(waiterProgressProvider);
                                    if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(creditFlow
                                        ? 'Credit checkout recorded locally. Pending sync.'
                                        : 'Payment recorded locally. Pending sync · Change ${formatMoney(change, bill.currency)}')));
                                    }
                                    return;
                                  }
                                  await _ensureSyncedForPayment(bill);
                                  final result = await ref
                                      .read(cashierRepositoryProvider)
                                      .confirmPayment(
                                        salesOrder: bill.salesOrder,
                                        payments: isFreeFoc ? const [] : tenders,
                                        discountAmount: discountAmount(),
                                        paymentType: isFreeFoc
                                            ? 'Paid'
                                            : selectedPaymentType == creditPaymentType
                                            ? creditPaymentType
                                            : creditAmount > 0 ? 'Partial Credit' : 'Paid',
                                        creditAmount: isFreeFoc ? 0 : creditAmount,
                                        creditRemark: isFreeFoc ? '' : (creditSelected ? creditRemarkController.text.trim() : ''),
                                      );
                                  if (mounted) {
                                    setState(() {
                                      _retryPrintRequestIds.remove(
                                        result.salesOrder,
                                      );
                                    });
                                  }
                                  ref.invalidate(cashierBillingProvider);
                                  ref.invalidate(tablesProvider);
                                  ref.invalidate(waiterProgressProvider);
                                  ref.invalidate(waiterReadyProvider);
                                  if (sheetContext.mounted) {
                                    Navigator.of(sheetContext).pop();
                                  }
                                  if (context.mounted) {
                                    final printReceipt = await showDialog<bool>(
                                      context: context,
                                      builder: (dialogContext) => AlertDialog(
                                        title: const Text('Print receipt?'),
                                        content: const Text('Print the final receipt now?'),
                                        actions: [
                                          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('No')),
                                          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Yes, Print')),
                                        ],
                                      ),
                                    );
                                    if (printReceipt == true && context.mounted) {
                                      await _printBill(context: context, salesOrder: result.salesOrder);
                                    }
                                  }
                                  if (context.mounted) {
                                    final entries = result.paymentEntries.join(', ');
                                    final changeText = result.changeAmount > 0
                                        ? ' · Change ${formatMoney(result.changeAmount, bill.currency)}'
                                        : '';
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          isFreeFoc
                                              ? 'FOC order confirmed · No payment required'
                                              : entries.isNotEmpty
                                                  ? 'Payment completed · $entries$changeText'
                                              : creditSelected
                                                  ? 'Credit invoice submitted · Outstanding ${formatMoney(creditAmount, bill.currency)}'
                                                  : 'Payment completed$changeText',
                                        ),
                                      ),
                                    );
                                  }
                                } catch (error) {
                                  if (sheetContext.mounted) {
                                    setSheetState(() => busy = false);
                                    ScaffoldMessenger.of(
                                      sheetContext,
                                    ).showSnackBar(
                                      SnackBar(content: Text(error.toString())),
                                    );
                                  }
                                }
                              },
                        icon: busy
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.payments),
                        label: Text(
                          busy
                              ? 'Processing…'
                              : isFreeFoc
                                  ? 'Confirm FOC Order'
                                  : selectedPaymentType == creditPaymentType
                                      ? 'Confirm Credit'
                                      : 'Confirm Payment',
                        ),
                      ),
                    ],
                  ),
                ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PaymentControllerOwner extends StatefulWidget {
  const _PaymentControllerOwner({
    required this.controllers,
    required this.child,
  });

  final Map<String, TextEditingController> controllers;
  final Widget child;

  @override
  State<_PaymentControllerOwner> createState() => _PaymentControllerOwnerState();
}

class _PaymentControllerOwnerState extends State<_PaymentControllerOwner> {
  @override
  void dispose() {
    for (final controller in widget.controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _AmountSummaryRow extends StatelessWidget {
  const _AmountSummaryRow({
    required this.label,
    required this.value,
    this.emphasize = false,
  });

  final String label;
  final String value;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label),
          Text(
            value,
            style: emphasize ? Theme.of(context).textTheme.titleMedium : null,
          ),
        ],
      ),
    );
  }
}

const _billingCardColor = Color(0xFFE9F8EF);
const _openCardColor = Colors.white;
const _paymentGreen = Color(0xFF0B6B3A);
const _disabledBackground = Color(0xFFE2E8F0);
const _disabledForeground = Color(0xFF94A3B8);

class _BillCard extends StatefulWidget {
  const _BillCard({
    super.key,
    this.desktopDetails = false,
    required this.bill,
    required this.onPayment,
    required this.onCredit,
  });

  final bool desktopDetails;
  final CashierBill bill;
  final VoidCallback onPayment;
  final VoidCallback onCredit;

  @override
  State<_BillCard> createState() => _BillCardState();
}

class _BillCardState extends State<_BillCard> {
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _expanded = widget.desktopDetails;
  }

  @override
  Widget build(BuildContext context) {
    final bill = widget.bill;
    final isBilling = !bill.localPreview && (bill.restaurantStatus.trim().toLowerCase() == 'open' ||
        bill.restaurantStatus.trim().toLowerCase() == 'billing' ||
        bill.restaurantStatus.trim().toLowerCase() == 'payment pending');
    final cardColor = isBilling ? _billingCardColor : _openCardColor;
    const statusForeground = Color(0xFF0B6B3A);

    if (widget.desktopDetails) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: Text(bill.customerName, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
            const SizedBox(width: 8),
            Flexible(child: Tooltip(message: bill.salesOrder, child: Text(bill.salesOrder,
              maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 12, color: Color(0xFF153D69), fontWeight: FontWeight.w600)))),
          ]),
          const Divider(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(color: const Color(0xFFECF3FA), borderRadius: BorderRadius.circular(6)),
            child: Row(children: [
              const SizedBox(width: 48, child: Text('Qty', style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF153D69)))),
              Expanded(child: Text('Items (${bill.items.length})', style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF153D69)))),
              const Text('Amount', style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF153D69))),
            ]),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 4),
              children: [
                for (final item in bill.items)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 48, child: Text(formatQuantity(item.qty),
                          style: const TextStyle(color: Color(0xFF153D69), fontWeight: FontWeight.w700))),
                        Expanded(child: Text(item.itemName)),
                        const SizedBox(width: 8),
                        Text(formatMoney(item.amount, bill.currency), textAlign: TextAlign.right),
                      ],
                    ),
                  ),
                const Divider(height: 12),
                _AmountSummaryRow(label: 'Subtotal', value: formatMoney(bill.netTotal, bill.currency)),
                ...bill.taxes.map((tax) => _AmountSummaryRow(
                  label: tax.rate == 0 ? tax.description : '${tax.description} ${formatQuantity(tax.rate)}%',
                  value: formatMoney(tax.taxAmount, bill.currency),
                )),
              ],
            ),
          ),
          const Divider(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: const Color(0xFFEAF1F8), borderRadius: BorderRadius.circular(8)),
            child: _AmountSummaryRow(label: 'Grand Total', value: formatMoney(bill.grandTotal, bill.currency), emphasize: true),
          ),
          const SizedBox(height: 8),
          _actionButtons(isBilling),
        ],
      );
    }

    final orderDetails = InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: widget.desktopDetails ? null : () => setState(() => _expanded = !_expanded),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    bill.customerName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                if (!widget.desktopDetails) Icon(
                  _expanded ? Icons.expand_less : Icons.expand_more,
                  color: statusForeground,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Tooltip(
              message: bill.salesOrder,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFFE3EFFC),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  bill.salesOrder,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF153D69),
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: widget.desktopDetails ? Colors.white : cardColor,
      elevation: widget.desktopDetails ? 0 : null,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 570;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (compact) ...[
                  orderDetails,
                ] else
                  Row(
                    children: [
                      Expanded(child: orderDetails),
                      const SizedBox(width: 12),
                    ],
                  ),
                if (isBilling && !_expanded) ...[
                  const SizedBox(height: 10),
                  _actionButtons(isBilling),
                ],
                if (_expanded) ...[
                  const Divider(height: 24),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFECF3FA),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Items (${bill.items.length})',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF153D69),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...bill.items.map(
                    (item) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            constraints: const BoxConstraints(minWidth: 42),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFE3EFFC),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '${formatQuantity(item.qty)} ×',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Color(0xFF153D69),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: Text(item.itemName)),
                          const SizedBox(width: 8),
                          Text(formatMoney(item.amount, bill.currency)),
                        ],
                      ),
                    ),
                  ),
                  const Divider(height: 24),
                  _AmountSummaryRow(
                    label: 'Subtotal',
                    value: formatMoney(bill.netTotal, bill.currency),
                  ),
                  ...bill.taxes.map(
                    (tax) => _AmountSummaryRow(
                      label: tax.rate == 0
                          ? tax.description
                          : '${tax.description} ${formatQuantity(tax.rate)}%',
                      value: formatMoney(tax.taxAmount, bill.currency),
                    ),
                  ),
                  const SizedBox(height: 4),
                  _AmountSummaryRow(
                    label: 'Grand Total',
                    value: formatMoney(bill.grandTotal, bill.currency),
                    emphasize: true,
                  ),
                  const Divider(height: 24),
                  _actionButtons(isBilling),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _actionButtons(bool isBilling) {
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: _paymentGreen,
              foregroundColor: Colors.white,
              disabledBackgroundColor: _disabledBackground,
              disabledForegroundColor: _disabledForeground,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: !widget.bill.cashRecorded && (isBilling || (widget.bill.localPreview && widget.bill.offlineCashEligible)) ? widget.onPayment : null,
            icon: const Icon(Icons.point_of_sale),
            label: Text(widget.bill.cashRecorded ? 'Recorded' : widget.bill.localPreview && widget.bill.offlineCashEligible ? 'Pay Offline' : 'Pay'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFC62828),
              foregroundColor: Colors.white,
              disabledBackgroundColor: _disabledBackground,
              disabledForegroundColor: _disabledForeground,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: !widget.bill.cashRecorded && (isBilling || (widget.bill.localPreview && widget.bill.offlineCashEligible)) ? widget.onCredit : null,
            icon: const Icon(Icons.credit_score),
            label: Text(widget.bill.localPreview ? 'Credit Offline' : 'Credit'),
          ),
        ),
      ],
    );
  }
}

double _parseTender(String? value) {
  return double.tryParse((value ?? '').replaceAll(',', '').trim()) ?? 0;
}

bool _isCashMode(String mode) => mode.trim().toLowerCase() == 'cash';

CashierPaymentMode? _findModeByName(
  List<CashierPaymentMode> modes,
  String name,
) {
  final wanted = name.trim().toLowerCase();
  for (final mode in modes) {
    if (mode.name.trim().toLowerCase() == wanted) return mode;
  }
  return null;
}

).hasMatch(discountDigits().replaceAll(',', '')));

    void setControllerAmount(TextEditingController? controller, double amount) {
      if (controller == null) return;
      final text = amount <= 0 ? '' : formatAmount(amount);
      controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }

    void setPaymentType(String type) {
      selectedPaymentType = type;
      for (final entry in controllers.entries) {
        if (entry.key != '__discount__') entry.value.clear();
      }
      if (type == 'Split') {
        splitModeNames
          ..clear()
          ..addAll([
            if (creditFlow) partialCreditName,
            if (!creditFlow && cashMode != null) cashMode.name,
          ]);
      }
      final target = type == creditPaymentType
          ? null
          : type == 'Split'
          ? (cashMode != null && splitModeNames.contains(cashMode.name)
              ? controllers[cashMode.name]
              : null)
          : controllers[type];
      if (target != null) {
        target.value = TextEditingValue(
          text: formatAmount(amountDue()),
          selection: TextSelection.collapsed(offset: formatAmount(amountDue()).length),
        );
      }
    }

    void recalculateCash() {
      if (selectedPaymentType != 'Split' || cashMode == null || creditFlow) return;
      final otherTotal = splitModeNames
          .where((name) => name != cashMode.name && name != partialCreditName)
          .fold<double>(
            0,
            (sum, name) => sum + _parseTender(controllers[name]?.text),
          ) + splitCreditAmount();
      setControllerAmount(
        controllers[cashMode.name],
        (amountDue() - otherTotal).clamp(0, double.infinity).toDouble(),
      );
    }

    void recalculateCredit() {
      if (!creditFlow || selectedPaymentType != 'Split') return;
      final paid = splitModeNames
          .where((name) => name != partialCreditName)
          .fold<double>(
            0,
            (sum, name) => sum + _parseTender(controllers[name]?.text),
          );
      setControllerAmount(
        creditAmountController,
        (amountDue() - paid).clamp(0, double.infinity).toDouble(),
      );
    }

    void recalculateSplit() {
      if (creditFlow) {
        recalculateCredit();
      } else {
        recalculateCash();
      }
    }

    if (selectedPaymentType.isNotEmpty) {
      setPaymentType(selectedPaymentType);
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: const Color(0xFFF7F9FC),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (sheetContext) => _PaymentControllerOwner(
        controllers: controllers,
        child: StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final visibleModes = <CashierPaymentMode>[];
            if (selectedPaymentType == 'Split') {
              for (final name in splitModeNames) {
                final mode = _findModeByName(tenderModes, name);
                if (mode != null) visibleModes.add(mode);
              }
            } else {
              final selectedMode = _findModeByName(
                tenderModes,
                selectedPaymentType,
              );
              if (selectedMode != null) visibleModes.add(selectedMode);
            }

            final tenders = <CashierPaymentTender>[];
            var totalTendered = 0.0;
            var nonCashTotal = 0.0;
            var cashTendered = 0.0;

            for (final mode in visibleModes) {
              final amount = _parseTender(controllers[mode.name]?.text);
              if (amount <= 0) continue;
              tenders.add(
                CashierPaymentTender(modeOfPayment: mode.name, amount: amount),
              );
              totalTendered += amount;
              if (offline ? mode.isCash : _isCashMode(mode.name)) {
                cashTendered += amount;
              } else {
                nonCashTotal += amount;
              }
            }

            final payable = amountDue();
            final creditAmount = selectedPaymentType == creditPaymentType
                ? payable
                : splitCreditAmount();
            final creditSelected = selectedPaymentType == creditPaymentType ||
                (selectedPaymentType == 'Split' &&
                    splitModeNames.contains(partialCreditName));
            final creditRemarkValid = offline || !creditSelected ||
                creditRemarkController.text.trim().isNotEmpty;
            final creditValid = creditAmount >= 0 &&
                creditAmount <= payable + 0.0001 &&
                (selectedPaymentType != 'Split' ||
                    !splitModeNames.contains(partialCreditName) ||
                    (creditAmount > 0.0001 && creditAmount < payable - 0.0001));
            final validDiscount = discountValid();
            final isFreeFoc = allFocOrder && bill.grandTotal.abs() <= 0.01 &&
                payable.abs() <= 0.01 && discountAmount() == 0;
            final remaining = totalTendered + creditAmount < payable
                ? payable - totalTendered - creditAmount
                : 0.0;
            final change = totalTendered + creditAmount > payable
                ? totalTendered + creditAmount - payable
                : 0.0;
            final nonCashOver = nonCashTotal + creditAmount > payable + 0.0001;
            final overWithoutCash = change > 0 && cashTendered <= 0;
            final canPay = isFreeFoc
                ? totalTendered <= 0.0001 && !busy
                : validDiscount && creditRemarkValid && creditValid &&
                    payable > 0 &&
                    (selectedPaymentType == creditPaymentType ||
                        (tenders.isNotEmpty && remaining <= 0.0001)) &&
                    !nonCashOver &&
                    !overWithoutCash &&
                    !busy;

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  20,
                  20,
                  20,
                  20 + MediaQuery.viewInsetsOf(sheetContext).bottom,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '${bill.customerName} · ${bill.salesOrder}',
                        style: Theme.of(sheetContext).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        offline ? 'Offline checkout · confirm actual receipt of funds before saving. Discounts require internet.' : 'Discount applies to the Draft Sales Invoice only.',
                        style: Theme.of(sheetContext).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      _AmountSummaryRow(
                        label: 'Original Total',
                        value: formatMoney(bill.grandTotal, bill.currency),
                      ),
                      const SizedBox(height: 10),
                      if (!offline) TextField(
                        controller: discountController,
                        enabled: !busy,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: const [ThousandsSeparatorInputFormatter()],
                        decoration: InputDecoration(
                          labelText: 'Discount Amount',
                          hintText: '0',
                          suffixText: bill.currency,
                          border: const OutlineInputBorder(),
                          errorText: validDiscount ? null : 'Discount must be less than Grand Total',
                        ),
                        onChanged: (_) => setSheetState(() {
                          if (selectedPaymentType == 'Split') {
                            recalculateSplit();
                          } else {
                            setPaymentType(selectedPaymentType);
                          }
                        }),
                      ),
                      const SizedBox(height: 8),
                      _AmountSummaryRow(label: 'Net Payable', value: formatMoney(payable, bill.currency), emphasize: true),
                      if (isFreeFoc) ...[
                        const SizedBox(height: 12),
                        const Text(
                          'All items are FOC. No payment is required.',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                      if (!isFreeFoc) ...[
                      const SizedBox(height: 20),
                      Text(
                        'Payment Type',
                        style: Theme.of(sheetContext).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (!creditFlow) ...tenderModes.map(
                            (mode) => ChoiceChip(
                              label: Text(mode.name),
                              selected: selectedPaymentType == mode.name,
                              onSelected: busy
                                  ? null
                                  : (_) => setSheetState(
                                      () => setPaymentType(mode.name),
                                    ),
                            ),
                          ),
                          if (creditFlow) ChoiceChip(
                            label: const Text('Full Credit'),
                            selected: selectedPaymentType == creditPaymentType,
                            onSelected: busy
                                ? null
                                : (_) => setSheetState(
                                    () => setPaymentType(creditPaymentType),
                                  ),
                          ),
                          if ((cashMode != null || offline) && (creditFlow ? tenderModes.isNotEmpty : tenderModes.length > 1))
                            ChoiceChip(
                              label: Text(creditFlow ? 'Partial Credit' : 'Split'),
                              selected: selectedPaymentType == 'Split',
                              onSelected: busy
                                  ? null
                                  : (_) => setSheetState(() {
                                      setPaymentType('Split');
                                      recalculateCredit();
                                    }),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (selectedPaymentType == 'Split') ...[
                        OutlinedButton.icon(
                          onPressed: busy ||
                                  (tenderModes.every(
                                    (mode) => splitModeNames.contains(mode.name),
                                  ) && splitModeNames.contains(partialCreditName))
                              ? null
                              : () async {
                                  final available = tenderModes
                                      .where(
                                        (mode) =>
                                            !splitModeNames.contains(mode.name),
                                      )
                                      .toList();
                                  final selected = await showModalBottomSheet<String>(
                                    context: sheetContext,
                                    builder: (context) => SafeArea(
                                      child: ListView(
                                        shrinkWrap: true,
                                        children: [
                                          for (final mode in available)
                                            ListTile(
                                              title: Text(mode.name),
                                              onTap: () => Navigator.pop(
                                                context,
                                                mode.name,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  );
                                  if (selected == null || !sheetContext.mounted) {
                                    return;
                                  }
                                  setSheetState(() {
                                    splitModeNames.add(selected);
                                    recalculateSplit();
                                  });
                                },
                          icon: const Icon(Icons.add),
                          label: const Text('Add Payment Method'),
                        ),
                        const SizedBox(height: 12),
                      ],
                      ...visibleModes.map((mode) {
                        final isSplit = selectedPaymentType == 'Split';
                        final isCash = isSplit && !creditFlow && mode.name == cashMode?.name;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: const Color(0xFFD5E0EF)),
                                  ),
                                  child: Row(
                                    children: [
                                      SizedBox(
                                        width: 92,
                                        child: Text(
                                          mode.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 14,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: TextField(
                                          controller: controllers[mode.name],
                                          enabled: !busy,
                                          readOnly: isCash,
                                          textAlign: TextAlign.end,
                                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                          inputFormatters: const [ThousandsSeparatorInputFormatter()],
                                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                                          decoration: InputDecoration(
                                            isDense: true,
                                            contentPadding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 14,
                                            ),
                                            hintText: '0',
                                            suffixText: bill.currency,
                                            filled: true,
                                            fillColor: isCash
                                                ? const Color(0xFFF0F5FC)
                                                : const Color(0xFFFFFFFF),
                                            border: OutlineInputBorder(
                                              borderRadius: BorderRadius.circular(9),
                                            ),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius: BorderRadius.circular(9),
                                              borderSide: const BorderSide(color: Color(0xFFBDCEE5)),
                                            ),
                                            focusedBorder: OutlineInputBorder(
                                              borderRadius: BorderRadius.circular(9),
                                              borderSide: const BorderSide(color: Color(0xFF1769C2), width: 2),
                                            ),
                                          ),
                                          onChanged: (_) => setSheetState(recalculateSplit),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (isSplit && !isCash) ...[
                                const SizedBox(width: 6),
                                IconButton(
                                  tooltip: 'Remove ${mode.name}',
                                  icon: const Icon(Icons.delete_outline, color: Color(0xFFD32F2F)),
                                  onPressed: busy ? null : () => setSheetState(() {
                                    splitModeNames.remove(mode.name);
                                    controllers[mode.name]?.clear();
                                    recalculateSplit();
                                  }),
                                ),
                              ],
                            ],
                          ),
                        );
                      }),
                      if (selectedPaymentType == 'Split' &&
                          splitModeNames.contains(partialCreditName)) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: const Color(0xFFD5E0EF)),
                                  ),
                                  child: Row(
                                    children: [
                                      const SizedBox(
                                        width: 92,
                                        child: Text(
                                          'Credit',
                                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: TextField(
                                          controller: creditAmountController,
                                          enabled: true,
                                           readOnly: true,
                                          textAlign: TextAlign.end,
                                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                          inputFormatters: const [ThousandsSeparatorInputFormatter()],
                                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                                          decoration: InputDecoration(
                                            hintText: '0',
                                            suffixText: bill.currency,
                                            isDense: true,
                                            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
                                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(9)),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius: BorderRadius.circular(9),
                                              borderSide: const BorderSide(color: Color(0xFFBDCEE5)),
                                            ),
                                            focusedBorder: OutlineInputBorder(
                                              borderRadius: BorderRadius.circular(9),
                                              borderSide: const BorderSide(color: Color(0xFF1769C2), width: 2),
                                            ),
                                          ),
                                          
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),

                            ],
                          ),
                        ),
                      ],
                      if (creditSelected && offline)
                        _AmountSummaryRow(label: 'Credit Customer', value: offlineCreditCustomer ?? ''),
                      if (creditSelected && !offline) ...[
                        const Padding(
                          padding: EdgeInsets.only(bottom: 6),
                          child: Text('Credit customer name / remark *',
                            style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                        TextField(
                          controller: creditRemarkController,
                          enabled: !busy,
                          decoration: InputDecoration(
                            labelText: 'Credit Remark (Required) *',
                            hintText: 'Enter the name of the person taking credit',
                            border: const OutlineInputBorder(),
                          ),
                          onChanged: (_) => setSheetState(() {}),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (selectedPaymentType == creditPaymentType)
                        _AmountSummaryRow(
                          label: 'Credit Outstanding',
                          value: formatMoney(payable, bill.currency),
                          emphasize: true,
                        ),
                      if (selectedPaymentType == 'Split' && creditAmount > 0)
                        _AmountSummaryRow(label: 'Credit Outstanding', value: formatMoney(creditAmount, bill.currency)),
                      ], // Hide payment and credit inputs for free FOC orders.
                      _AmountSummaryRow(
                        label: 'Total Tendered',
                        value: formatMoney(totalTendered, bill.currency),
                      ),
                      if (selectedPaymentType != creditPaymentType) ...[
                        _AmountSummaryRow(
                          label: 'Remaining',
                          value: formatMoney(remaining, bill.currency),
                        ),
                        _AmountSummaryRow(
                          label: 'Change',
                          value: formatMoney(change, bill.currency),
                          emphasize: change > 0,
                        ),
                      ],
                      if (nonCashOver)
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: Text(
                            'Non-cash payment cannot exceed the outstanding amount.',
                          ),
                        ),
                      if (overWithoutCash)
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: Text(
                            'Only Cash can include an amount that will be returned as change.',
                          ),
                        ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: !canPay
                            ? null
                            : () async {
                                setSheetState(() => busy = true);
                                try {
                                  if (offline) {
                                    final service = ref.read(offlinePaymentProvider.notifier);
                                    await service.recordSettlement(bill, tenders, tenderModes,
                                      creditCustomer: creditSelected ? offlineCreditCustomer : null,
                                      creditAmount: creditAmount);
                                    ref.invalidate(cashierBillingProvider);
                                    ref.invalidate(tablesProvider);
                                    ref.invalidate(waiterProgressProvider);
                                    if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(creditFlow
                                        ? 'Credit checkout recorded locally. Pending sync.'
                                        : 'Payment recorded locally. Pending sync · Change ${formatMoney(change, bill.currency)}')));
                                    }
                                    return;
                                  }
                                  await _ensureSyncedForPayment(bill);
                                  final result = await ref
                                      .read(cashierRepositoryProvider)
                                      .confirmPayment(
                                        salesOrder: bill.salesOrder,
                                        payments: isFreeFoc ? const [] : tenders,
                                        discountAmount: discountAmount(),
                                        paymentType: isFreeFoc
                                            ? 'Paid'
                                            : selectedPaymentType == creditPaymentType
                                            ? creditPaymentType
                                            : creditAmount > 0 ? 'Partial Credit' : 'Paid',
                                        creditAmount: isFreeFoc ? 0 : creditAmount,
                                        creditRemark: isFreeFoc ? '' : (creditSelected ? creditRemarkController.text.trim() : ''),
                                      );
                                  if (mounted) {
                                    setState(() {
                                      _retryPrintRequestIds.remove(
                                        result.salesOrder,
                                      );
                                    });
                                  }
                                  ref.invalidate(cashierBillingProvider);
                                  ref.invalidate(tablesProvider);
                                  ref.invalidate(waiterProgressProvider);
                                  ref.invalidate(waiterReadyProvider);
                                  if (sheetContext.mounted) {
                                    Navigator.of(sheetContext).pop();
                                  }
                                  if (context.mounted) {
                                    final printReceipt = await showDialog<bool>(
                                      context: context,
                                      builder: (dialogContext) => AlertDialog(
                                        title: const Text('Print receipt?'),
                                        content: const Text('Print the final receipt now?'),
                                        actions: [
                                          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('No')),
                                          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Yes, Print')),
                                        ],
                                      ),
                                    );
                                    if (printReceipt == true && context.mounted) {
                                      await _printBill(context: context, salesOrder: result.salesOrder);
                                    }
                                  }
                                  if (context.mounted) {
                                    final entries = result.paymentEntries.join(', ');
                                    final changeText = result.changeAmount > 0
                                        ? ' · Change ${formatMoney(result.changeAmount, bill.currency)}'
                                        : '';
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          isFreeFoc
                                              ? 'FOC order confirmed · No payment required'
                                              : entries.isNotEmpty
                                                  ? 'Payment completed · $entries$changeText'
                                              : creditSelected
                                                  ? 'Credit invoice submitted · Outstanding ${formatMoney(creditAmount, bill.currency)}'
                                                  : 'Payment completed$changeText',
                                        ),
                                      ),
                                    );
                                  }
                                } catch (error) {
                                  if (sheetContext.mounted) {
                                    setSheetState(() => busy = false);
                                    ScaffoldMessenger.of(
                                      sheetContext,
                                    ).showSnackBar(
                                      SnackBar(content: Text(error.toString())),
                                    );
                                  }
                                }
                              },
                        icon: busy
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.payments),
                        label: Text(
                          busy
                              ? 'Processing…'
                              : isFreeFoc
                                  ? 'Confirm FOC Order'
                                  : selectedPaymentType == creditPaymentType
                                      ? 'Confirm Credit'
                                      : 'Confirm Payment',
                        ),
                      ),
                    ],
                  ),
                ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PaymentControllerOwner extends StatefulWidget {
  const _PaymentControllerOwner({
    required this.controllers,
    required this.child,
  });

  final Map<String, TextEditingController> controllers;
  final Widget child;

  @override
  State<_PaymentControllerOwner> createState() => _PaymentControllerOwnerState();
}

class _PaymentControllerOwnerState extends State<_PaymentControllerOwner> {
  @override
  void dispose() {
    for (final controller in widget.controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _AmountSummaryRow extends StatelessWidget {
  const _AmountSummaryRow({
    required this.label,
    required this.value,
    this.emphasize = false,
  });

  final String label;
  final String value;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label),
          Text(
            value,
            style: emphasize ? Theme.of(context).textTheme.titleMedium : null,
          ),
        ],
      ),
    );
  }
}

const _billingCardColor = Color(0xFFE9F8EF);
const _openCardColor = Colors.white;
const _paymentGreen = Color(0xFF0B6B3A);
const _disabledBackground = Color(0xFFE2E8F0);
const _disabledForeground = Color(0xFF94A3B8);

class _BillCard extends StatefulWidget {
  const _BillCard({
    super.key,
    this.desktopDetails = false,
    required this.bill,
    required this.onPayment,
    required this.onCredit,
  });

  final bool desktopDetails;
  final CashierBill bill;
  final VoidCallback onPayment;
  final VoidCallback onCredit;

  @override
  State<_BillCard> createState() => _BillCardState();
}

class _BillCardState extends State<_BillCard> {
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _expanded = widget.desktopDetails;
  }

  @override
  Widget build(BuildContext context) {
    final bill = widget.bill;
    final isBilling = !bill.localPreview && (bill.restaurantStatus.trim().toLowerCase() == 'open' ||
        bill.restaurantStatus.trim().toLowerCase() == 'billing' ||
        bill.restaurantStatus.trim().toLowerCase() == 'payment pending');
    final cardColor = isBilling ? _billingCardColor : _openCardColor;
    const statusForeground = Color(0xFF0B6B3A);

    if (widget.desktopDetails) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: Text(bill.customerName, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
            const SizedBox(width: 8),
            Flexible(child: Tooltip(message: bill.salesOrder, child: Text(bill.salesOrder,
              maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 12, color: Color(0xFF153D69), fontWeight: FontWeight.w600)))),
          ]),
          const Divider(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(color: const Color(0xFFECF3FA), borderRadius: BorderRadius.circular(6)),
            child: Row(children: [
              const SizedBox(width: 48, child: Text('Qty', style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF153D69)))),
              Expanded(child: Text('Items (${bill.items.length})', style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF153D69)))),
              const Text('Amount', style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF153D69))),
            ]),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 4),
              children: [
                for (final item in bill.items)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 48, child: Text(formatQuantity(item.qty),
                          style: const TextStyle(color: Color(0xFF153D69), fontWeight: FontWeight.w700))),
                        Expanded(child: Text(item.itemName)),
                        const SizedBox(width: 8),
                        Text(formatMoney(item.amount, bill.currency), textAlign: TextAlign.right),
                      ],
                    ),
                  ),
                const Divider(height: 12),
                _AmountSummaryRow(label: 'Subtotal', value: formatMoney(bill.netTotal, bill.currency)),
                ...bill.taxes.map((tax) => _AmountSummaryRow(
                  label: tax.rate == 0 ? tax.description : '${tax.description} ${formatQuantity(tax.rate)}%',
                  value: formatMoney(tax.taxAmount, bill.currency),
                )),
              ],
            ),
          ),
          const Divider(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: const Color(0xFFEAF1F8), borderRadius: BorderRadius.circular(8)),
            child: _AmountSummaryRow(label: 'Grand Total', value: formatMoney(bill.grandTotal, bill.currency), emphasize: true),
          ),
          const SizedBox(height: 8),
          _actionButtons(isBilling),
        ],
      );
    }

    final orderDetails = InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: widget.desktopDetails ? null : () => setState(() => _expanded = !_expanded),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    bill.customerName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                if (!widget.desktopDetails) Icon(
                  _expanded ? Icons.expand_less : Icons.expand_more,
                  color: statusForeground,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Tooltip(
              message: bill.salesOrder,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFFE3EFFC),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  bill.salesOrder,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF153D69),
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: widget.desktopDetails ? Colors.white : cardColor,
      elevation: widget.desktopDetails ? 0 : null,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 570;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (compact) ...[
                  orderDetails,
                ] else
                  Row(
                    children: [
                      Expanded(child: orderDetails),
                      const SizedBox(width: 12),
                    ],
                  ),
                if (isBilling && !_expanded) ...[
                  const SizedBox(height: 10),
                  _actionButtons(isBilling),
                ],
                if (_expanded) ...[
                  const Divider(height: 24),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFECF3FA),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Items (${bill.items.length})',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF153D69),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...bill.items.map(
                    (item) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            constraints: const BoxConstraints(minWidth: 42),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFE3EFFC),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '${formatQuantity(item.qty)} ×',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Color(0xFF153D69),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: Text(item.itemName)),
                          const SizedBox(width: 8),
                          Text(formatMoney(item.amount, bill.currency)),
                        ],
                      ),
                    ),
                  ),
                  const Divider(height: 24),
                  _AmountSummaryRow(
                    label: 'Subtotal',
                    value: formatMoney(bill.netTotal, bill.currency),
                  ),
                  ...bill.taxes.map(
                    (tax) => _AmountSummaryRow(
                      label: tax.rate == 0
                          ? tax.description
                          : '${tax.description} ${formatQuantity(tax.rate)}%',
                      value: formatMoney(tax.taxAmount, bill.currency),
                    ),
                  ),
                  const SizedBox(height: 4),
                  _AmountSummaryRow(
                    label: 'Grand Total',
                    value: formatMoney(bill.grandTotal, bill.currency),
                    emphasize: true,
                  ),
                  const Divider(height: 24),
                  _actionButtons(isBilling),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _actionButtons(bool isBilling) {
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: _paymentGreen,
              foregroundColor: Colors.white,
              disabledBackgroundColor: _disabledBackground,
              disabledForegroundColor: _disabledForeground,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: !widget.bill.cashRecorded && (isBilling || (widget.bill.localPreview && widget.bill.offlineCashEligible)) ? widget.onPayment : null,
            icon: const Icon(Icons.point_of_sale),
            label: Text(widget.bill.cashRecorded ? 'Recorded' : widget.bill.localPreview && widget.bill.offlineCashEligible ? 'Pay Offline' : 'Pay'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFC62828),
              foregroundColor: Colors.white,
              disabledBackgroundColor: _disabledBackground,
              disabledForegroundColor: _disabledForeground,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: !widget.bill.cashRecorded && (isBilling || (widget.bill.localPreview && widget.bill.offlineCashEligible)) ? widget.onCredit : null,
            icon: const Icon(Icons.credit_score),
            label: Text(widget.bill.localPreview ? 'Credit Offline' : 'Credit'),
          ),
        ),
      ],
    );
  }
}

double _parseTender(String? value) {
  return double.tryParse((value ?? '').replaceAll(',', '').trim()) ?? 0;
}

bool _isCashMode(String mode) => mode.trim().toLowerCase() == 'cash';

CashierPaymentMode? _findModeByName(
  List<CashierPaymentMode> modes,
  String name,
) {
  final wanted = name.trim().toLowerCase();
  for (final mode in modes) {
    if (mode.name.trim().toLowerCase() == wanted) return mode;
  }
  return null;
}

