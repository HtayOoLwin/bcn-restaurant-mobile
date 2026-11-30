# Windows offline kitchen printing — routing v3

Deploy to a test site first. Replace the full API scripts:
- server_scripts/mobile/menu.py -> bcn_mobile_menu
- server_scripts/mobile/sync_offline_order.py -> bcn_sync_offline_order (ping backend_version 3)
Keep Allow Guest off. The menu retains waiter/admin/manager role checks. Company is taken from POS Profile DMT. Prices use Standard Selling, selling=1, nonnegative rates.

Routing is Item.item_group -> Item Group.custom_oc_counter -> Kitchen Counter.custom_printer_name. The counter requires a configured IP or Bluetooth MAC, consistent with the existing cloud polling API. No Item-level kitchen counter is required. Sales Order Item.custom_kitchen_counter and custom_printed_qty remain required. Printer name must match a saved worker printer. Different counters can share a printer; each frozen line retains its own counter.

Update the Windows app, refresh menu online, confirm printer_name and kitchen_counter are present, and save Local Printer Settings. URL http://127.0.0.1:8080 for same PC; private LAN IP for a different PC. Do not log out or change the worker while orders are pending.

New plans use routing_version 3; a missing mapping prevents local printing of the whole order. Saved legacy plans remain unchanged for retry and sync. New plans require backend v3. Legacy v2 payloads remain compatible, but an uncommitted legacy print is accepted only if its counter is also the actual current printer name. Existing receipts are checked against their original payload.

Offline order is stored before print. Offline Orders > Retry / Check Local Print resends identical payloads to the original worker. Unknown needs manual review. ERPNext sync checks Printed status for every local job, then validates counter and printer against current configuration. Client evidence is an authorized waiter claim, not cryptographic attestation. Printed is transport success, not physical paper confirmation.

Online polling still uses qty minus custom_printed_qty. Test new order, existing order additions, mixed counters, shared printer, UOM, FOC, parcel, missing mapping, printer failure, retry, changed routing, and reconnect without duplicate print. The existing online ACK API remains unchanged by this commit; unique ACK identity, replay prevention, concurrent cloud worker claiming, offline cashier receipts and multi-device state are not solved here. Do not use production until validated.
