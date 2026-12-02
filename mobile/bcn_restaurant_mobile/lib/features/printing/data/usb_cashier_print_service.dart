import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'edge_receipt_renderer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/api_client.dart';
import '../../../core/storage/session_storage.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../cashier/domain/cashier_models.dart';

final usbCashierPrintProvider = Provider<UsbCashierPrintService>((ref) =>
    UsbCashierPrintService(ref.watch(sessionStorageProvider), ref.watch(apiClientProvider)));

class UsbCashierConfig {
  const UsbCashierConfig({this.printer = 'APC307-9616', this.dots = 576, this.hybrid = true, this.autoCut = true});
  final String printer;
  final int dots;
  final bool hybrid;
  final bool autoCut;
}

class UsbCashierPrintService {
  UsbCashierPrintService(this.storage, this.api);
  final SessionStorage storage;
  final ApiClient api;
  static final Set<String> _busy = {};
  static const _key = 'usb-cashier-config-v1';

  Future<UsbCashierConfig> load() async {
    final raw = await storage.readDeviceSetting(_key);
    if (raw == null) return const UsbCashierConfig();
    final data = jsonDecode(raw) as Map;
    return UsbCashierConfig(printer: data['printer'].toString(),
        dots: data['dots'] == 384 ? 384 : 576, hybrid: data['hybrid'] != false, autoCut: data['auto_cut'] != false);
  }

  Future<void> save(UsbCashierConfig config) async {
    if (config.printer.trim().isEmpty || ![384, 576].contains(config.dots)) {
      throw const FormatException('Choose a printer and width.');
    }
    await storage.writeDeviceSetting(_key, jsonEncode({
      'printer': config.printer.trim(), 'dots': config.dots, 'hybrid': config.hybrid, 'auto_cut': config.autoCut,
    }));
  }

  Future<List<String>> printers() async {
    if (!Platform.isWindows) return [];
    final result = await Process.run('powershell.exe', [
      '-NoProfile', '-NonInteractive', '-Command',
      r'$ErrorActionPreference="Stop"; Get-Printer | Where-Object {$_.PortName -match "^USB[0-9]+$"} | Select-Object -ExpandProperty Name',
    ]).timeout(const Duration(seconds: 15), onTimeout: () {
      throw StateError('Windows USB printer detection timed out.');
    });
    if (result.exitCode != 0) throw StateError(result.stderr.toString());
    return result.stdout.toString().split(RegExp(r'\r?\n'))
        .map((name) => name.trim()).where((name) => name.isNotEmpty).toList();
  }

  Future<int> testPrint(UsbCashierConfig config) async => _send(config,
      await _encode(['BCN RESTAURANT', 'APC307 USB RAW TEST',
        '--------------------------------', 'Item A       5,000', 'Item B       3,000',
        'TOTAL        8,000', 'END OF RECEIPT'], config.dots));

  Future<int> testRasterPrint(UsbCashierConfig config) async {
    final data = await _stage('Render Myanmar test', () => _encode([
      'BCN RASTER TEST', 'မြန်မာစာ စမ်းသပ်ခြင်း',
      'Item A  5,000 MMK', 'END OF RASTER TEST',
    ], config.dots).timeout(const Duration(seconds: 30)));
    debugPrint('USB_RECEIPT raster test bytes: ${data.length}');
    return _stage('Send Myanmar test to Windows', () => _send(config, data));
  }

  Future<T> _stage<T>(String name, Future<T> Function() action) async {
    final timer = Stopwatch()..start();
    debugPrint('USB_RECEIPT START $name');
    try {
      final value = await action();
      debugPrint('USB_RECEIPT OK $name');
      return value;
    } catch (error) {
      debugPrint('USB_RECEIPT FAILED $name: $error');
      throw StateError('$name: $error');
    } finally {
      debugPrint('USB_PRINT PERF $name: ${timer.elapsedMilliseconds} ms');
    }
  }

