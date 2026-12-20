"""Local distribution checks. These fixtures never contact a store or a service."""
import copy
import unittest
from datetime import datetime, timedelta
from pathlib import Path

from check_archive import TEST_BUNDLES, configuration, info, privacy_issues, profile_issues, website
from package_full_device import BUNDLE, PUBLIC_BUNDLE, project_team, verify_development_profile
from check_device_drafts import APP


class DistributionChecks(unittest.TestCase):
    def test_device_profile_requires_current_iphone(self):
        team = "AB12345678"
        device = "SAMPLE-DEVICE"
        profile = {"TeamIdentifier": [team], "ProvisionedDevices": [device],
                   "ExpirationDate": datetime.now() + timedelta(days=2)}
        rights = {"com.apple.developer.team-identifier": team,
                  "application-identifier": team + "." + PUBLIC_BUNDLE, "get-task-allow": True}
        verify_development_profile(profile, rights, team, PUBLIC_BUNDLE, device.lower())
        for override in ({"ProvisionedDevices": ["another-phone"]}, {"TeamIdentifier": ["ZZ00000000"]},
                         {"ExpirationDate": datetime(2020, 1, 1)}):
            with self.subTest(override=override), self.assertRaises(SystemExit):
                verify_development_profile({**profile, **override}, rights, team, PUBLIC_BUNDLE, device)

    def test_standalone_identifiers_and_team(self):
        if project_team():
            self.assertRegex(project_team(), r"^[A-Z0-9]{10}$")
        self.assertEqual(APP, PUBLIC_BUNDLE)
        self.assertNotEqual(BUNDLE, PUBLIC_BUNDLE)
        for identifier in (BUNDLE, PUBLIC_BUNDLE):
            self.assertIn(identifier, TEST_BUNDLES)

    def test_client_identities_are_not_distribution_ids(self):
        for name in TEST_BUNDLES:
            with self.subTest(name=name):
                self.assertTrue(configuration(name.upper(), "https://api.company.org/v1", "", "", "AB12345678"))

    def test_public_origin_and_derived_support_links(self):
        self.assertFalse(configuration("com.company.catsdogs", "https://api.company.org/v1", "", "", "AB12345678"))
        self.assertTrue(configuration("com.company.catsdogs", "https://api.company.org/v1", "",
                                      "https://localhost/support", "AB12345678"))

    def test_reject_development_and_malformed_origins(self):
        for host in ("127.0.0.1", "127.1", "[::1]", "192.168.0.1", "224.0.0.1",
                     "dev.local", "api.example.com", "bad hostname.org", "domain..org",
                     "-missing.org", "missing-.org", "user@host.org", "host.org:65536"):
            with self.subTest(host=host):
                self.assertFalse(website(f"https://{host}/v1", api=True))
        for value in ("", None, "http://api.company.org/v1", "https://api.company.org/v2",
                      "https://api.company.org/v1?debug=true", "https://api.company.org/v1#test"):
            self.assertFalse(website(value, api=True))

    def test_development_adhoc_enterprise_and_stale_profiles(self):
        team, identifier = "AB12345678", "XY12345678.com.company.catsdogs"
        profile = {"TeamIdentifier": [team], "Entitlements": {"application-identifier": identifier},
                   "ExpirationDate": datetime.now() + timedelta(days=20)}
        self.assertFalse(profile_issues(profile, team, identifier))
        for changes in ({"ProvisionedDevices": ["fixture"]}, {"ProvisionsAllDevices": True},
                        {"ExpirationDate": datetime(2020,1,1)}, {"TeamIdentifier": ["XY12345678"]},
                        {"Entitlements": {"application-identifier": identifier, "get-task-allow": True}}):
            self.assertTrue(profile_issues({**profile, **changes}, team, identifier))
        self.assertTrue(profile_issues(profile, team, "XY12345678.com.company.other"))

    def test_bundle_privacy_contract(self):
        policy = info(Path(__file__).resolve().parents[1] / "CatsAndDogs/PrivacyInfo.xcprivacy")
        self.assertFalse(privacy_issues(policy))
        for changes in ({"NSPrivacyTracking": True}, {"NSPrivacyAccessedAPITypes": []},
                        {"NSPrivacyCollectedDataTypes": []}):
            self.assertTrue(privacy_issues({**policy, **changes}))
        changed = copy.deepcopy(policy)
        changed["NSPrivacyCollectedDataTypes"][0]["NSPrivacyCollectedDataTypeTracking"] = True
        self.assertTrue(privacy_issues(changed))


if __name__ == "__main__":
    unittest.main()
