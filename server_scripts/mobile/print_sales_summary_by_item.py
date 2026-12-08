# Server Script API: bcn_print_sales_summary_by_item
# POST only by client. Queue a report on the existing Android Printer Worker.
# Script Type: API | Allow Guest: No
# Company: Doh Myoh Taw BBQ & Restaurant
# Summary grouping: Item Code + Item Group + UOM + Selling Rate, selected date
# Mobile filters: date, Sales Counter, Item Group; options defaults to All.
#
# Qty includes FOC. FOC Qty is a subset, not added to Qty again.
# This script identifies FOC from item-level explicit flags; zero price alone
# is NOT treated as FOC. Verify the actual OurCity FOC field against the
# existing bcn_cashier_billing ItemSalesReport implementation before production.

POS_PROFILE = "DMT"
profile = frappe.get_doc("POS Profile", POS_PROFILE)
COMPANY = (profile.company or "").strip()
if not COMPANY:
    frappe.throw("POS Profile DMT must have a Company")
CURRENCY = "MMK"

user = frappe.session.user
if not user or user == "Guest":
    frappe.throw("Authentication required")

role_rows = frappe.get_all(
    "Has Role",
    filters={"parent": user, "parenttype": "User"},
    fields=["role"],
    limit_page_length=100
)
roles = [row.role for row in role_rows]
if user != "Administrator" and not (
    "System Manager" in roles
    or "Restaurant Manager" in roles
    or "Cashier" in roles
):
    frappe.throw("Not allowed to view cashier sales summary")

from_date = frappe.form_dict.get("from_date") or frappe.utils.today()
to_date = frappe.form_dict.get("to_date") or from_date
options = frappe.form_dict.get("options") or "All"
selected_counter = (frappe.form_dict.get("sales_counter") or "").strip()
selected_group = (frappe.form_dict.get("item_group") or "").strip()
search = (frappe.form_dict.get("search") or "").strip().lower()
request_id = (frappe.form_dict.get("request_id") or "").strip()
if not request_id.startswith("item-summary-") or len(request_id) > 140:
    frappe.throw("Invalid report print request_id")
printer = (profile.get("custom_cashier_printer") or "").strip()
if not printer:
    frappe.throw("POS Profile DMT cashier printer is not configured")
if not frappe.db.exists("DocType", "BCN Print Job"):
    frappe.throw("BCN Print Job is missing")

if options not in ("All", "Sales", "Return"):
    frappe.throw("Options must be All, Sales or Return")

if frappe.utils.getdate(from_date) > frappe.utils.getdate(to_date):
    frappe.throw("From Date must be before or equal to To Date")

if not frappe.get_meta("Item Group").has_field("custom_oc_counter"):
    frappe.throw("Item Group.custom_oc_counter does not exist")

# Submitted invoice headers only
header_filters = {
    "company": COMPANY,
    "docstatus": 1,
    "posting_date": ["between", [from_date, to_date]]
}
if options == "Sales":
    header_filters["is_return"] = 0
elif options == "Return":
    header_filters["is_return"] = 1

invoice_names = []
invoices = frappe.get_list(
    "Sales Invoice",
    filters=header_filters,
    fields=["name"],
    limit_page_length=0
)
for inv in invoices:
    invoice_names.append(inv.name)

# Explicit FOC flags: check fields exist before selecting.
si_meta = frappe.get_meta("Sales Invoice Item")
so_meta = frappe.get_meta("Sales Order Item")
si_foc_fields = []
so_foc_fields = []
for field in ("is_free_item", "custom_is_foc", "custom_foc", "custom_oc_is_foc"):
    if si_meta.has_field(field):
        si_foc_fields.append(field)
    if so_meta.has_field(field):
        so_foc_fields.append(field)