  Future<int> printDraftOrder(String order) async {
    final total = Stopwatch()..start();
    if (!Platform.isWindows) throw UnsupportedError('Windows USB printing only.');
    if (!_busy.add(order)) throw StateError('Another print request is running for this order.');
    try {
      final data = await _stage('Fetch draft Sales Order print format', () =>
          api.postMethod('bcn_cashier_draft_print_data', data: {'sales_order': order})
              .timeout(const Duration(seconds: 30)));
      if (data is! Map || data['sales_order'] != order || data['docstatus'] != 0 ||
          (data['print_html']?.toString().trim() ?? '').isEmpty) {
        throw StateError('Invalid draft Sales Order print response.');
      }
      final config = await load().timeout(const Duration(seconds: 15));
      debugPrint('USB_DRAFT POS Profile format: ${data['print_format']}');
      final bytes = await _stage('Render draft Sales Order', () => EdgeReceiptRenderer.render(
        html: data['print_html'].toString(), style: data['print_style']?.toString() ?? '',
        dots: config.dots, reprint: false).timeout(const Duration(seconds: 90)));
      // The RAW worker validates the selected USB queue immediately before dispatch.
      // Avoid a second PowerShell/Get-Printer process on every receipt.
      // Draft bills can be explicitly printed again; never mark the final receipt as printed.
      return await _stage('Send draft bill to Windows', () => _send(config, bytes));
    } finally {
      _busy.remove(order);
      debugPrint('USB_PRINT PERF draft total: ${total.elapsedMilliseconds} ms');
    }
  }

  Future<int> printOnline(String order, {String? expectedInvoice, bool reprint = false}) async {
    final total = Stopwatch()..start();
    try {
    final config = await load().timeout(const Duration(seconds: 15));
    final data = await _stage('Fetch submitted invoice', () =>
        api.postMethod('bcn_cashier_receipt_data', data: {'sales_order': order, 'include_print_format': config.hybrid ? '1' : '0'})
            .timeout(const Duration(seconds: 30)));
    if (data is! Map || data['sales_order'] != order ||
        (data['sales_invoice']?.toString() ?? '').isEmpty ||
        (expectedInvoice != null && data['sales_invoice'] != expectedInvoice)) {
      throw StateError('Invalid submitted invoice response.');
    }
    if (config.hybrid) {
      final html = data['print_html']?.toString() ?? '';
      if (html.trim().isEmpty) {
        throw StateError('ERPNext receipt format missing. Update bcn_cashier_receipt_data or choose Local in USB settings.');
      }
      debugPrint('USB_RECEIPT POS Profile format: ${data['print_format']}');
      return await _print(order, const [], reprint: reprint, html: html,
          style: data['print_style']?.toString() ?? '', resolvedConfig: config);
    }
    return await _print(order, [
      if (reprint) 'REPRINT',
      _clean(data['company']), 'SALES RECEIPT',
      'Invoice: ${_clean(data['sales_invoice'])}',
      'Order: ${_clean(order)}',
      'Customer: ${_clean(data['customer'])}',
      'Date: ${_clean(data['posting_date'])}',
      '--------------------------------',
      for (final item in data['items'] as List) ...[
        _clean(item['item_name']),
        _item(item['qty'], item['uom'], item['rate'], item['amount']),
      ],
      '--------------------------------',
      'Net total: ${_number(data['net_total'])}',
      'Taxes / charges: ${_number(data['total_taxes_and_charges'])}',
      if (_number(data['discount_amount']) != '0')
        'Invoice discount: ${_number(data['discount_amount'])}',
      'TOTAL: ${_number(data['total'])} ${_clean(data['currency'])}',
      'Outstanding: ${_number(data['outstanding_amount'])}',
      'Thank You!',
    ], reprint: reprint, resolvedConfig: config);
    } finally {
      debugPrint('USB_PRINT PERF online total: ${total.elapsedMilliseconds} ms');
    }
  }

