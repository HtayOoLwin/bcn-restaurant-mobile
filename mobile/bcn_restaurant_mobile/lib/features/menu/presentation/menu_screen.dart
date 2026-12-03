import '../../../core/router/app_router.dart' show DesktopConnectionStatus;
import '../../../core/layout/adaptive_orientation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_config.dart';
import '../../../core/formatters/amount_format.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../cart/domain/cart_controller.dart';
import '../../cart/presentation/cart_screen.dart';
import '../../waiter/presentation/waiter_tables_screen.dart';
import '../../waiter/domain/table_models.dart';
import '../data/menu_repository.dart';
import '../domain/menu_models.dart';

final menuRepositoryProvider = Provider<MenuRepository>(
  (ref) => MenuRepository(ref.watch(apiClientProvider)),
);

final menuProvider = FutureProvider<MenuResponse>(
  (ref) => ref.watch(menuRepositoryProvider).getMenu(),
);

class MenuScreen extends ConsumerStatefulWidget {
  const MenuScreen({super.key, required this.customer});

  final String customer;

  @override
  ConsumerState<MenuScreen> createState() => _MenuScreenState();
}

class _MenuScreenState extends ConsumerState<MenuScreen> {
  String _selectedCategory = 'All';
  bool _desktopList = false;
  String _searchQuery = '';
  final _searchController = TextEditingController();

