import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
from capacites import detect_host, merge_companion_capabilities


class HostCapabilityTests(unittest.TestCase):
    def test_intel_mac_never_claims_apple_intelligence(self):
        caps = detect_host("Darwin", "x86_64", "15.5")
        self.assertTrue(caps.intel_mac)
        self.assertFalse(caps.apple_silicon)
        self.assertFalse(caps.apple_intelligence_hardware_eligible)
        self.assertFalse(caps.siri_ai_os_eligible)

    def test_apple_silicon_mac_eligibility_is_version_gated(self):
        old = detect_host("Darwin", "arm64", "14.7")
        current = detect_host("Darwin", "arm64", "26.1")
        self.assertFalse(old.apple_intelligence_hardware_eligible)
        self.assertTrue(current.apple_intelligence_hardware_eligible)
        self.assertFalse(current.siri_ai_os_eligible)

    def test_siri_ai_os_eligibility(self):
        caps = detect_host("Darwin", "arm64", "27.0")
        self.assertTrue(caps.apple_intelligence_hardware_eligible)
        self.assertTrue(caps.siri_ai_os_eligible)

    def test_companion_is_not_inferred_from_host(self):
        host = detect_host("Darwin", "x86_64", "15.5").as_dict()
        self.assertIsNone(merge_companion_capabilities(host, None)["companion"])

    def test_companion_manifest_is_allowlisted(self):
        host = detect_host("Darwin", "x86_64", "15.5").as_dict()
        result = merge_companion_capabilities(host, {
            "device_type": "iPhone", "foundation_models_available": True,
            "secret": "must-not-pass",
        })
        self.assertEqual(result["companion"]["device_type"], "iPhone")
        self.assertNotIn("secret", result["companion"])


if __name__ == "__main__":
    unittest.main()
