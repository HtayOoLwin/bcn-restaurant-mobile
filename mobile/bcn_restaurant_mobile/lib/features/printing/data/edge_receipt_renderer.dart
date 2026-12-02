import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../../core/config/app_config.dart';

/// Renders trusted, server-generated receipt HTML in an isolated Edge profile.
/// The browser never receives the ERPNext login cookie.
class EdgeReceiptRenderer {
  static Future<void> _tail = Future<void>.value();
  static Directory? _browserRoot;
  static Process? _browser;
  static Timer? _idle;

  static Future<void> _stop() async {
    _idle?.cancel();
    final browser = _browser;
    final root = _browserRoot;
    _browser = null;
    _browserRoot = null;
    browser?.kill();
    if (root != null) {
      try { await root.delete(recursive: true); } on FileSystemException {
        // Edge may still be releasing the profile.
      }
    }
  }

  static Future<Uint8List> render({required String html, required String style,
      required int dots, required bool reprint}) {
    final result = _tail.then((_) => _render(html: html, style: style, dots: dots, reprint: reprint));
    _tail = result.then<void>((_) {}, onError: (Object e, StackTrace st) {});
    return result;
  }

  static Future<Uint8List> _render({required String html, required String style,
      required int dots, required bool reprint}) async {
    final timer = Stopwatch()..start();
    var previousMs = 0;
    void mark(String stage) {
      final now = timer.elapsedMilliseconds;
      debugPrint('USB_PRINT PERF Edge $stage: ${now - previousMs} ms');
      previousMs = now;
    }
    final root = await Directory.systemTemp.createTemp('bcn-edge-receipt-');
    _idle?.cancel();
    WebSocket? socket;
    StreamIterator<dynamic>? messages;
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final candidates = [
        for (final variable in ['ProgramFiles(x86)', 'ProgramFiles', 'LOCALAPPDATA'])
          if (Platform.environment[variable] != null)
            '${Platform.environment[variable]}\\Microsoft\\Edge\\Application\\msedge.exe',
      ];
      final edge = candidates.where((path) => File(path).existsSync()).firstOrNull;
      if (edge == null) {
        throw StateError('Microsoft Edge is required for Hybrid printing. Use Local mode if unavailable.');
      }
      final file = File('${root.path}\\receipt.html');
      final base = const HtmlEscape().convert('${AppConfig.baseUrl}/');
      final origin = const HtmlEscape().convert(Uri.parse(AppConfig.baseUrl).origin);
      final banner = reprint ? '<div style="font-weight:bold;text-align:center">REPRINT</div>' : '';
      await file.writeAsString('''<!doctype html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline' $origin; img-src data: $origin; font-src data: $origin; script-src 'none'; base-uri $origin; form-action 'none'">
<base href="$base"><style>$style</style>
<style>html,body{margin:0!important;padding:0!important;background:white!important;}
.print-format{margin:0!important;min-height:0!important;height:auto!important;box-shadow:none!important;}
html,body,.print-format,.receipt{color:#000!important;}
.receipt td,.receipt th,.receipt div,.receipt span{color:#000!important;}
</style></head><body>$banner$html</body></html>''', flush: true);
      mark('prepare HTML');
      if (_browser == null) {
      final browserRoot = await Directory.systemTemp.createTemp('bcn-edge-worker-');
      _browserRoot = browserRoot;
      final profile = '${browserRoot.path}\\profile';
      final worker = await Process.start(edge, [
        '--headless=new', '--disable-gpu', '--no-first-run',
        '--no-default-browser-check', '--disable-extensions',
        '--remote-debugging-port=0', '--remote-debugging-address=127.0.0.1',
        '--user-data-dir=$profile', 'about:blank',
      ]);
      _browser = worker;
      unawaited(worker.stdout.drain<void>());
      unawaited(worker.stderr.drain<void>());
      } else {
        debugPrint('USB_PRINT PERF Edge worker reused');
      }
      final portFile = File('${_browserRoot!.path}\\profile\\DevToolsActivePort');
      final deadline = DateTime.now().add(const Duration(seconds: 12));
      while (!portFile.existsSync() || portFile.lengthSync() == 0) {
        if (DateTime.now().isAfter(deadline)) {
          throw StateError('Edge receipt renderer did not start.');
        }
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      final port = int.parse((await portFile.readAsLines()).first);
      final request = await http.getUrl(Uri.parse('http://127.0.0.1:$port/json/list'));
      final response = await request.close().timeout(const Duration(seconds: 5));
      final targets = jsonDecode(await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 5))) as List;
      final page = targets.whereType<Map>().firstWhere((row) => row['type'] == 'page');
      final ws = await WebSocket.connect(page['webSocketDebuggerUrl'].toString()).timeout(const Duration(seconds: 5));
      socket = ws;
      final iterator = StreamIterator<dynamic>(ws);
      messages = iterator;
      var id = 0;
      Future<Map> command(String method, [Map<String, dynamic> params = const {}]) async {
        final requestId = ++id;
        ws.add(jsonEncode({'id': requestId, 'method': method, 'params': params}));
        while (await iterator.moveNext().timeout(const Duration(seconds: 12))) {
          final event = jsonDecode(iterator.current as String) as Map;
          if (event['id'] != requestId) continue;
          if (event['error'] != null) throw StateError('Edge $method: ${event['error']}');
          return event['result'] as Map;
        }
        throw StateError('Edge renderer disconnected.');
      }
      mark('startup and connect');
      // CSS pixels for 80/58 mm at 96 dpi; raster scaled to printer dots.
      final width = dots == 384 ? 219 : 302;
      await command('Page.enable');
      await command('Emulation.setDeviceMetricsOverride', {
        'width': width, 'height': 100, 'deviceScaleFactor': dots / width, 'mobile': false,
      });
      await command('Emulation.setEmulatedMedia', {'media': 'print'});
      await command('Page.navigate', {'url': 'about:blank'});
      final nav = await command('Page.navigate', {'url': file.uri.toString()});
      if (nav['errorText'] != null) throw StateError('Edge cannot load receipt.');
      // Wait for the actual document, fonts and public images before screenshot.
      final ready = await command('Runtime.evaluate', {
        'expression': r'''(async()=>{for(let i=0;i<80;i++){if(location.protocol==='file:'&&document.readyState==='complete')break;await new Promise(r=>setTimeout(r,100));}if(location.protocol!=='file:'||document.readyState!=='complete')throw Error('Receipt not loaded');await Promise.race([document.fonts.ready,new Promise(r=>setTimeout(r,2000))]);const bad=[...document.images].filter(i=>!i.complete||!i.naturalWidth);return {width:Math.max(document.documentElement.scrollWidth,document.body.scrollWidth),height:Math.ceil(Math.max(document.body.scrollHeight,document.body.getBoundingClientRect().bottom)),bad:bad.length};})()''',
        'awaitPromise': true, 'returnByValue': true,
      });
      if (ready['exceptionDetails'] != null) throw StateError('Edge receipt layout failed.');
      final size = (ready['result'] as Map)['value'] as Map;
      if ((size['bad'] as num) > 0) throw StateError('Receipt image failed to load. Use public or embedded logo assets.');
      final actualWidth = (size['width'] as num).ceil();
      final height = (size['height'] as num).ceil();
      if (actualWidth > width + 2) throw StateError('ERPNext Print Format is wider than thermal paper. Adjust its CSS width.');
      if (height < 1 || height > 10000) throw StateError('ERPNext receipt height is invalid or too long.');
      mark('HTML layout and fonts');
      final screenshot = await command('Page.captureScreenshot', {
        'format': 'png', 'captureBeyondViewport': true, 'fromSurface': true,
        'clip': {'x': 0, 'y': 0, 'width': width, 'height': height, 'scale': 1},
      });
      mark('capture screenshot');
      final codec = await ui.instantiateImageCodec(base64Decode(screenshot['data'] as String), targetWidth: dots);
      try {
        final frame = await codec.getNextFrame();
        final image = frame.image;
        try {
          final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          if (rgba == null || image.width != dots) throw StateError('Invalid receipt bitmap.');
          final stride = dots ~/ 8;
          final output = BytesBuilder(copy: false)..add([27, 64]);
          // Preserve anti-aliased thin strokes in monochrome thermal output.
          // Crop only blank rows at the top and bottom, not internal spacing.
          bool ink(int x, int y) {
            final i = (y * dots + x) * 4;
            return rgba.getUint8(i + 3) > 127 &&
                rgba.getUint8(i) + rgba.getUint8(i + 1) + rgba.getUint8(i + 2) < 600;
          }
          bool blank(int y) {
            for (var x = 0; x < dots; x++) {
              if (ink(x, y)) return false;
            }
            return true;
          }
          var first = 0;
          var last = image.height;
          while (first < last && blank(first)) { first++; }
          while (last > first && blank(last - 1)) { last--; }
          if (first == last) throw StateError('Rendered receipt is blank.');
          first = (first - 4).clamp(0, image.height).toInt();
          last = (last + 4).clamp(0, image.height).toInt();
          // Small raster bands avoid printer firmware buffer limits.
          for (var top = first; top < last; top += 128) {
            final rows = (last - top).clamp(0, 128).toInt();
            final raster = Uint8List(stride * rows);
            for (var y = 0; y < rows; y++) {
              for (var x = 0; x < dots; x++) {
                if (ink(x, top + y)) {
                  raster[y * stride + x ~/ 8] |= 128 >> (x % 8);
                }
              }
            }
            output.add([29, 118, 48, 0, stride & 255, stride >> 8, rows, 0]);
            output.add(raster);
          }
          output.add([27, 100, 3]);
          mark('bitmap conversion');
          await command('Page.navigate', {'url': 'about:blank'});
          return output.takeBytes();
        } finally { image.dispose(); }
      } finally { codec.dispose(); }
    } catch (_) {
      await _stop();
      rethrow;
    } finally {
      http.close(force: true);
      if (messages != null) await messages.cancel();
      if (socket != null) await socket.close().timeout(const Duration(seconds: 2), onTimeout: () {});
      try { await root.delete(recursive: true); } on FileSystemException {
        // Edge may still be releasing its isolated profile.
      }
      if (_browser != null) {
        _idle = Timer(const Duration(minutes: 2), () {
          _tail = _tail.then((_) => _stop());
        });
      }
      mark('cleanup');
    }
  }
}
