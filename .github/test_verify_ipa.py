import plistlib
import unittest
from pathlib import Path

from verify_ipa import check_extension, check_settings


class Widget(unittest.TestCase):
    def setUp(self):
        self.info = {
            "CFBundleIdentifier": "me.dev-rafi.rafisign.LiveWidget",
            "CFBundleExecutable": "LiveWidgetExtension",
            "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
        }

    def test_template_matches_widget(self):
        template = Path(__file__).parent / "sidelc/LiveWidgetExtension_adhoc.xml"
        entitlements = plistlib.loads(template.read_bytes())
        check_extension("LiveWidgetExtension", self.info)
        self.assertEqual(entitlements["application-identifier"],
                         entitlements["com.apple.developer.team-identifier"] + "." +
                         self.info["CFBundleIdentifier"])
        self.assertIn("group.com.SideStore.SideStore",
                      entitlements["com.apple.security.application-groups"])

    def test_split_toggle_from_2611(self):
        with self.assertRaises(ValueError):
            check_settings({"PreferenceSpecifiers": [
                {"Type": "PSToggleSwitchSpecifier"}, {"Key": "LCOpenSideStore"}]})
        check_settings({"PreferenceSpecifiers": [
            {"Type": "PSToggleSwitchSpecifier", "Key": "LCOpenSideStore"}]})

    def test_wrong_id_rejected(self):
        self.info["CFBundleIdentifier"] = "com.kdt.livecontainer.LiveWidget"
        with self.assertRaises(ValueError):
            check_extension("LiveWidgetExtension", self.info)


if __name__ == "__main__":
    unittest.main()