  Future<void> _selectRoomCharge(List<MenuItemModel> items) async {
    final roomItems = items.where((item) =>
        item.itemGroup.trim().toLowerCase() == 'room charges' &&
        !item.isStockItem).toList();
    if (roomItems.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No items found in Room Charges item group.')),
      );
      return;
    }
    final selected = await showDialog<MenuItemModel>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Select Room Charges Item'),
        content: SizedBox(
          width: double.maxFinite,
          height: 330,
          child: ListView(
            shrinkWrap: true,
            children: roomItems.map((item) =>
              ListTile(
                title: Text(item.itemName),
                subtitle: Text('${item.itemCode} · ${formatMoney(item.rate, item.currency)} / ${item.uom}'),
                onTap: () => Navigator.pop(dialogContext, item),
              ),
            ).toList(),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel'))],
      ),
    );
    if (selected == null || !mounted) return;
    final current = ref.read(cartProvider);
    ref.read(cartProvider.notifier).setOrderContext(customer: widget.customer,
      session: current.customer == widget.customer ? current.session : null);
    ref.read(cartProvider.notifier).selectRoomCharge(selected);

  }

  Future<void> _showTransferTable() async {
    final order = ref.read(cartProvider);
    final salesOrder = (order.session ?? '').trim();
    if (salesOrder.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please open an existing order before transferring its table.')),
      );
      return;
    }
    if (order.lines.isNotEmpty) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Unsaved cart items'),
          content: const Text(
            'There are items in your cart that have not been placed. '
            'Transferring the table will clear these unsaved items. Continue?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Continue'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }

    final candidatesFuture = ref.read(tablesRepositoryProvider)
        .getTransferCandidates(widget.customer);
    var query = '';
    RestaurantTableModel? selectedTable;
    var transferring = false;

    final desktopTransfer = Theme.of(context).platform == TargetPlatform.windows;
    Widget transferBuilder(BuildContext sheetContext) => StatefulBuilder(
        builder: (sheetContext, updateSheet) {
          return PopScope(
            canPop: !transferring,
            child: SizedBox(
            width: desktopTransfer ? 720 : null,
            height: MediaQuery.sizeOf(sheetContext).height * (desktopTransfer ? 0.68 : 0.72),
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, desktopTransfer ? 16 : 4, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.swap_horiz_rounded, color: Color(0xFF009F90)),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('Table Transfer',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: transferring ? null : () => Navigator.pop(sheetContext),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  Text('From: ${widget.customer}',
                      style: const TextStyle(color: Color(0xFF617B94))),
                  const SizedBox(height: 12),
                  TextField(
                    enabled: !transferring,
                    decoration: InputDecoration(
                      hintText: 'Search destination table...',
                      prefixIcon: const Icon(Icons.search),
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onChanged: (value) => updateSheet(() {
                      query = value.trim().toLowerCase();
                      selectedTable = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                  Row(children: [
                    const Expanded(child: Text('Available tables only',
                      style: TextStyle(fontWeight: FontWeight.w700))),
                    if (desktopTransfer && selectedTable != null)
                      Flexible(child: Text('To: ${selectedTable!.customerName}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xFF147B60), fontWeight: FontWeight.w700))),
                  ]),
                  const SizedBox(height: 8),
                  Expanded(
                    child: FutureBuilder<List<RestaurantTableModel>>(
                      future: candidatesFuture,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState != ConnectionState.done) {
                          return const Center(child: CircularProgressIndicator());
                        }
                        if (snapshot.hasError) {
                          return Center(child: Text('Unable to load available tables: ${snapshot.error}', textAlign: TextAlign.center));
                        }
                        final tables = (snapshot.data ?? const <RestaurantTableModel>[])
                          .where((table) =>
                            table.customerName.toLowerCase().contains(query) ||
                            table.customer.toLowerCase().contains(query))
                          .toList();
                        if (tables.isEmpty) {
                          return const Center(child: Text('No available tables found.'));
                        }
                        return GridView.builder(
                          itemCount: tables.length,
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: desktopTransfer ? 5 : 3,
                            mainAxisExtent: desktopTransfer ? 80 : null,
                            crossAxisSpacing: 9,
                            mainAxisSpacing: 9,
                            childAspectRatio: 0.95,
                          ),
                          itemBuilder: (context, index) {
                            final table = tables[index];
                            final isSelected = selectedTable?.customer == table.customer;
                            return InkWell(
                              onTap: transferring ? null : () =>
                                  updateSheet(() => selectedTable = table),
                              borderRadius: BorderRadius.circular(14),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: isSelected && desktopTransfer
                                      ? const Color(0xFFCCEBDD)
                                      : const Color(0xFFE7F8EE),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: isSelected
                                        ? const Color(0xFF008EAD)
                                        : const Color(0xFFC2E9D1),
                                    width: isSelected ? 2 : 1,
                                  ),
                                ),
                                padding: const EdgeInsets.all(5),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      isSelected ? Icons.check_circle : Icons.table_restaurant_outlined,
                                      color: const Color(0xFF147B60),
                                    ),
                                    const SizedBox(height: 5),
                                    Text(table.customerName,
                                      maxLines: 2,
                                      textAlign: TextAlign.center,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12,
                                        fontWeight: FontWeight.w700)),
                                    const Text('Available',
                                      style: TextStyle(fontSize: 11, color: Color(0xFF147B60))),
                                  ],
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(child: OutlinedButton(
                        onPressed: transferring ? null : () => Navigator.pop(sheetContext),
                        child: const Text('Cancel'),
                      )),
                      const SizedBox(width: 10),
                      Expanded(child: FilledButton(
                        onPressed: selectedTable == null || transferring
                            ? null
                            : () async {
                                final destination = selectedTable!;
                                final confirmed = await showDialog<bool>(
                                  context: sheetContext,
                                  builder: (dialogContext) => AlertDialog(
                                    title: const Text('Confirm Table Transfer'),
                                    content: Text('Are you sure you want to transfer ${widget.customer} to ${destination.customerName}?'),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(dialogContext, false),
                                        child: const Text('Cancel'),
                                      ),
                                      FilledButton(
                                        onPressed: () => Navigator.pop(dialogContext, true),
                                        child: const Text('Confirm Transfer'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed != true || !mounted || !sheetContext.mounted) return;
                                updateSheet(() => transferring = true);
                                try {
                                  await ref.read(tablesRepositoryProvider).transferTable(
                                    salesOrder: salesOrder,
                                    fromCustomer: widget.customer,
                                    toCustomer: destination.customer,
                                  );
                                  ref.read(cartProvider.notifier).clear();
                                  ref.invalidate(tablesProvider(''));
                                  ref.invalidate(tablesProvider(destination.customerGroup));
                                  if (!mounted || !sheetContext.mounted) return;
                                  Navigator.pop(sheetContext);

                                  // Show a dedicated success screen before
                                  // returning to the tables dashboard.
                                  await showDialog<void>(
                                    context: context,
                                    barrierDismissible: false,
                                    builder: (successContext) => PopScope(
                                      canPop: false,
                                      child: Dialog.fullscreen(
                                        child: SafeArea(
                                          child: Padding(
                                            padding: const EdgeInsets.all(24),
                                            child: Column(
                                              mainAxisAlignment: MainAxisAlignment.center,
                                              children: [
                                                Container(
                                                  width: 104,
                                                  height: 104,
                                                  decoration: const BoxDecoration(
                                                    color: Color(0xFFE4F8EF),
                                                    shape: BoxShape.circle,
                                                  ),
                                                  child: const Icon(
                                                    Icons.check_circle_rounded,
                                                    size: 70,
                                                    color: Color(0xFF159766),
                                                  ),
                                                ),
                                                const SizedBox(height: 24),
                                                const Text(
                                                  'Table Transferred Successfully!',
                                                  textAlign: TextAlign.center,
                                                  style: TextStyle(
                                                    fontSize: 23,
                                                    fontWeight: FontWeight.w800,
                                                    color: Color(0xFF153956),
                                                  ),
                                                ),
                                                const SizedBox(height: 12),
                                                Text(
                                                  '${widget.customer}  →  ${destination.customerName}',
                                                  textAlign: TextAlign.center,
                                                  style: const TextStyle(
                                                    fontSize: 19,
                                                    fontWeight: FontWeight.w700,
                                                    color: Color(0xFF159766),
                                                  ),
                                                ),
                                                const SizedBox(height: 10),
                                                const Text(
                                                  'Your order has been moved to the new table.',
                                                  textAlign: TextAlign.center,
                                                  style: TextStyle(color: Color(0xFF617B94)),
                                                ),
                                                const SizedBox(height: 36),
                                                SizedBox(
                                                  width: double.infinity,
                                                  child: FilledButton.icon(
                                                    onPressed: () => Navigator.pop(successContext),
                                                    icon: const Icon(Icons.dashboard_outlined),
                                                    label: const Text('Back to Dashboard'),
                                                    style: FilledButton.styleFrom(
                                                      backgroundColor: const Color(0xFF00A99A),
                                                      foregroundColor: Colors.white,
                                                      padding: const EdgeInsets.symmetric(vertical: 15),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                  if (mounted) context.go('/tables');
                                } catch (error) {
                                  if (!mounted || !sheetContext.mounted) return;
                                  updateSheet(() => transferring = false);
                                  await showDialog<void>(
                                    context: sheetContext,
                                    builder: (dialogContext) => AlertDialog(
                                      title: const Text('Cannot transfer table'),
                                      content: Text(error.toString()),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(dialogContext),
                                          child: const Text('OK'),
                                        ),
                                      ],
                                    ),
                                  );
                                }
                              },
                        child: transferring
                            ? const SizedBox(height: 18, width: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                            : const Text('Transfer'),
                      )),
                    ],
                  ),
                ],
              ),
            ),
          ));
        },
      );
    if (desktopTransfer) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => Dialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          clipBehavior: Clip.antiAlias,
          child: transferBuilder(dialogContext),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        useSafeArea: true,
        builder: transferBuilder,
      );
    }
  }

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.invalidate(menuProvider);
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final menu = ref.watch(menuProvider);
    final cart = ref.watch(cartProvider);
    final colorScheme = Theme.of(context).colorScheme;

    final windowWidth = MediaQuery.sizeOf(context).width;
    final desktop = usesWideRestaurantLayout(context);
    final compactTablet = usesCompactTabletLayout(context);
    final fullToolbar = desktop && !compactTablet;
    final inlineCart = desktop && windowWidth >= (compactTablet ? 960 : 1200);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: fullToolbar ? 64 : 105,
        titleSpacing: 0,
        title: fullToolbar ? Text(widget.customer, style: const TextStyle(fontWeight: FontWeight.w800)) : Padding(
          padding: const EdgeInsets.only(right: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.customer,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 20),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => _showTransferTable(),
                      icon: const Icon(Icons.swap_horiz_rounded, size: 17),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('Table Transfer'),
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF00A99A),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 10),
                        shape: const StadiumBorder(),
                        textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: menu.asData == null
                          ? null
                          : () => _selectRoomCharge(menu.asData!.value.items),
                      icon: const Icon(Icons.meeting_room_outlined, size: 17),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('Room Charges'),
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFED9418),
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: const Color(0xFFB7A186),
                        disabledForegroundColor: Colors.white70,
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 10),
                        shape: const StadiumBorder(),
                        textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: fullToolbar ? [
          const DesktopConnectionStatus(),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF008C80), foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
            onPressed: _showTransferTable,
            icon: const Icon(Icons.swap_horiz, size: 20),
            label: const Text('Table Transfer', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 8),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFFFC04D), foregroundColor: const Color(0xFF503000), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
            onPressed: menu.asData == null ? null : () => _selectRoomCharge(menu.asData!.value.items),
            icon: const Icon(Icons.meeting_room_outlined, size: 20),
            label: const Text('Room Charges', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 12),
        ] : compactTablet ? const [DesktopConnectionStatus()] : null,
      ),
      body: menu.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(error.toString(), textAlign: TextAlign.center),
          ),
        ),
        data: (response) {
          final categories = <String>['All', ...response.groups];
          final normalizedQuery = _searchQuery.trim().toLowerCase();
          final visibleItems = response.items.where((item) {
            final matchesCategory =
                _selectedCategory == 'All' ||
                item.itemGroup == _selectedCategory;
            final matchesSearch =
                normalizedQuery.isEmpty ||
                item.itemName.toLowerCase().contains(normalizedQuery) ||
                item.itemCode.toLowerCase().contains(normalizedQuery);
            return matchesCategory && matchesSearch;
          }).toList();

          if (desktop) {
            return LayoutBuilder(builder: (context, constraints) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: compactTablet ? 112 : 146,
                    child: Material(
                      color: Colors.white,
                      child: ListView(
                        padding: const EdgeInsets.all(8),
                        children: [
                          const Padding(padding: EdgeInsets.all(8), child: Text('Categories', style: TextStyle(fontWeight: FontWeight.w800))),
                          for (final category in categories)
                            ListTile(
                              dense: true,
                              selected: _selectedCategory == category,
                              selectedTileColor: const Color(0xFF1E5E96),
                              tileColor: const Color(0xFFF0F4F9),
                              selectedColor: Colors.white,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              title: Text(category, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                              trailing: Text('${response.items.where((item) => category == 'All' || item.itemGroup == category).length}', style: const TextStyle(fontSize: 11)),
                              onTap: () => setState(() => _selectedCategory = category),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(child: Column(children: [
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          Expanded(child: TextField(
                            controller: _searchController,
                            decoration: const InputDecoration(hintText: 'Search menu items', prefixIcon: Icon(Icons.search), isDense: true),
                            onChanged: (value) => setState(() => _searchQuery = value),
                          )),
                          const SizedBox(width: 6),
                          IconButton(isSelected: !_desktopList, tooltip: 'Grid view', onPressed: () => setState(() => _desktopList = false), icon: const Icon(Icons.grid_view), selectedIcon: const Icon(Icons.grid_view, color: Color(0xFF1E5E96))),
                          IconButton(isSelected: _desktopList, tooltip: 'List view', onPressed: () => setState(() => _desktopList = true), icon: const Icon(Icons.view_list_outlined), selectedIcon: const Icon(Icons.view_list, color: Color(0xFF1E5E96))),
                        ],
                      ),
                    ),
                    Expanded(child: visibleItems.isEmpty
                      ? const Center(child: Text('No matching items.'))
                      : LayoutBuilder(builder: (context, grid) {
                          final columns = ((grid.maxWidth - 12) / 172).floor().clamp(1, 6).toInt();
                          if (_desktopList) {
                            return ListView.separated(
                              padding: const EdgeInsets.all(8),
                              itemCount: visibleItems.length,
                              separatorBuilder: (context, index) => const SizedBox(height: 6),
                              itemBuilder: (context, index) => _MenuItemCard(key: ValueKey(visibleItems[index].itemCode), item: visibleItems[index]),
                            );
                          }
                          return GridView.builder(
                            padding: const EdgeInsets.all(10),
                            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: columns, mainAxisExtent: 244, crossAxisSpacing: 8, mainAxisSpacing: 8),
                            itemCount: visibleItems.length,
                            itemBuilder: (context, index) => _MenuItemCard(
                              key: ValueKey(visibleItems[index].itemCode), item: visibleItems[index], compact: true),
                          );
                        })),
                  ])),
                  if (inlineCart) ...[
                    const VerticalDivider(width: 1),
                    SizedBox(width: compactTablet ? 280 : 310, child: const CartScreen(embedded: true)),
                  ],
                ],
              );
            });
          }
          return Column(
            children: [
              Container(
                color: Colors.white,
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: TextField(
                  controller: _searchController,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search menu items',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _searchQuery.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.clear_rounded),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _searchQuery = '');
                            },
                          ),
                    isDense: true,
                  ),
                  onChanged: (value) => setState(() => _searchQuery = value),
                ),
              ),
              Container(
                width: double.infinity,
                color: Colors.white,
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final category in categories) ...[
                        ChoiceChip(
                          label: Text(category),
                          selected: _selectedCategory == category,
                          showCheckmark: false,
                          selectedColor: colorScheme.primary,
                          backgroundColor: const Color(0xFFEAF1F8),
                          side: BorderSide.none,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          labelStyle: TextStyle(
                            color: _selectedCategory == category
                                ? Colors.white
                                : const Color(0xFF173A5E),
                            fontWeight: FontWeight.w700,
                          ),
                          onSelected: (_) =>
                              setState(() => _selectedCategory = category),
                        ),
                        const SizedBox(width: 8),
                      ],
                    ],
                  ),
                ),
              ),
              Expanded(
                child: visibleItems.isEmpty
                    ? Center(
                        child: Text(
                          normalizedQuery.isEmpty
                              ? 'No items in this category.'
                              : 'No matching items.',
                          style: const TextStyle(color: Color(0xFF66829D)),
                        ),
                      )
                    : ListView.separated(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 110),
                        itemCount: visibleItems.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 9),
                        itemBuilder: (context, index) =>
                            _MenuItemCard(
                              key: ValueKey(visibleItems[index].itemCode),
                              item: visibleItems[index],
                            ),
                      ),
              ),
            ],
          );
        },
      ),
      bottomNavigationBar: inlineCart ? null : SafeArea(
        top: false,
        child: Container(
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: FilledButton(
            onPressed: cart.lines.isEmpty
                ? null
                : () async {
                    await context.push('/cart');
                    if (!mounted) return;
                    ref.invalidate(menuProvider);
                  },
            child: Row(
              children: [
                const Icon(Icons.shopping_cart_outlined),
                const SizedBox(width: 10),
                const Text(
                  'View Cart',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                ),
                if (cart.lines.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      formatQuantity(cart.totalQty),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
                const Spacer(),
                Text(
                  formatAmount(cart.grandTotal),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right_rounded),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuItemCard extends ConsumerStatefulWidget {
  const _MenuItemCard({super.key, required this.item, this.compact = false});
  final bool compact;

  final MenuItemModel item;

  @override
  ConsumerState<_MenuItemCard> createState() => _MenuItemCardState();
}

class _MenuItemCardState extends ConsumerState<_MenuItemCard> {
  String? _selectedUom;
  bool _foc = false;
  bool _parcel = false;

  void _setVariant(MenuItemModel item, {bool? foc, bool? parcel}) {
    final nextFoc = foc ?? _foc;
    final nextParcel = parcel ?? _parcel;
    final selected = item.availableUoms.firstWhere(
      (option) => option.uom == (_selectedUom ?? item.uom),
      orElse: () => item.availableUoms.first,
    );
    ref.read(cartProvider.notifier).changeVariant(
      item.withUom(selected),
      fromFoc: _foc,
      fromParcel: _parcel,
      toFoc: nextFoc,
      toParcel: nextParcel,
    );
    setState(() {
      _foc = nextFoc;
      _parcel = nextParcel;
    });
  }

  @override
  void didUpdateWidget(covariant _MenuItemCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.itemCode != widget.item.itemCode) {
      _selectedUom = null;
      _foc = false;
      _parcel = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final imageUri = AppConfig.resolveAssetUrl(item.image);
    final cart = ref.watch(cartProvider);
    final options = item.availableUoms;
    final hasMultipleUoms = options.length > 1;
    final selected = options.firstWhere(
      (option) => option.uom == (_selectedUom ?? item.uom),
      orElse: () => options.first,
    );
    final selectedItem = item.withUom(selected);
    final quantity = cart.lines
        .where((line) =>
            line.item.itemCode == item.itemCode &&
            line.item.uom == selected.uom && line.foc == _foc && line.parcel == _parcel)
        .fold<double>(0, (sum, line) => sum + line.qty);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(widget.compact ? 12 : 18),
        border: Border.all(color: widget.compact && quantity > 0 ? const Color(0xFF1E5E96) : const Color(0xFFDCE7F1)),
      ),
      padding: EdgeInsets.all(widget.compact ? 8 : 10),
      child: Column(
        children: [
          if (widget.compact)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 72,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: ColoredBox(
                        color: const Color(0xFFF7F9FC),
                        child: imageUri.hasScheme
                            ? Image.network(imageUri.toString(), fit: BoxFit.contain,
                                errorBuilder: (_, _, _) => const Icon(Icons.restaurant_menu, size: 24, color: Color(0xFF5E7D9C)))
                            : const Icon(Icons.restaurant_menu, size: 24, color: Color(0xFF5E7D9C)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    height: 34,
                    child: Tooltip(message: item.itemName, child: Text(item.itemName, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12, height: 1.3))),
                  ),
                  SizedBox(
                    height: 16,
                    child: Text('${formatMoney(_foc ? 0 : selected.rate, item.currency)} / ${selected.uom}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF173A5E))),
                  ),
                  Container(
                    height: 32,
                    margin: const EdgeInsets.only(bottom: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0F4F9),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(children: [
                      const Text('UOM', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Color(0xFF315F8E))),
                      const SizedBox(width: 6),
                      Expanded(
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            isExpanded: true,
                            isDense: true,
                            value: selected.uom,
                            style: const TextStyle(fontSize: 12, color: Color(0xFF173A5E), fontWeight: FontWeight.w600),
                            items: [
                              for (final option in options)
                                DropdownMenuItem(value: option.uom, child: Text(option.uom, overflow: TextOverflow.ellipsis)),
                            ],
                            onChanged: hasMultipleUoms ? (value) {
                              if (value != null) {
                                setState(() => _selectedUom = value);
                              }
                            } : null,
                          ),
                        ),
                      ),
                    ]),
                  ),
                  if (item.itemGroup.trim().toLowerCase() != 'room charges')
                    Row(children: [
                      Expanded(child: _compactVariant('FOC', _foc, const Color(0xFFC62828), () => _setVariant(item, foc: !_foc))),
                      const SizedBox(width: 4),
                      Expanded(child: _compactVariant('Parcel', _parcel, const Color(0xFF18834B), () => _setVariant(item, parcel: !_parcel))),
                    ]),
                  const Spacer(),
                  _QuantityControl(item: selectedItem, quantity: quantity, foc: _foc, parcel: _parcel, compact: true),
                ],
              ),
            )
          else Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  width: 74,
                  height: 74,
                  color: const Color(0xFFEAF1F8),
                  child: imageUri.hasScheme
                      ? Image.network(
                          imageUri.toString(),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const Icon(
                            Icons.restaurant_menu_rounded,
                            size: 34,
                            color: Color(0xFF5E7D9C),
                          ),
                        )
                      : const Icon(
                          Icons.restaurant_menu_rounded,
                          size: 34,
                          color: Color(0xFF5E7D9C),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.itemName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: const Color(0xFF102F4F),
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      item.itemGroup,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: const Color(0xFF66829D),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${formatMoney(selected.rate, item.currency)} / ${selected.uom}',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: const Color(0xFF173A5E),
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (!hasMultipleUoms)
                _QuantityControl(item: selectedItem, quantity: quantity, foc: _foc, parcel: _parcel)
              else
                SizedBox(
                  width: 132,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _QuantityControl(item: selectedItem, quantity: quantity, foc: _foc, parcel: _parcel),
                      const SizedBox(height: 6),
                      DropdownButtonFormField<String>(
                    key: ValueKey('${item.itemCode}-${selected.uom}'),
                    initialValue: selected.uom,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'UOM',
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    items: [
                      for (final option in options)
                        DropdownMenuItem(
                          value: option.uom,
                          child: Text(
                            option.uom,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                        onChanged: (value) {
                          if (value != null) {
                            setState(() => _selectedUom = value);
                          }
                        },
                      ),
                    ],
                  ),
                ),
            ],
          ),
          if (!widget.compact && item.itemGroup.trim().toLowerCase() != 'room charges') ...[
            const SizedBox(height: 8),
            Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              FilterChip(
                label: Text('FOC', style: TextStyle(
                  color: _foc ? Colors.white : const Color(0xFF3F4853),
                  fontWeight: FontWeight.w700,
                )),
                selected: _foc,
                showCheckmark: false,
                selectedColor: const Color(0xFFE53935),
                backgroundColor: Colors.white,
                side: BorderSide(
                  color: _foc ? const Color(0xFFE53935) : const Color(0xFFC9CED6),
                ),
                avatar: Icon(Icons.card_giftcard_outlined, size: 17,
                  color: _foc ? Colors.white : const Color(0xFF38658B)),
                onSelected: (value) => _setVariant(item, foc: value),
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Parcel', style: TextStyle(
                  color: _parcel ? Colors.white : const Color(0xFF3F4853),
                  fontWeight: FontWeight.w700,
                )),
                selected: _parcel,
                showCheckmark: false,
                selectedColor: const Color(0xFF009E58),
                backgroundColor: Colors.white,
                side: BorderSide(
                  color: _parcel ? const Color(0xFF009E58) : const Color(0xFFC9CED6),
                ),
                avatar: Icon(Icons.shopping_bag_outlined, size: 17,
                  color: _parcel ? Colors.white : const Color(0xFF38658B)),
                onSelected: (value) => _setVariant(item, parcel: value),
              ),
              if (_foc) ...[
                const SizedBox(width: 8),
                const Text('0 MMK', style: TextStyle(color: Colors.red, fontWeight: FontWeight.w700)),
              ],
            ]),
          ],
        ],
      ),
    );
  }
}