  Future<int> printOffline(CashierBill bill, List<CashierPaymentTender> tenders,
      {required double credit, required double change, String? creditCustomer}) =>
      _print(bill.salesOrder, [
        'RESTAURANT RECEIPT', 'OFFLINE - PENDING SYNC',
        'Order: ${_clean(bill.salesOrder)}',
        'Customer: ${_clean(bill.customerName)}',
        if (creditCustomer != null) 'Credit customer: ${_clean(creditCustomer)}',
        'Date: ${DateTime.now().toLocal()}',
        '--------------------------------',
        for (final item in bill.items) ...[
          _clean(item.itemName), _item(item.qty, item.uom, item.rate, item.amount),
        ],
        '--------------------------------',
        'Net total: ${_number(bill.netTotal)}',
        'Taxes / charges: ${_number(bill.totalTaxesAndCharges)}',
        'TOTAL: ${_number(bill.grandTotal)} ${_clean(bill.currency)}',
        for (final tender in tenders)
          '${_clean(tender.modeOfPayment)}: ${_number(tender.amount)}',
        if (credit > 0) 'Credit: ${_number(credit)}',
        if (change > 0) 'Change: ${_number(change)}',
        'Thank You!',
      ]);

  static String _clean(Object? value) => (value?.toString() ?? '')
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ');
  static String _number(Object? value) {
    final n = num.tryParse(value.toString()) ?? 0;
    return n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(2);
  }
  static String _item(Object? qty, Object? uom, Object? rate, Object? amount) =>
      '${_number(qty)} ${_clean(uom)} x ${_number(rate)} = ${_number(amount)}';

  Future<int> _print(String order, List<String> lines, {bool reprint = false, String? html, String style = '', UsbCashierConfig? resolvedConfig}) async {
    if (!_busy.add(order)) {
      throw StateError('Another receipt request for this order is still running. '
          'Wait for its result and check the Windows print queue before reprinting.');
    }
    try {
      final key = 'usb-receipt-v1:$order';
      if (!reprint && await _stage('Read print guard', () => storage.readOffline(key).timeout(const Duration(seconds: 15))) != null) {
        throw StateError('Receipt was previously sent or outcome is unknown. Check the queue before explicit Reprint.');
      }
      final UsbCashierConfig config = resolvedConfig ??
          await _stage<UsbCashierConfig>('Load printer settings',
              () => load().timeout(const Duration(seconds: 15)));
      final data = await _stage('Render receipt', () => (html == null ? _encode(lines, config.dots) : EdgeReceiptRenderer.render(html: html, style: style, dots: config.dots, reprint: reprint)).timeout(
        const Duration(seconds: 90),
        onTimeout: () => throw StateError('Receipt rendering timed out before printing.'),
      ));
      debugPrint('USB_RECEIPT payload bytes: ${data.length}');
      // The RAW worker validates the selected USB queue immediately before dispatch.
      // Avoid a second PowerShell/Get-Printer process on every receipt.
      // Persist before dispatch; a timeout or restart must not auto-reprint.
      if (!reprint) {
        await _stage('Save print guard', () => storage.writeOffline(key, 'dispatching').timeout(const Duration(seconds: 15)));
      }
      final job = await _stage('Send RAW receipt to Windows', () => _send(config, data));
      debugPrint('USB_RECEIPT Windows job: $job');
      if (!reprint) {
        await _stage('Save spool result', () => storage.writeOffline(key, 'spooled:$job').timeout(const Duration(seconds: 15)));
      }
      return job;
    } finally {
      _busy.remove(order);
    }
  }

