# API Server Script: bcn_cashier_draft_print_data
# Draft Sales Order HTML, optional discount update and Android queue.
user = frappe.session.user
if not user or user == "Guest":
    frappe.throw("Authentication required")
roles = frappe.get_all("Has Role", filters={"parent": user, "parenttype": "User"}, fields=["role"], limit_page_length=100)
role_names = [row.role for row in roles]
if not (user == "Administrator" or "System Manager" in role_names or "Cashier" in role_names or "Restaurant Manager" in role_names):
    frappe.throw("Not allowed to print cashier draft bills")

profile = frappe.get_doc("POS Profile", "DMT")
if not profile.company:
    frappe.throw("POS Profile DMT must have a Company")
sales_order = (frappe.form_dict.get("sales_order") or "").strip()
if not sales_order:
    frappe.throw("sales_order is required")

locked = frappe.db.sql("SELECT name FROM `tabSales Order` WHERE name=%(name)s FOR UPDATE", {"name": sales_order}, as_dict=True)
if not locked:
    frappe.throw("Sales Order not found")
order = frappe.get_doc("Sales Order", sales_order)
if order.company != profile.company:
    frappe.throw("Sales Order does not belong to POS Profile DMT Company")
if order.docstatus != 0 or order.custom_restaurant_status not in ("Open", "Billing"):
    frappe.throw("Only active draft Sales Orders can be printed here")

action = (frappe.form_dict.get("action") or "render").strip()
if action not in ("render", "discount", "queue"):
    frappe.throw("Invalid print action")
if action == "discount":
    if abs(float(order.grand_total or 0) - float(frappe.form_dict.get("expected_total") or 0)) > 0.01 or abs(float(order.discount_amount or 0) - float(frappe.form_dict.get("expected_discount") or 0)) > 0.01:
        frappe.throw("Bill changed. Refresh and try again.")
    if order.discount_amount and order.apply_discount_on != "Grand Total":
        frappe.throw("Existing Net Total discount must be edited in ERPNext")
    amount = float(frappe.form_dict.get("discount_amount") or 0)
    original = float(order.grand_total or 0) + float(order.discount_amount or 0)
    if not (0 <= amount < original):
        frappe.throw("Invalid discount amount")
    order.apply_discount_on = "Grand Total"
    order.additional_discount_percentage = 0
    order.discount_amount = amount
    order.calculate_taxes_and_totals()
    if abs(float(order.grand_total or 0) - (original - amount)) > 0.01:
        frappe.throw("Discounted total does not match expected total")
    order.save(ignore_permissions=True)

fmt = (profile.get("custom_cashier_print_format") or "").strip()
if not fmt:
    frappe.throw("Set Cashier Print Format in POS Profile DMT")
if fmt != "Standard":
    row = frappe.db.get_value("Print Format", fmt, ["doc_type", "disabled"], as_dict=True)
    if not row or row.doc_type != "Sales Order" or row.disabled:
        frappe.throw("Cashier Print Format must be an enabled Sales Order Print Format")

rendered = frappe.call(
    "frappe.www.printview.get_html_and_style",
    doc="Sales Order", name=order.name, print_format=fmt, no_letterhead=0,
)
if not (rendered.get("html") or "").strip():
    frappe.throw("Draft Sales Order print HTML is empty")

frappe.response["message"] = {
    "sales_order": order.name,
    "docstatus": order.docstatus,
    "print_format": fmt,
    "print_html": rendered.get("html") or "",
    "print_style": rendered.get("style") or "",
}

if action == "queue":
    request_id = (frappe.form_dict.get("request_id") or "").strip()
    if not request_id or len(request_id) > 140 or request_id.startswith("bill-request|"):
        frappe.throw("Invalid print request ID")
    printer = (profile.get("custom_cashier_printer") or "").strip()
    if not printer:
        frappe.throw("POS Profile DMT cashier printer is not configured")
    existing = frappe.db.exists("BCN Print Job", {"request_id": request_id})
    if existing:
        job = frappe.get_doc("BCN Print Job", existing)
        if job.document_type != "Sales Order" or job.document_name != order.name:
            frappe.throw("Print request belongs to another document")
    else:
        job = frappe.new_doc("BCN Print Job")
        job.request_id = request_id
        job.document_type = "Sales Order"
        job.document_name = order.name
        job.printer_name = printer
        job.print_format = fmt
        job.render_mode = "HTML"
        job.html_content = "<!doctype html><html><head><meta charset='utf-8'><style>" + (rendered.get("style") or "") + "</style></head><body>" + (rendered.get("html") or "") + "</body></html>"
        job.pdf_base64 = ""
        job.status = "Pending"
        job.attempt_count = 0
        job.requested_by = user
        job.requested_at = frappe.utils.now()
        job.insert(ignore_permissions=True)
    frappe.response["message"]["print_job"] = job.name
    frappe.response["message"]["status"] = job.status
