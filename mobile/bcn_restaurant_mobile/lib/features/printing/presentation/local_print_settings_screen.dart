import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/local_print_service.dart';

class LocalPrintSettingsScreen extends ConsumerStatefulWidget {
  const LocalPrintSettingsScreen({super.key});
  @override
  ConsumerState<LocalPrintSettingsScreen> createState() => _LocalPrintSettingsState();
}
class _LocalPrintSettingsState extends ConsumerState<LocalPrintSettingsScreen> {
  final url = TextEditingController();
  final token = TextEditingController();
  bool enabled = false, busy = true;
  String status = '';
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    try {
      final config = await ref.read(localPrintProvider).load();
      if (!mounted) return;
      url.text = config.url;
      token.text = config.token;
      enabled = config.enabled;
    } catch (_) { status = 'Unable to load printer settings.'; }
    finally { if (mounted) setState(() => busy = false); }
  }
  Future<void> _run(bool save) async {
    setState(() { busy = true; status = ''; });
    try {
      final service = ref.read(localPrintProvider);
      final config = LocalPrintConfig(url.text, token.text, enabled);
      if (save) {
        await service.save(config);
        status = 'Settings saved.';
      } else {
        final printers = await service.test(config);
        status = 'Connected. Printers: ${printers.join(", ")}';
      }
    } catch (error) { status = error.toString(); }
    finally { if (mounted) setState(() => busy = false); }
  }
  @override
  void dispose() { url.dispose(); token.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Local Printer Settings')),
    body: Center(child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680),
      child: ListView(padding: const EdgeInsets.all(20), children: [
        SwitchListTile(title: const Text('Enable offline kitchen printing'),
          subtitle: const Text('Online printing still uses ERPNext.'), value: enabled,
          onChanged: busy ? null : (v) => setState(() => enabled = v)),
        TextField(controller: url, enabled: !busy,
          decoration: const InputDecoration(labelText: 'Local Printer URL', hintText: 'http://127.0.0.1:8080')),
        const SizedBox(height: 12),
        TextField(controller: token, enabled: !busy, obscureText: true,
          autocorrect: false, enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'Bearer Token')),
        const SizedBox(height: 12),
        const Text('Trusted LAN only. Counter and saved printer names must match. Do not change workers while orders are pending.'),
        OutlinedButton(onPressed: busy ? null : () => _run(false), child: const Text('Test Connection')),
        FilledButton(onPressed: busy ? null : () => _run(true), child: const Text('Save Settings')),
        if (busy) const LinearProgressIndicator(),
        if (status.isNotEmpty) Text(status),
      ]),
    )),
  );
}
