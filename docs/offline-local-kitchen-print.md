# Windows offline kitchen printing

Test site only until validated. Deploy server_scripts/mobile/menu.py as bcn_mobile_menu and server_scripts/mobile/sync_offline_order.py as bcn_sync_offline_order (ping version 2). Guest off. Verify Item.custom_kitchen_counter and Sales Order Item.custom_printed_qty; confirm live cloud polling uses qty minus printed qty.

Login online, refresh menu, open Settings > Local Printer Settings. URL http://127.0.0.1:8080 on same PC, private LAN IP on another PC. Enter token, Test Connection, enable and Save. Counter names must match saved printer names. Settings are secure session-scoped; do not log out with pending orders.

Offline order is saved first with frozen print payloads. Pending is not printed. Offline Orders > Retry / Check Local Print resubmits identical IDs to the same worker. Unknown requires manual review. Missing counter mapping or disabled settings means no local print and normal cloud printing after sync.

Reconnect; sync requires all planned jobs Printed. API v2 increments printed quantity on matched rows (only new quantities); checks current counter and includes printed flags in duplicate receipt payload. Existing receipts without print flags are compatible with v2. An old v1 app refuses v2 and must be updated. Client print evidence is an authorized waiter operational claim, not cryptographic attestation. Printed means transport write, not physical paper confirmation. Do not change worker or clear its ledger until pending orders resolve.

Test mixed counters, UOM, FOC, parcel, duplicate retry, printer down, Unknown, changed counter, lost sync response and cloud poll after sync. Cashier offline receipts, shared multi-device state, session expiry recovery, automatic print retry and automated Unknown resolution are not implemented. Android offline policy unchanged.