  static Future<Uint8List> _encode(List<String> lines, int width) async {
    final bytes = BytesBuilder(copy: false)..add([27, 64]);
    for (final line in lines) {
      if (line.codeUnits.every((c) => c >= 32 && c <= 126)) {
        final columns = width == 384 ? 32 : 48;
        for (var start = 0; start < line.length; start += columns) {
          final end = (start + columns).clamp(0, line.length).toInt();
          bytes.add(ascii.encode(line.substring(start, end)));
          bytes.addByte(10);
        }
        if (line.isEmpty) bytes.addByte(10);
      } else {
        final painter = TextPainter(
          text: TextSpan(text: line, style: const TextStyle(
            color: Colors.black, fontSize: 24,
            fontFamilyFallback: ['Myanmar Text', 'Noto Sans Myanmar'])),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: width.toDouble() - 16);
        final height = painter.height.ceil() + 8;
        if (height > 2048) {
          painter.dispose();
          throw StateError('Receipt line is too long.');
        }
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawColor(Colors.white, BlendMode.src);
        painter.paint(canvas, const Offset(8, 4));
        final picture = recorder.endRecording();
        final image = picture.toImageSync(width, height);
        try {
          final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba)
              .timeout(const Duration(seconds: 10));
          if (pixels == null) throw StateError('Cannot render receipt.');
          final stride = width ~/ 8;
          final raster = Uint8List(stride * height);
          for (var y = 0; y < height; y++) {
            for (var x = 0; x < width; x++) {
              final i = (y * width + x) * 4;
              if (pixels.getUint8(i) + pixels.getUint8(i+1) + pixels.getUint8(i+2) < 384) {
                raster[y * stride + x ~/ 8] |= 128 >> (x % 8);
              }
            }
          }
          bytes.add([29, 118, 48, 0, stride & 255, stride >> 8,
            height & 255, height >> 8]);
          bytes.add(raster);
          bytes.addByte(10);
        } finally {
          image.dispose();
          picture.dispose();
          painter.dispose();
        }
      }
    }
    bytes.add([27, 100, 5]);
    return bytes.takeBytes();
  }

  Future<int> _send(UsbCashierConfig config, Uint8List data) async {
    if (!Platform.isWindows) throw UnsupportedError('Windows USB printing only.');
    final payload = config.autoCut
        ? (BytesBuilder(copy: false)..add(data)..add([29, 86, 66, 0])).takeBytes()
        : data;
    debugPrint('USB_RECEIPT auto cutter: ${config.autoCut}');
    return _enqueueRaw(config.printer, payload);
  }

  static Future<void> _rawTail = Future<void>.value();
  static Process? _rawWorker;
  static StreamIterator<String>? _rawReplies;
  static Timer? _rawIdle;

  static Future<int> _enqueueRaw(String printer, Uint8List payload) {
    final result = _rawTail.then((_) => _dispatchRaw(printer, payload));
    _rawTail = result.then<void>((_) {}, onError: (Object e, StackTrace st) {});
    return result;
  }

  static Future<void> _stopRaw() async {
    _rawIdle?.cancel();
    final worker = _rawWorker;
    final replies = _rawReplies;
    _rawWorker = null;
    _rawReplies = null;
    worker?.kill();
    if (replies != null) await replies.cancel();
  }

  static Future<String> _reply(Duration timeout) async {
    final replies = _rawReplies!;
    if (!await replies.moveNext().timeout(timeout)) {
      throw StateError('USB print worker exited.');
    }
    return replies.current;
  }

  static Future<int> _dispatchRaw(String printer, Uint8List payload) async {
    _rawIdle?.cancel();
    final directory = await Directory.systemTemp.createTemp('bcn-usb-');
    try {
      if (_rawWorker == null) {
        final timer = Stopwatch()..start();
        final scriptBytes = ByteData(_rawScript.length * 2);
        for (var i = 0; i < _rawScript.length; i++) {
          scriptBytes.setUint16(i * 2, _rawScript.codeUnitAt(i), Endian.little);
        }
        final worker = await Process.start('powershell.exe', [
          '-NoProfile', '-NonInteractive', '-EncodedCommand',
          base64Encode(scriptBytes.buffer.asUint8List()),
        ]);
        _rawWorker = worker;
        _rawReplies = StreamIterator(worker.stdout.transform(utf8.decoder).transform(const LineSplitter()));
        unawaited(worker.stderr.drain<void>());
        if (await _reply(const Duration(seconds: 20)) != 'READY') {
          throw StateError('USB print worker did not initialize.');
        }
        debugPrint('USB_PRINT PERF RAW worker startup: ${timer.elapsedMilliseconds} ms');
      } else {
        debugPrint('USB_PRINT PERF RAW worker reused');
      }
      final request = File('${directory.path}${Platform.pathSeparator}request.json');
      await request.writeAsString(jsonEncode({
        'printer': printer, 'data': base64Encode(payload),
      }), flush: true);
      // Only the short file path crosses stdin, never the receipt bitmap.
      _rawWorker!.stdin.writeln(base64Encode(utf8.encode(request.path)));
      await _rawWorker!.stdin.flush().timeout(const Duration(seconds: 5));
      final response = jsonDecode(await _reply(const Duration(seconds: 45))) as Map;
      final job = response['job'];
      if (job is! int || job <= 0) {
        throw StateError('USB print not confirmed: ${response['error']}');
      }
      return job;
    } catch (_) {
      await _stopRaw();
      rethrow; // Never automatically resend a possibly accepted receipt.
    } finally {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException catch (error) {
        debugPrint('USB_RECEIPT temporary file cleanup: $error');
      }
      if (_rawWorker != null) {
        _rawIdle = Timer(const Duration(minutes: 2), () {
          _rawTail = _rawTail.then((_) => _stopRaw());
        });
      }
    }
  }

  static const _rawScript = r'''
$ErrorActionPreference = 'Stop'
try {
  [Console]::InputEncoding = [System.Text.Encoding]::UTF8
  [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
  Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.ComponentModel;
public static class BcnRawPrinter {
 [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
 public class DocInfo {
  public string name = "BCN Cashier Receipt";
  public string output = null;
  public string type = "RAW";
 }
 [DllImport("winspool.drv", EntryPoint="OpenPrinterW", CharSet=CharSet.Unicode, SetLastError=true)]
 static extern bool OpenPrinter(string name, out IntPtr h, IntPtr defaults);
 [DllImport("winspool.drv", EntryPoint="StartDocPrinterW", CharSet=CharSet.Unicode, SetLastError=true)]
 static extern int StartDocPrinter(IntPtr h, int level, [In] DocInfo info);
 [DllImport("winspool.drv", SetLastError=true)] static extern bool StartPagePrinter(IntPtr h);
 [DllImport("winspool.drv", SetLastError=true)] static extern bool WritePrinter(IntPtr h, byte[] data, int size, out int written);
 [DllImport("winspool.drv", SetLastError=true)] static extern bool EndPagePrinter(IntPtr h);
 [DllImport("winspool.drv", SetLastError=true)] static extern bool EndDocPrinter(IntPtr h);
 [DllImport("winspool.drv", SetLastError=true)] static extern bool AbortPrinter(IntPtr h);
 [DllImport("winspool.drv", SetLastError=true)] static extern bool ClosePrinter(IntPtr h);
 public static int Print(string name, byte[] data) {
  IntPtr h;
  if (!OpenPrinter(name, out h, IntPtr.Zero)) throw new Win32Exception();
  bool active = false;
  try {
   int job = StartDocPrinter(h, 1, new DocInfo());
   if (job == 0) throw new Win32Exception();
   active = true;
   if (!StartPagePrinter(h)) throw new Win32Exception();
   int written;
   if (!WritePrinter(h, data, data.Length, out written)) throw new Win32Exception();
   if (written != data.Length) throw new Exception("Incomplete RAW write");
   if (!EndPagePrinter(h)) throw new Win32Exception();
   if (!EndDocPrinter(h)) throw new Win32Exception();
   active = false;
   return job;
  } finally {
   if (active) AbortPrinter(h);
   ClosePrinter(h);
  }
 }
}
"@
  [Console]::WriteLine('READY')
  while ($null -ne ($line = [Console]::ReadLine())) {
    try {
      $path = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($line))
      $request = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
      $queue = Get-Printer -Name ([string]$request.printer)
      if ($queue.PortName -notmatch '^USB[0-9]+
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  exit 1
}
''';
}
) { throw 'Select a USB printer queue.' }
      $job = [BcnRawPrinter]::Print([string]$request.printer, [Convert]::FromBase64String([string]$request.data))
      [Console]::WriteLine((@{job=$job} | ConvertTo-Json -Compress))
    } catch {
      [Console]::WriteLine((@{error=$_.Exception.Message} | ConvertTo-Json -Compress))
    }
  }
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  exit 1
}
''';
}