invoice_items = []
for start in range(0, len(invoice_names), 200):
    batch = invoice_names[start:start + 200]
    fields = [
        "name", "parent", "item_code", "item_name",
        "item_group", "uom", "qty", "rate", "amount", "so_detail"
    ]
    for field in si_foc_fields:
        if field not in fields:
            fields.append(field)

    rows = frappe.get_all(
        "Sales Invoice Item",
        filters={
            "parent": ["in", batch],
            "parenttype": "Sales Invoice",
            "parentfield": "items"
        },
        fields=fields,
        limit_page_length=0
    )
    for row in rows:
        invoice_items.append(row)

so_names = []
group_names = []
for item in invoice_items:
    if item.so_detail and item.so_detail not in so_names:
        so_names.append(item.so_detail)
    if item.item_group and item.item_group not in group_names:
        group_names.append(item.item_group)

# Look up linked Sales Order Item flags
so_foc_map = {}
if so_foc_fields:
    for start in range(0, len(so_names), 200):
        batch = so_names[start:start + 200]
        so_fields = ["name"]
        for field in so_foc_fields:
            so_fields.append(field)
        rows = frappe.get_all(
            "Sales Order Item",
            filters={"name": ["in", batch]},
            fields=so_fields,
            limit_page_length=0
        )
        for row in rows:
            is_foc = False
            for field in so_foc_fields:
                if row.get(field):
                    is_foc = True
            so_foc_map[row.name] = is_foc

counter_map = {}
for start in range(0, len(group_names), 200):
    batch = group_names[start:start + 200]
    groups = frappe.get_all(
        "Item Group",
        filters={"name": ["in", batch]},
        fields=["name", "custom_oc_counter"],
        limit_page_length=0
    )
    for group in groups:
        counter_map[group.name] = (
            str(group.get("custom_oc_counter") or "").strip() or "-"
        )

summary = {}
counter_names = []
available_groups = []
for item in invoice_items:
    counter = counter_map.get(item.item_group, "-")
    if counter not in counter_names:
        counter_names.append(counter)

    # Item Group choices correspond to the selected Sales Counter.
    if not selected_counter or counter == selected_counter:
        if item.item_group and item.item_group not in available_groups:
            available_groups.append(item.item_group)

    if selected_counter and counter != selected_counter:
        continue
    if selected_group and item.item_group != selected_group:
        continue

    if search and search not in str(item.item_name or "").lower() and search not in str(item.item_code or "").lower():
        continue

    code = item.item_code or ""
    group = item.item_group or ""
    rate = frappe.utils.flt(item.rate, 2)
    uom = str(item.uom or "").strip()
    key = (code, group, uom, rate)
    if key not in summary:
        summary[key] = {
            "item_code": code,
            "item_name": item.item_name or code,
            "item_group": group,
            "uom": uom,
            "rate": rate,
            "qty": 0.0,
            "foc_qty": 0.0,
            "amount": 0.0
        }

    foc = False
    for field in si_foc_fields:
        if item.get(field):
            foc = True
    if item.so_detail and so_foc_map.get(item.so_detail):
        foc = True

    qty = frappe.utils.flt(item.qty, 2)
    amount = frappe.utils.flt(item.amount, 2)
    result = summary[key]
    result["qty"] = frappe.utils.flt(result["qty"] + qty, 2)
    result["amount"] = frappe.utils.flt(result["amount"] + amount, 2)
    if foc:
        result["foc_qty"] = frappe.utils.flt(result["foc_qty"] + qty, 2)

rows = []
for key in sorted(summary.keys()):
    rows.append(summary[key])

total_qty = 0.0
total_foc_qty = 0.0
total_amount = 0.0
for row in rows:
    total_qty = total_qty + row["qty"]
    total_foc_qty = total_foc_qty + row["foc_qty"]
    total_amount = total_amount + row["amount"]

counter_names.sort()
available_groups.sort()

# The worker renders the existing receipt DOM contract, not arbitrary CSS.
# POS Profile is the real document anchoring this company-level report.
# Serialize request ID checks and insertion on the profile row.
locked = frappe.db.sql(
    "SELECT name FROM `tabPOS Profile` WHERE name=%(name)s FOR UPDATE",
    {"name": POS_PROFILE}, as_dict=True
)
if not locked:
    frappe.throw("POS Profile not found")