Widget _compactVariant(String label, bool selected, Color color, VoidCallback onTap) {
  return Material(
    color: selected ? color : const Color(0xFFF0F4F9),
    borderRadius: BorderRadius.circular(6),
    child: InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: selected ? Colors.white : const Color(0xFF315F8E))),
      ),
    ),
  );
}

class _QuantityControl extends ConsumerWidget {
  const _QuantityControl({required this.item, required this.quantity, required this.foc, required this.parcel, this.compact = false});

  final bool compact;

  final MenuItemModel item;
  final double quantity;
  final bool foc;
  final bool parcel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final windows = Theme.of(context).platform == TargetPlatform.windows;
    final primary = windows ? const Color(0xFF15803D) : Theme.of(context).colorScheme.primary;

    if (compact) {
      final controller = ref.read(cartProvider.notifier);
      return SizedBox(
        height: 30,
        child: Material(
          color: quantity > 0 ? const Color(0xFFE3EFFC) : const Color(0xFFF0F4F9),
          borderRadius: BorderRadius.circular(7),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              SizedBox(
                width: 30,
                height: 30,
                child: Material(
                  color: quantity > 0 ? const Color(0xFFC62828) : const Color(0xFFF4DADA),
                  child: IconButton(
                  tooltip: 'Decrease',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: quantity <= 0 ? null : () => controller.decrement(item.itemCode, uom: item.uom, foc: foc, parcel: parcel),
                  icon: Icon(Icons.remove, size: 17, color: quantity > 0 ? Colors.white : const Color(0xFFB77A7A)),
                ),
                ),
              ),
              Expanded(child: Center(child: Text(formatQuantity(quantity), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF173A5E))))),
              SizedBox(
                width: 30,
                height: 30,
                child: Material(
                  color: const Color(0xFF15803D),
                  child: IconButton(
                    tooltip: 'Add',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () => controller.add(item, foc: foc, parcel: parcel),
                    icon: const Icon(Icons.add, color: Colors.white, size: 17),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (quantity <= 0) {
      return IconButton.filled(
        tooltip: 'Add',
        style: IconButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: Colors.white,
        ),
        onPressed: () => ref.read(cartProvider.notifier).add(item, foc: foc, parcel: parcel),
        icon: const Icon(Icons.add_rounded),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.filledTonal(
          visualDensity: VisualDensity.compact,
          tooltip: 'Decrease',
          style: windows ? IconButton.styleFrom(backgroundColor: const Color(0xFFC62828), foregroundColor: Colors.white) : null,
          onPressed: () =>
              ref.read(cartProvider.notifier).decrement(item.itemCode, uom: item.uom, foc: foc, parcel: parcel),
          icon: const Icon(Icons.remove_rounded),
        ),
        SizedBox(
          width: 28,
          child: Text(
            formatQuantity(quantity),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: const Color(0xFF102F4F),
            ),
          ),
        ),
        IconButton.filled(
          visualDensity: VisualDensity.compact,
          tooltip: 'Increase',
          style: IconButton.styleFrom(
            backgroundColor: primary,
            foregroundColor: Colors.white,
          ),
          onPressed: () => ref.read(cartProvider.notifier).add(item, foc: foc, parcel: parcel),
          icon: const Icon(Icons.add_rounded),
        ),
      ],
    );
  }
}
