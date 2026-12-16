"""Unit tests verifying erpnext_thailand doc_event hooks skip non-Thai companies."""
from __future__ import annotations

import importlib
import sys
import types
import unittest
from unittest.mock import MagicMock


def _install_frappe_stub(company_countries: dict[str, str]):
	"""Install a minimal frappe stub in sys.modules for offline unit testing."""
	frappe = types.ModuleType("frappe")
	frappe._ = lambda s: s
	frappe.flags = types.SimpleNamespace(get=lambda k, d=None: None)
	frappe.whitelist = (
		lambda *a, **kw: (lambda fn: fn) if not a or not callable(a[0]) else a[0]
	)
	frappe.get_cached_value = MagicMock(
		side_effect=lambda dt, name, field: company_countries.get(name)
	)
	frappe.get_single = MagicMock(
		side_effect=AssertionError(
			"Thai Tax Settings must not be loaded for non-Thai company"
		)
	)
	frappe.get_installed_apps = MagicMock(
		return_value=["erpnext", "erpnext_thailand", "bs_reconcile"]
	)
	frappe.get_all = MagicMock(
		side_effect=AssertionError("get_all must not run for non-Thai company")
	)
	frappe.db = types.SimpleNamespace(
		get_all=MagicMock(
			side_effect=AssertionError("db.get_all must not run for non-Thai company")
		)
	)
	frappe.throw = MagicMock(side_effect=RuntimeError("frappe.throw called"))
	frappe.utils = types.SimpleNamespace(
		flt=lambda v, p=None: round(float(v or 0), p or 2),
		get_link_to_form=lambda dt, name: f"{dt}:{name}",
	)
	model_meta = types.ModuleType("frappe.model.meta")
	model_meta.get_field_precision = lambda *a, **kw: 2
	model_mod = types.ModuleType("frappe.model")
	model_mod.meta = model_meta
	utils_mod = types.ModuleType("frappe.utils")
	utils_mod.flt = frappe.utils.flt

	sys.modules["frappe"] = frappe
	sys.modules["frappe.model"] = model_mod
	sys.modules["frappe.model.meta"] = model_meta
	sys.modules["frappe.utils"] = utils_mod
	return frappe


class NonThaiCompanyBypassTests(unittest.TestCase):
	def setUp(self):
		self._saved_modules = {
			k: sys.modules[k]
			for k in list(sys.modules)
			if k == "frappe" or k.startswith(("frappe.", "erpnext_thailand.custom.custom_api"))
		}
		self.frappe = _install_frappe_stub(
			{
				"GO Corporation Co., Ltd.": "Thailand",
				"Nubo International Pte. Ltd.": "Singapore",
			}
		)
		sys.modules.pop("erpnext_thailand.custom.custom_api", None)
		self.custom_api = importlib.import_module("erpnext_thailand.custom.custom_api")

	def tearDown(self):
		for k in list(sys.modules):
			if k == "frappe" or k.startswith(("frappe.", "erpnext_thailand.custom.custom_api")):
				sys.modules.pop(k, None)
		sys.modules.update(self._saved_modules)

	def test_is_thai_company(self):
		self.assertTrue(self.custom_api.is_thai_company("GO Corporation Co., Ltd."))
		self.assertFalse(self.custom_api.is_thai_company("Nubo International Pte. Ltd."))
		self.assertFalse(self.custom_api.is_thai_company(""))
		self.assertFalse(self.custom_api.is_thai_company(None))

	def test_all_doc_event_hooks_skip_non_thai_company(self):
		sg_doc = types.SimpleNamespace(
			doctype="Sales Invoice",
			name="SINV-NUBO-0001",
			company="Nubo International Pte. Ltd.",
			company_tax_address="",
			taxes=["preserved-tax-row"],
			flags=types.SimpleNamespace(from_repost=False),
		)
		self.custom_api.create_tax_invoice_on_gl_tax(sg_doc, "after_insert")
		self.custom_api.validate_company_address(sg_doc, "validate")
		self.custom_api.validate_tax_invoice(sg_doc, "on_update")
		self.custom_api.validate_sales_tax_invoice_zero_tax(sg_doc, "validate")
		self.custom_api.clear_invoice_undue_tax(sg_doc, "on_update")
		self.custom_api.prepare_journal_entry_tax_invoice_detail(sg_doc, "on_update")
		self.custom_api.create_sales_tax_invoice_on_zero_tax(sg_doc, "on_submit")
		self.custom_api.cancel_related_tax_invoice(sg_doc, "before_cancel")

		# Taxes and address on the Singapore document must remain untouched
		self.assertEqual(sg_doc.taxes, ["preserved-tax-row"])
		self.assertEqual(sg_doc.company_tax_address, "")
		self.frappe.get_single.assert_not_called()

	def test_thai_company_still_requires_thai_tax_settings(self):
		self.frappe.get_single = MagicMock(
			return_value=types.SimpleNamespace(company_accounts=[])
		)
		th_doc = types.SimpleNamespace(
			doctype="Sales Invoice",
			name="SINV-GO-0001",
			company="GO Corporation Co., Ltd.",
			flags=types.SimpleNamespace(from_repost=False),
		)
		with self.assertRaises(RuntimeError):
			self.custom_api.validate_sales_tax_invoice_zero_tax(th_doc, "validate")
		self.frappe.get_single.assert_called_once_with("Thai Tax Settings")


if __name__ == "__main__":
	unittest.main()