# Use a locking read so concurrent requests see the committed job.
existing = frappe.db.sql(
    "SELECT name, document_type, document_name, requested_by, status FROM `tabBCN Print Job` WHERE request_id=%(id)s FOR UPDATE",
    {"id": request_id}, as_dict=True
)
if existing:
    old = existing[0]
    if old.document_type != "POS Profile" or old.document_name != POS_PROFILE or old.requested_by != user:
        frappe.throw("Report request ID belongs to another document or user")
    frappe.response["message"] = {
        "success": True, "duplicate": True, "print_job": old.name,
        "request_id": request_id, "status": old.status
    }
else:
    if not rows:
        frappe.throw("No sales items for these filters")
    if len(rows) > 300:
        frappe.throw("Report exceeds 300 item rows. Select a smaller date range or counter.")

    # Escape all text before building the HTML consumed by the worker.
    def esc(value):
        return str(value or "").replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;").replace("'", "&#39;")

    def fmt(value):
        number = float(value or 0)
        return f"{number:,.2f}".rstrip("0").rstrip(".")

    # Display format only; retain ISO dates for database filters.
    from_iso = str(frappe.utils.getdate(from_date))
    to_iso = str(frappe.utils.getdate(to_date))
    display_from_date = from_iso[8:10] + "/" + from_iso[5:7] + "/" + from_iso[0:4]
    display_to_date = to_iso[8:10] + "/" + to_iso[5:7] + "/" + to_iso[0:4]

    parts = [
        "<!doctype html><html><head><meta charset='utf-8'></head><body><div class='receipt'>",
        "<div class='company-name'>" + esc(COMPANY) + "</div>",
        "<table class='info-table'>",
        "<tr><td>Sales Summary by Item</td></tr>",
        "<tr><td>From: " + esc(display_from_date) + "</td><td>To: " + esc(display_to_date) + "</td></tr>",
        "<tr><td>Counter: " + esc(selected_counter or "All") + "</td></tr>",
        "<tr><td>Item Group: " + esc(selected_group or "All") + "</td></tr>",
        "<tr><td>Search: " + esc(search or "All") + "</td></tr>",
        "</table><table class='item-table'><tbody>"
    ]
    for row in rows:
        label = esc(row["item_name"]) + " @" + fmt(row["rate"])
        if row["foc_qty"]:
            label += " | FOC: " + fmt(row["foc_qty"])
        qty_uom = fmt(row["qty"]) + (" " + esc(row["uom"]) if row["uom"] else "")
        parts.append("<tr><td>" + qty_uom + "</td><td>" + label + "</td><td>" + fmt(row["amount"]) + "</td></tr>")
    parts.extend([
        "</tbody></table><table class='summary-table'>",
        "<tr><td>Total Qty</td><td>" + fmt(total_qty) + "</td></tr>",
        "<tr><td>FOC Qty</td><td>" + fmt(total_foc_qty) + "</td></tr>",
        "<tr class='net-total-row'><td>Total MMK</td><td>" + fmt(total_amount) + "</td></tr>",
        "</table><div class='company-description'>Qty includes FOC; mixed UOM totals are not converted. Item amounts before invoice-level reconciliation.</div>",
        "</div></body></html>"
    ])
    job = frappe.new_doc("BCN Print Job")
    job.request_id = request_id
    job.document_type = "POS Profile"
    job.document_name = POS_PROFILE
    job.printer_name = printer
    job.render_mode = "HTML"
    job.html_content = "".join(parts)
    job.pdf_base64 = ""
    job.status = "Pending"
    job.attempt_count = 0
    job.requested_by = user
    job.requested_at = frappe.utils.now()
    job.insert(ignore_permissions=True)
    frappe.response["message"] = {
        "success": True, "duplicate": False, "print_job": job.name,
        "request_id": request_id, "status": job.status
    }
