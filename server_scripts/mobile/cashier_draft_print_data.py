# API Server Script: bcn_cashier_draft_print_data
# Read-only draft Sales Order HTML; no payment, status changes or cloud print job.
user = frappe.session.user
if not user or user == "Guest":
    frappe.throw("Authentication required")
roles = frappe.get_all("Has Role", filters={"parent": user, "parenttype": "User"}, fields=["role"], limit_page_length=100)
role_names = [row.role for row in roles]
if not (user == "Administrator" or "System Manager" in role_names or "Cashier" in role_names or "Restaurant Manager" in role_names):
    frappe.throw("Not allowed to print cashier draft bills")

profile = frappe.get_doc("POS Profile", "HPT")
if not profile.company:
    frappe.throw("POS Profile HPT must have a Company")
sales_order = (frappe.form_dict.get("sales_order") or "").strip()
if not sales_order:
    frappe.throw("sales_order is required")

order = frappe.get_doc("Sales Order", sales_order)
if order.company != profile.company:
    frappe.throw("Sales Order does not belong to POS Profile HPT Company")
if order.docstatus != 0 or order.custom_restaurant_status not in ("Open", "Billing", "Payment Pending"):
    frappe.throw("Only active draft Sales Orders can be printed here")

fmt = (profile.get("custom_cashier_print_format") or "").strip()
if not fmt:
    frappe.throw("Set Cashier Print Format in POS Profile HPT")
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
