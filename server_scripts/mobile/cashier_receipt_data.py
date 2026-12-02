# Server Script API: bcn_cashier_receipt_data
# Read-only receipt data for Windows USB printing.
POS_PROFILE = "HPT"
profile = frappe.get_doc("POS Profile", POS_PROFILE)
COMPANY = (profile.company or "").strip()
if not COMPANY:
    frappe.throw("POS Profile HPT must have a Company")

user = frappe.session.user
if not user or user == "Guest":
    frappe.throw("Authentication required")

roles = frappe.get_all("Has Role", filters={"parent": user, "parenttype": "User"}, fields=["role"], limit_page_length=100)
role_names = [row.role for row in roles]
if not (user == "Administrator" or "System Manager" in role_names or "Cashier" in role_names or "Restaurant Manager" in role_names):
    frappe.throw("Not allowed to print cashier receipts")

sales_order = (frappe.form_dict.get("sales_order") or "").strip()
if not sales_order:
    frappe.throw("sales_order is required")

locked = frappe.db.sql(
    "SELECT name FROM `tabSales Order` WHERE name=%(name)s FOR UPDATE",
    {"name": sales_order}, as_dict=True
)
if not locked:
    frappe.throw("Sales Order not found")
order = frappe.get_doc("Sales Order", sales_order)
if order.company != COMPANY:
    frappe.throw(
        "Sales Order Company (" + str(order.company)
        + ") does not match POS Profile HPT Company (" + COMPANY + ")"
    )
if order.docstatus != 1 or order.custom_restaurant_status != "Closed":
    frappe.throw(
        "Only completed checkout receipts may be printed. "
        + "Sales Order docstatus=" + str(order.docstatus)
        + ", restaurant_status=" + str(order.custom_restaurant_status or "")
    )

invoice_rows = frappe.get_all(
    "Sales Invoice Item", filters={"sales_order": sales_order, "docstatus": 1},
    fields=["parent"], limit_page_length=200
)
invoice_names = []
for row in invoice_rows:
    if row.parent not in invoice_names:
        invoice_names.append(row.parent)
if len(invoice_names) != 1:
    frappe.throw("Expected exactly one submitted Sales Invoice")
invoice = frappe.get_doc("Sales Invoice", invoice_names[0])
if invoice.docstatus != 1 or invoice.company != COMPANY:
    frappe.throw("Submitted Sales Invoice is invalid")

frappe.response["message"] = {
    "sales_order": order.name,
    "sales_invoice": invoice.name,
    "company": invoice.company,
    "customer": invoice.customer_name or invoice.customer,
    "posting_date": str(invoice.posting_date),
    "currency": invoice.currency,
    "net_total": invoice.net_total,
    "total_taxes_and_charges": invoice.total_taxes_and_charges,
    "discount_amount": invoice.discount_amount,
    "total": invoice.rounded_total if not invoice.disable_rounded_total and invoice.rounded_total else invoice.grand_total,
    "outstanding_amount": invoice.outstanding_amount,
    "items": [{
        "item_name": item.item_name or item.item_code,
        "qty": item.qty,
        "uom": item.uom,
        "rate": item.rate,
        "amount": item.amount,
    } for item in invoice.items],
}

# Optional HTML response for direct Windows USB; never creates a cloud print job.
if frappe.form_dict.get("include_print_format") == "1":
    fmt = (profile.get("custom_cashier_invoice_print_format") or "").strip() or "Standard"
    if fmt != "Standard":
        row = frappe.db.get_value("Print Format", fmt, ["doc_type", "disabled"], as_dict=True)
        if not row or row.doc_type != "Sales Invoice" or row.disabled:
            frappe.throw("Cashier receipt print format must be for Sales Invoice")
    rendered = frappe.call(
        "frappe.www.printview.get_html_and_style",
        doc="Sales Invoice", name=invoice.name,
        print_format=fmt, no_letterhead=0,
    )
    if not (rendered.get("html") or "").strip():
        frappe.throw("Cashier receipt HTML is empty")
    frappe.response["message"]["print_format"] = fmt
    frappe.response["message"]["print_html"] = rendered.get("html") or ""
    frappe.response["message"]["print_style"] = rendered.get("style") or ""
