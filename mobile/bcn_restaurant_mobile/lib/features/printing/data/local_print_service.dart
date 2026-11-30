import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/storage/session_storage.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../cart/domain/cart_controller.dart';

final localPrintProvider = Provider<LocalPrintService>(
  (ref) => LocalPrintService(ref.watch(sessionStorageProvider)),
);

class LocalPrintConfig {
  const LocalPrintConfig(this.url, this.token, this.enabled);
  final String url;
  final String token;
  final bool enabled;

  static String validateUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null || uri.scheme != 'http' || !uri.hasPort ||
        uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const FormatException('Enter a local HTTP IP and port.');
    }
    final parts = uri.host.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((n) => n == null || n < 0 || n > 255)) {
      throw const FormatException('Use a private IPv4 address.');
    }
    final a = parts[0]!, b = parts[1]!;
    if (!(a == 127 || a == 10 || (a == 192 && b == 168) ||
        (a == 172 && b >= 16 && b <= 31))) {
      throw const FormatException('Only private LAN or loopback IPs are allowed.');
    }
    return uri.origin;
  }
}

class LocalPrintService {
  LocalPrintService(this.storage);
  final SessionStorage storage;
  Future<LocalPrintConfig> load() async {
    final raw = await storage.readOffline('local-print-config-v1');
    if (raw == null) return const LocalPrintConfig('http://127.0.0.1:8080', '', false);
    final data = jsonDecode(raw) as Map;
    return LocalPrintConfig(data['url'].toString(), data['token'].toString(), data['enabled'] == true);
  }
  Future<void> save(LocalPrintConfig config) async {
    final url = LocalPrintConfig.validateUrl(config.url);
    if (config.enabled && config.token.trim().isEmpty) {
      throw const FormatException('Bearer token required.');
    }
    await storage.writeOffline('local-print-config-v1', jsonEncode({
      'url': url, 'token': config.token.trim(), 'enabled': config.enabled,
    }));
  }
  Future<Map<String, dynamic>> _request(LocalPrintConfig config, String path,
      {Map<String, dynamic>? body}) async {
    if (config.token.trim().isEmpty) throw StateError('Printer token required.');
    final dio = Dio(BaseOptions(
      baseUrl: LocalPrintConfig.validateUrl(config.url),
      connectTimeout: const Duration(seconds: 3),
      receiveTimeout: const Duration(seconds: 6),
      sendTimeout: const Duration(seconds: 6),
      followRedirects: false,
      headers: {'Authorization': 'Bearer ${config.token.trim()}'},
      contentType: Headers.jsonContentType,
    ));
    try {
      final response = body == null ? await dio.get<dynamic>(path)
          : await dio.post<dynamic>(path, data: jsonEncode(body));
      if (response.data is! Map) throw StateError('Invalid printer response.');
      return Map<String, dynamic>.from(response.data as Map);
    } on DioException catch (error) {
      throw StateError('Local printer request failed (${error.response?.statusCode ?? error.type.name}).');
    } finally {
      dio.close(force: true);
    }
  }
  Future<List<String>> test(LocalPrintConfig config) async {
    final health = await _request(config, '/health');
    if (health['ready'] != true || health['version'] != 1) throw StateError('Printer not ready.');
    final response = await _request(config, '/printers');
    return (response['printers'] as List).map((e) => e.toString()).toList();
  }

  // Freeze the complete print payload before sending it. Do not guess
  // routing for old menu snapshots which lack the kitchen counter field.
  Map<String, dynamic>? planKitchen(CartState cart, LocalPrintConfig config,
      {required String waiter, required String createdAt}) {
    if (!config.enabled || cart.roomChargeItemCode != null ||
        cart.lines.any((l) => l.item.itemGroup.trim().toLowerCase() == 'room charges' ||
            (l.item.kitchenCounter ?? '').trim().isEmpty ||
            (l.item.printerName ?? '').trim().isEmpty)) {
      return null;
    }
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final line in cart.lines) {
      final counter = line.item.kitchenCounter!.trim();
      final printer = line.item.printerName!.trim();
      (groups[printer] ??= []).add({
        'kitchen_counter': counter,
        'item_code': line.item.itemCode, 'item_name': line.item.itemName,
        'qty': line.qty, 'uom': line.item.uom, 'foc': line.foc ? 1 : 0,
        'parcel': line.parcel ? 1 : 0, 'kitchen_note': line.kitchenNote,
      });
    }
    final printers = groups.keys.toList()..sort();
    return {
      'routing_version': 3,
      'url': LocalPrintConfig.validateUrl(config.url),
      'jobs': [
        for (var i = 0; i < printers.length; i++) {
          'request_id': 'offline-kitchen:${cart.clientOrderId}:$i',
          'print_type': 'kitchen_order', 'printer_name': printers[i],
          'table_number': cart.customer, 'sales_order': cart.clientOrderId,
          'waiter_name': waiter, 'order_datetime': createdAt,
          'items': groups[printers[i]], 'order_note': cart.remarks,
        },
      ],
    };
  }

  Future<LocalPrintConfig> _originalConfig(Map plan) async {
    final config = await load();
    if (LocalPrintConfig.validateUrl(config.url) != plan['url']) {
      throw StateError('Restore original printer URL before retry or sync.');
    }
    return config;
  }
  Future<String> dispatch(Map plan) async {
    final config = await _originalConfig(plan);
    final statuses = <String>[];
    for (final raw in plan['jobs'] as List) {
      final job = Map<String, dynamic>.from(raw as Map);
      final response = await _request(config, '/print', body: job);
      final status = response['status']?.toString() ?? '';
      if (response['request_id'] != job['request_id'] ||
          !['Pending', 'Processing', 'Printed', 'Unknown'].contains(status)) {
        throw StateError('Invalid print response.');
      }
      statuses.add('${job['printer_name']}: $status');
    }
    return statuses.join('\n');
  }
  Future<void> requirePrinted(Map plan) async {
    final config = await _originalConfig(plan);
    final jobs = plan['jobs'] as List;
    if (jobs.isEmpty) throw StateError('Empty local print plan.');
    for (final raw in jobs) {
      final job = raw as Map;
      final id = job['request_id'].toString();
      final response = await _request(config,
          '/print/status?request_id=${Uri.encodeQueryComponent(id)}');
      if (response['request_id'] != id || response['status'] != 'Printed') {
        throw StateError('${job['printer_name']}: print ${response['status']} — review before sync.');
      }
    }
  }
}
