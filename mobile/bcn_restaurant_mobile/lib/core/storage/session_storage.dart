import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class SessionStorage {
  SessionStorage({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const _sidKey = 'frappe_sid';
  final FlutterSecureStorage _storage;

  // Windows secure storage may use a shared backing file. Serialize reads,
  // writes and deletes across all SessionStorage instances in this isolate.
  static Future<void> _tail = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object error, StackTrace stack) {});
    return result;
  }

  Future<T> _retry<T>(Future<T> Function() action) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await action();
      } catch (error) {
        final message = error.toString().toLowerCase();
        final accessError = message.contains('pathaccessexception') ||
            message.contains('cannot delete file') ||
            message.contains('access is denied') ||
            message.contains('sharing violation');
        if (!accessError || attempt >= 3) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 150 * (attempt + 1)));
      }
    }
  }

  Future<String?> _readSid() => _retry(() => _storage.read(key: _sidKey));

  Future<String?> readSid() => _serialized(_readSid);

  Future<void> writeSid(String sid) => _serialized(() =>
      _retry(() => _storage.write(key: _sidKey, value: sid)));

  Future<void> clearSid() => _serialized(() async {
    final sid = await _readSid();
    if (sid != null) {
      final prefix = _prefix(sid);
      final values = await _retry(() => _storage.readAll());
      for (final key in values.keys.where((key) => key.startsWith(prefix) && !key.contains(':order:') && !key.contains(':payment:'))) {
        await _retry(() => _storage.delete(key: key));
      }
    }
    await _retry(() => _storage.delete(key: _sidKey));
  });

  String _prefix(String sid) => 'offline:v1:${base64Url.encode(utf8.encode(sid))}:';

  Future<String?> readOffline(String key) => _serialized(() async {
    final sid = await _readSid();
    if (sid == null || sid.isEmpty || sid == 'Guest') return null;
    return _retry(() => _storage.read(key: '${_prefix(sid)}$key'));
  });

  Future<void> writeOffline(String key, String value) => _serialized(() async {
    final sid = await _readSid();
    if (sid == null || sid.isEmpty || sid == 'Guest') {
      throw StateError('An authenticated session is required.');
    }
    await _retry(() => _storage.write(key: '${_prefix(sid)}$key', value: value));
  });

  // Printer preferences belong to this Windows user/device, not a login SID.
  Future<String?> readDeviceSetting(String key) => _serialized(() async {
    final deviceKey = 'device:v1:$key';
    final saved = await _retry(() => _storage.read(key: deviceKey));
    if (saved != null) return saved;
    // Migrate existing settings while the original session is still available.
    final sid = await _readSid();
    if (sid == null || sid.isEmpty || sid == 'Guest') return null;
    final legacy = await _retry(() => _storage.read(key: '${_prefix(sid)}$key'));
    if (legacy != null) {
      await _retry(() => _storage.write(key: deviceKey, value: legacy));
    }
    return legacy;
  });

  Future<void> writeDeviceSetting(String key, String value) => _serialized(() =>
      _retry(() => _storage.write(key: 'device:v1:$key', value: value)));

  static const _tableSessionsKey = 'table-sessions:v2';

  // Persist all table observations in one secure-storage write.
  Future<void> rememberTableSessions(Map<String, String?> sessions,
      {required DateTime observedAt, required String expectedSid}) => _serialized(() async {
    final sid = await _readSid();
    if (sid == null || sid != expectedSid || sid == 'Guest') {
      throw StateError('Login session changed.');
    }
    final key = '${_prefix(sid)}$_tableSessionsKey';
    final raw = await _retry(() => _storage.read(key: key));
    final records = raw == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(raw) as Map);
    for (final entry in sessions.entries) {
      final previous = records[entry.key];
      final at = previous is Map
          ? DateTime.tryParse(previous['observed_at']?.toString() ?? '')
          : null;
      if (at != null && at.isAfter(observedAt)) continue;
      records[entry.key] = {
        'session': entry.value ?? '',
        'observed_at': observedAt.toUtc().toIso8601String(),
      };
    }
    await _retry(() => _storage.write(key: key, value: jsonEncode(records)));
  });

  // Read the newest observation, including legacy cache entries.
  Future<Map<String, dynamic>?> readTableSession(String customer) => _serialized(() async {
    final sid = await _readSid();
    if (sid == null || sid.isEmpty || sid == 'Guest') return null;
    final prefix = _prefix(sid);
    final raw = await _retry(() => _storage.read(key: '$prefix$_tableSessionsKey'));
    final batch = raw == null ? null : (jsonDecode(raw) as Map)[customer];
    final legacyRaw = await _retry(() => _storage.read(key: '${prefix}table-session:$customer'));
    final legacy = legacyRaw == null ? null : jsonDecode(legacyRaw) as Map;
    final batchAt = batch is Map ? DateTime.tryParse(batch['observed_at']?.toString() ?? '') : null;
    final legacyAt = DateTime.tryParse(legacy?['observed_at']?.toString() ?? '');
    final value = batchAt != null && (legacyAt == null || !legacyAt.isAfter(batchAt))
        ? batch : legacy;
    return value is Map ? Map<String, dynamic>.from(value) : null;
  });

  Future<Map<String, String>> pendingOrders() => _serialized(() async {
    final sid = await _readSid();
    if (sid == null || sid.isEmpty || sid == 'Guest') return {};
    final prefix = '${_prefix(sid)}order:';
    final values = await _retry(() => _storage.readAll());
    return {
      for (final entry in values.entries)
        if (entry.key.startsWith(prefix)) entry.key.substring(prefix.length): entry.value,
    };
  });

  Future<Map<String, String>> pendingPayments() => _serialized(() async {
    final sid = await _readSid();
    if (sid == null || sid.isEmpty || sid == 'Guest') return {};
    final prefix = '${_prefix(sid)}payment:';
    final values = await _retry(() => _storage.readAll());
    return {for (final entry in values.entries)
      if (entry.key.startsWith(prefix)) entry.key.substring(prefix.length): entry.value};
  });

  Future<void> savePayment(String id, Map<String, dynamic> payload, {required String expectedSid}) =>
      _serialized(() async {
    final sid = await _readSid();
    if (sid == null || sid != expectedSid || sid == 'Guest') {
      throw StateError('Login session changed.');
    }
    final prefix = _prefix(sid);
    final values = await _retry(() => _storage.readAll());
    for (final entry in values.entries) {
      if (entry.key.startsWith('${prefix}order:')) {
        final record = jsonDecode(entry.value) as Map;
        final order = record['payload'] as Map;
        if (order['customer'] == payload['customer']) {
          throw StateError('This table has pending offline items. Sync first.');
        }
      }
      if (entry.key.startsWith('${prefix}payment:')) {
        final payment = jsonDecode(entry.value) as Map;
        if (payment['customer'] == payload['customer'] || payment['sales_order'] == payload['sales_order']) {
          throw StateError('Cash already recorded for this table. Do not collect again.');
        }
      }
    }
    await _retry(() => _storage.write(key: '${prefix}payment:$id', value: jsonEncode(payload)));
  });

  Future<void> deletePendingPayment(String id, String raw, {required String expectedSid}) =>
      _serialized(() async {
    final sid = await _readSid();
    if (sid == null || sid != expectedSid) throw StateError('Login session changed.');
    final key = '${_prefix(sid)}payment:$id';
    await _retry(() async {
      final current = await _storage.read(key: key);
      if (current == null) return;
      if (current != raw) throw StateError('Local payment record changed.');
      await _storage.delete(key: key);
    });
  });

  Future<void> deletePendingOrder(String id, {String? expectedSid}) => _serialized(() async {
    final sid = await _readSid();
    if (sid == null || (expectedSid != null && sid != expectedSid)) {
      throw StateError('Session missing or changed');
    }
    final key = '${_prefix(sid)}order:$id';
    await _retry(() async {
      // A previous attempt may have deleted the key before reporting an error.
      if (await _storage.read(key: key) != null) {
        await _storage.delete(key: key);
      }
    });
  });
}
