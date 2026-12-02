import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/usb_cashier_print_service.dart';

class UsbCashierSettingsScreen extends ConsumerStatefulWidget {
  const UsbCashierSettingsScreen({super.key});
  @override
  ConsumerState<UsbCashierSettingsScreen> createState() => _UsbCashierSettingsScreenState();
}

class _UsbCashierSettingsScreenState extends ConsumerState<UsbCashierSettingsScreen> {
  UsbCashierConfig _config = const UsbCashierConfig();
  List<String> _printers = [];
  bool _busy = true;
  String _message = '';
  @override
  void initState() {
    super.initState();
    _load();
  }
  Future<void> _load() async {
    try {
      final service = ref.read(usbCashierPrintProvider);
      final config = await service.load();
      final printers = await service.printers();
      if (!mounted) return;
      setState(() {
        _config = config;
        _printers = printers;
        _message = printers.contains(config.printer) ? '' :
            'Configured printer is not installed. Select a Windows USB printer.';
      });
    } catch (error) {
      if (mounted) setState(() => _message = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
  Future<void> _action(bool test, {bool raster = false}) async {
    setState(() { _busy = true; _message = ''; });
    try {
      final service = ref.read(usbCashierPrintProvider);
      if (!_printers.contains(_config.printer)) throw StateError('Select an installed printer.');
      if (test) {
        final job = raster ? await service.testRasterPrint(_config) : await service.testPrint(_config);
        if (mounted) setState(() => _message = 'Job $job accepted by Windows. Check the paper.');
      } else {
        await service.save(_config);
        if (mounted) setState(() => _message = 'Printer settings saved.');
      }
    } catch (error) {
      if (mounted) setState(() => _message = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Cashier USB Printer')),
    body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 600),
      child: ListView(padding: const EdgeInsets.all(20), children: [
        const Text('Windows ESC/POS RAW printing. Choose APC307-9616.'),
        const SizedBox(height: 20),
        DropdownButtonFormField<String>(
          key: ValueKey(_printers.join('|')),
          initialValue: _printers.contains(_config.printer) ? _config.printer : null,
          decoration: const InputDecoration(labelText: 'Installed USB printer'),
          items: [for (final name in _printers) DropdownMenuItem(value: name, child: Text(name))],
          onChanged: _busy ? null : (value) {
            if (value != null) setState(() => _config = UsbCashierConfig(printer: value, dots: _config.dots, hybrid: _config.hybrid, autoCut: _config.autoCut));
          },
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          initialValue: _config.dots,
          decoration: const InputDecoration(labelText: 'Printable width'),
          items: const [
            DropdownMenuItem(value: 384, child: Text('384 dots / typical 58 mm')),
            DropdownMenuItem(value: 576, child: Text('576 dots / typical 80 mm')),
          ],
          onChanged: _busy ? null : (value) {
            if (value != null) setState(() => _config = UsbCashierConfig(printer: _config.printer, dots: value, hybrid: _config.hybrid, autoCut: _config.autoCut));
          },
        ),
        const SizedBox(height: 12),
        SwitchListTile(title: const Text('Hybrid print format'),
          subtitle: const Text('Online: POS Profile ERPNext format. Offline: local receipt.'),
          value: _config.hybrid, onChanged: _busy ? null : (value) {
            setState(() => _config = UsbCashierConfig(printer: _config.printer, dots: _config.dots, hybrid: value, autoCut: _config.autoCut));
          }),
        SwitchListTile(title: const Text('Auto cutter'),
          subtitle: const Text('Cut paper after each USB receipt or test print.'),
          value: _config.autoCut, onChanged: _busy ? null : (value) {
            setState(() => _config = UsbCashierConfig(printer: _config.printer, dots: _config.dots, hybrid: _config.hybrid, autoCut: value));
          }),
        const SizedBox(height: 20),
        Row(children: [
          Expanded(child: OutlinedButton(onPressed: _busy ? null : () => _action(true), child: const Text('Test Print'))),
          const SizedBox(width: 12),
          Expanded(child: FilledButton(onPressed: _busy ? null : () => _action(false), child: const Text('Save Settings'))),
        ]),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _busy ? null : () => _action(true, raster: true), child: const Text('Myanmar / Bitmap Test Print')),
        if (_busy) const LinearProgressIndicator(),
        const SizedBox(height: 12),
        SelectableText(_message),
      ]),
    )),
  );
}
