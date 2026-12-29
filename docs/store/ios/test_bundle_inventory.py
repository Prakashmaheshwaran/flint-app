import copy
import importlib.util
import plistlib
import tempfile
import unittest
from pathlib import Path

from bundle_inventory import built_bundles, shipping_targets


def load_verify_release_binaries():
    path = Path(__file__).resolve().with_name("verify-release-binaries.py")
    spec = importlib.util.spec_from_file_location("verify_release_binaries", path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


class BundleInventoryTests(unittest.TestCase):
    def spec(self):
        def target(kind, identifier):
            return {"type": kind, "platform": "iOS", "settings": {
                "base": {"PRODUCT_BUNDLE_IDENTIFIER": identifier}}}
        targets = {"Flint": target("application", "app.flint.focus")}
        for suffix in ["monitor", "report", "shield-config", "shield-action", "widgets"]:
            targets[suffix] = target("app-extension", f"app.flint.focus.{suffix}")
        targets["Flint"]["dependencies"] = [{"target": name} for name in targets if name != "Flint"]
        targets["Tests"] = target("bundle.unit-test", "app.flint.focus.tests")
        return {"name": "Flint", "targets": targets}

    def write_bundle(self, directory, identifier):
        directory.mkdir(parents=True)
        with (directory / "Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundleIdentifier": identifier}, stream)

    def test_sixth_extension_is_derived_and_tests_excluded(self):
        targets = shipping_targets(self.spec())
        self.assertEqual(len(targets), 6)
        self.assertEqual(targets["widgets"], "app.flint.focus.widgets")
        self.assertNotIn("Tests", targets)

    def test_future_extension_needs_no_python_inventory_change(self):
        spec = self.spec()
        spec["targets"]["future"] = copy.deepcopy(spec["targets"]["widgets"])
        spec["targets"]["future"]["settings"]["base"]["PRODUCT_BUNDLE_IDENTIFIER"] += ".future"
        spec["targets"]["Flint"]["dependencies"].append({"target": "future"})
        self.assertEqual(len(shipping_targets(spec)), 7)

    def test_declared_but_unembedded_extension_is_rejected(self):
        spec = self.spec()
        spec["targets"]["Flint"]["dependencies"].pop()
        with self.assertRaisesRegex(ValueError, "missing from host embedding"):
            shipping_targets(spec)

    def test_explicit_embed_false_is_rejected(self):
        spec = self.spec()
        spec["targets"]["Flint"]["dependencies"][-1]["embed"] = False
        with self.assertRaises(ValueError):
            shipping_targets(spec)

    def test_duplicate_source_id_is_rejected(self):
        spec = self.spec()
        spec["targets"]["widgets"]["settings"] = spec["targets"]["monitor"]["settings"]
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            shipping_targets(spec)

    def test_missing_or_variable_source_id_is_rejected(self):
        for identifier in [None, "", "$(PRODUCT_NAME)"]:
            spec = self.spec()
            spec["targets"]["widgets"]["settings"]["base"]["PRODUCT_BUNDLE_IDENTIFIER"] = identifier
            with self.assertRaises(ValueError):
                shipping_targets(spec)

    def test_missing_widget_bundle_is_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            app = Path(temporary) / "Flint.app"
            self.write_bundle(app, "app.flint.focus")
            with self.assertRaisesRegex(ValueError, "Missing built bundles"):
                built_bundles(app, shipping_targets(self.spec()))

    def test_duplicate_or_unexpected_built_id_is_rejected(self):
        for identifier in ["app.flint.focus", "unexpected"]:
            with tempfile.TemporaryDirectory() as temporary:
                app = Path(temporary) / "Flint.app"
                self.write_bundle(app, "app.flint.focus")
                self.write_bundle(app / "PlugIns" / "bad.appex", identifier)
                with self.assertRaisesRegex(ValueError, "Unexpected or duplicate"):
                    built_bundles(app, shipping_targets(self.spec()))

    def test_every_expected_bundle_is_inspected(self):
        targets = shipping_targets(self.spec())
        with tempfile.TemporaryDirectory() as temporary:
            app = Path(temporary) / "Flint.app"
            self.write_bundle(app, targets["Flint"])
            for name, identifier in targets.items():
                if name != "Flint":
                    self.write_bundle(app / "PlugIns" / f"{name}.appex", identifier)
            self.assertEqual({entry[2] for entry in built_bundles(app, targets)}, set(targets))

    def test_host_and_extension_identifiers_cannot_be_swapped(self):
        with tempfile.TemporaryDirectory() as temporary:
            app = Path(temporary) / "Flint.app"
            self.write_bundle(app, "app.flint.focus.widgets")
            with self.assertRaisesRegex(ValueError, "wrong host/extension location"):
                built_bundles(app, shipping_targets(self.spec()))


class ReleaseBinaryScannerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.scanner = load_verify_release_binaries()

    def test_report_preview_sample_exact_line_is_flagged(self):
        strings = "\n".join([
            "FlintBrand",
            "Instagram",
            "TotalActivityView",
        ])
        self.assertTrue(self.scanner.has_report_preview_sample(strings))
        self.assertEqual(
            self.scanner.scan_bundle_text("app.flint.focus.report", "", strings),
            ["report preview sample: Instagram"],
        )

    def test_report_production_flintcore_instagram_substrings_are_not_flagged(self):
        strings = "\n".join([
            "FlintInstagram",
            "FlintInstagramRemovalResult",
            "InstagramCycle",
            "InstagramAccess",
            "InstagramRegistration",
            "Instagram preset",
            "This covers Hardcore focus sessions, plus Instagram Preset, Delayed Blocks, and Usage Cooldowns.",
            "flint.instagram.night.",
        ])
        self.assertFalse(self.scanner.has_report_preview_sample(strings))
        self.assertEqual(
            self.scanner.scan_bundle_text("app.flint.focus.report", "T _$s9FlintCore14InstagramCycleV", strings),
            [],
        )

    def test_non_report_bundles_and_fixture_regex_remain_strict(self):
        self.assertEqual(
            self.scanner.scan_bundle_text("app.flint.focus", "", "Instagram\nFlintCore"),
            [],
        )
        self.assertEqual(
            self.scanner.scan_bundle_text(
                "app.flint.focus",
                "s _$s5Flint18EmergencyPassSheetV9__preview33_ABC",
                "AuthorizationPreview\nFlintUIPreviewSession",
            ),
            ["AuthorizationPreview", "FlintUIPreview", "__preview"],
        )
        self.assertEqual(
            self.scanner.scan_bundle_text(
                "app.flint.focus.report",
                "PreviewRegistry",
                "__preview\nInstagram",
            ),
            ["PreviewRegistry", "__preview", "report preview sample: Instagram"],
        )


if __name__ == "__main__":
    unittest.main()
