import 'dart:convert';

import '../../../core/network/api_client.dart';
import '../../cart/domain/cart_controller.dart';
import '../domain/order_result.dart';
import '../../printing/data/local_print_service.dart';

class OrdersRepository {
  const OrdersRepository(this._apiClient, {this.localPrint});
  final LocalPrintService? localPrint;

  final ApiClient _apiClient;

  Future<OrderResult> createOrder(CartState cart, {bool allowOffline = false, String waiter = ''}) async {
    final customer = cart.customer;
    if (customer == null || customer.isEmpty) {
      throw StateError('Customer/table is missing from the cart.');
    }
    final payments = await _apiClient.pendingPayments();
    for (final raw in payments.values) {
      final payment = jsonDecode(raw) as Map;
      if (payment['customer'] == customer) {
        throw StateError('Cash already received for this table. Wait for payment sync.');
      }
    }
    if (cart.lines.isEmpty) {
      throw StateError('Cart is empty.');
    }

    final clientOrderId = cart.clientOrderId;
    if (clientOrderId == null || clientOrderId.isEmpty) {
      throw StateError('Client Order ID is missing from the cart.');
    }

    final payload = <String, dynamic>{
      'customer': customer,
      'client_order_id': clientOrderId,
      'items': jsonEncode(
        cart.lines
            .map(
              (line) => {
                'item_code': line.item.itemCode,
                'qty': line.qty,
                'uom': line.item.uom,
                'foc': line.foc ? 1 : 0,
                'parcel': line.parcel ? 1 : 0,
                if (line.kitchenNote.isNotEmpty)
                  'kitchen_note': line.kitchenNote,
              },
            )
            .toList(),
      ),
    };
    if (cart.roomChargeItemCode != null) {
      payload['room_charge_item'] = cart.roomChargeItemCode;
    }
    if (cart.session != null && cart.session!.isNotEmpty) {
      payload['session'] = cart.session;
    }
    if (cart.remarks.isNotEmpty) {
      payload['remarks'] = cart.remarks;
    }

    if (allowOffline && !await _apiClient.canReachServer()) {
      String? predecessor;
      if ((payload['session']?.toString() ?? '').isEmpty) {
        final known = await _apiClient.knownTableSession(customer);
        final session = known?['session']?.toString() ?? '';
        if (session.isNotEmpty) {
          payload['session'] = session;
        }
        if ((payload['session']?.toString() ?? '').isEmpty) {
          final pending = await _apiClient.pendingOrders();
          final earlier = <MapEntry<String, String>>[];
          for (final entry in pending.entries) {
            final record = jsonDecode(entry.value) as Map;
            final previous = record['payload'] as Map;
            if (previous['customer'] == customer) earlier.add(entry);
          }
          earlier.sort((a, b) => (jsonDecode(b.value)['created_at'] as String)
              .compareTo(jsonDecode(a.value)['created_at'] as String));
          if (earlier.isNotEmpty) {
            final previous = jsonDecode(earlier.first.value) as Map;
            final previousPayload = previous['payload'] as Map;
            final session = previousPayload['session']?.toString() ?? '';
            if (session.isNotEmpty) {
              payload['session'] = session;
            } else {
              predecessor = earlier.first.key;
            }
          }
        }
      }
      final createdAt = DateTime.now().toUtc().toIso8601String();
      Map<String, dynamic>? printPlan;
      String printSummary = 'Pending sync — not sent to kitchen.';
      final service = localPrint;
      if (service != null) {
        try {
          final config = await service.load();
          printPlan = service.planKitchen(cart, config, waiter: waiter, createdAt: createdAt);
          if (config.enabled && printPlan == null) {
            printSummary = 'No local print: missing counter mapping or room order. Print after ERPNext sync.';
          }
        } catch (_) {
          printSummary = 'Local printer configuration unavailable. Print after ERPNext sync.';
        }
      }
      await _apiClient.saveOfflineOrder(clientOrderId, {
        'payload': payload,
        'predecessor': ?predecessor,
        'created_at': createdAt,
        if (printPlan != null) 'local_print_plan': printPlan,
        'estimated_total': cart.grandTotal,
        'display_items': cart.lines.map((line) => {
          'item_code': line.item.itemCode,
          'item_name': line.item.itemName,
          'qty': line.qty,
          'rate': line.foc ? 0 : line.item.rate,
          'amount': line.amount,
          'uom': line.item.uom,
          'foc': line.foc ? 1 : 0,
          'parcel': line.parcel ? 1 : 0,
          'kitchen_note': line.kitchenNote,
        }).toList(),
        'status': 'pending',
      });
      if (printPlan != null && service != null) {
        try { printSummary = await service.dispatch(printPlan); }
        catch (_) { printSummary = 'Local print not confirmed. Open Offline Orders to retry/check.'; }
      }
      return OrderResult(
        salesOrder: '', session: '', grandTotal: cart.grandTotal,
        preparationSummary: printSummary, duplicate: false,
      );
    }

    final data = await _apiClient.postMethod(
      'bcn_mobile_create_order',
      data: payload,
    );
    if (data is! Map) {
      throw StateError('Invalid response from Create Order API');
    }
    var body = Map<String, dynamic>.from(data);
    // Handle nested Frappe API Server Script return envelopes.
    for (var i = 0; i < 5; i++) {
      if ((body['sales_order']?.toString().trim() ?? '').isNotEmpty) {
        break;
      }
      final nested = body['message'] ?? body['data'] ?? body['result'];
      if (nested is! Map) break;
      body = Map<String, dynamic>.from(nested);
    }
    final name = body['sales_order']?.toString().trim() ?? '';
    if (name.isEmpty) {
      final fields = body.keys.join(', ');
      throw StateError(
        'Create Order API response missing sales_order (fields: $fields). '
        'Check ERPNext Sales Orders for this table before retrying.',
      );
    }
    if (allowOffline) {
      try {
        await _apiClient.rememberTableSession(customer, name, observedAt: DateTime.now().toUtc());
        await _apiClient.getMethod('bcn_waiter_order_progress');
      } catch (_) {
        // The order is already confirmed; cache refresh must not fail it.
      }
    }
    return OrderResult.fromJson(body);
  }
}
