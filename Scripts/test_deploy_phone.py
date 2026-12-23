import json
import plistlib
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

import deploy_phone as d
import pelican_renew as r


class DeploymentTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.primary = self.root / "primary"
        self.primary.mkdir()
        self.state = self.root / "secondary"
        self.state.mkdir()
        self.primary_record = dict(team="FIRSTTEAM1", udid="first", url="original")
        r.save(self.primary / "installed.json", self.primary_record)
        self.mock(r, "STATE", self.primary)
        self.mock(r, "SECONDARY_STATE", self.state)
        self.phone = dict(udid="second", team="SECOND1234", url=None)
        self.mock(r, "device", return_value={"hardwareProperties": {"udid": "second", "reality": "physical", "deviceType": "iPhone"}})
        self.local = self.root / "Local.xcconfig"
        self.stem = "123-sample"
        self.local.write_text("PELICAN_GMAIL_CLIENT_ID_STEM = " + self.stem)
        self.app_id = r.SECONDARY_APP
        self.app = self.state / "BuildData/Build/Products/Debug-iphoneos/PelicanReader.app"
        self.share = self.app / "PlugIns/PelicanShare.appex"
        self.share.mkdir(parents=True)
        self.write_bundle(self.app, self.app_id)
        self.write_bundle(self.share, self.app_id + ".Share")
        (self.app / "BuildInfo.plist").write_bytes(plistlib.dumps(dict(revision="new")))
        self.mock(d.setup, "export_source", side_effect=lambda dest, *_: dest.mkdir())
        self.mock(d.setup, "resolve_packages")
        self.build = self.mock(d.signing, "_build")
        self.dates = {key: int(time.time()) + 6 * r.DAY for key in (self.app_id, self.app_id + ".Share")}
        self.mock(d.signing, "inspect_app", return_value=self.dates)
        self.url = self.mock(r, "current_url", side_effect=[None, None, "installed"])
        self.install = self.mock(r, "install", return_value="installed")
        self.mock(r, "require_idle")

    def mock(self, *args, **kwargs):
        p = patch.object(*args, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def write_bundle(self, bundle, bundle_id):
        info = dict(CFBundleIdentifier=bundle_id, PelicanAppGroup="group." + self.app_id,
                    GIDClientID=self.stem + ".apps.googleusercontent.com",
                    CFBundleURLTypes=[dict(CFBundleURLSchemes=["com.googleusercontent.apps." + self.stem])])
        (bundle / "Info.plist").write_bytes(plistlib.dumps(info))

    def deploy(self, enrolling=True):
        return d.deploy(self.state, self.app_id, self.phone, self.local, "new", enrolling)

    def test_device_and_team_must_both_be_distinct(self):
        self.assertEqual(d.enrollment("second", "SECOND1234"), self.phone)
        with self.assertRaisesRegex(RuntimeError, "different"):
            d.enrollment("second", "FIRSTTEAM1")
        r.device.return_value["hardwareProperties"]["udid"] = "first"
        with self.assertRaisesRegex(RuntimeError, "different"):
            d.enrollment("first", "SECOND1234")

    def test_new_enrollment_pins_both_identities_and_starts_only_secondary_job(self):
        self.deploy()
        self.build.assert_called_once()
        self.assertTrue(self.build.call_args.kwargs["register"])
        self.install.assert_called_once_with("second", self.app, self.app_id)
        self.assertEqual(json.loads((self.state / "installed.json").read_text())["expires"], self.dates)
        self.assertEqual(json.loads((self.primary / "installed.json").read_text()), self.primary_record)
        plist = self.root / "job.plist"
        d.setup.prepare_job(self.state, self.app_id, plist)
        job = plistlib.loads(plist.read_bytes())
        self.assertEqual(job["Label"], self.app_id + ".renew")
        self.assertIn("--secondary", job["ProgramArguments"])
        self.assertEqual(job["StartInterval"], 840)
        self.assertGreater(json.loads((self.state / "installed.json").read_text())["installed_at"], 0)

    def test_primary_checks_every_fifteen_minutes(self):
        plist = self.root / "primary.plist"
        d.setup.prepare_job(self.primary, r.APP, plist)
        self.assertEqual(plistlib.loads(plist.read_bytes())["StartInterval"], 900)

    def test_existing_app_is_never_adopted_as_fresh(self):
        self.url.side_effect = ["unexpected"]
        with self.assertRaisesRegex(RuntimeError, "Unexpected installation"):
            self.deploy()
        self.build.assert_not_called()

    def test_mismatched_google_client_stops_before_install(self):
        self.local.write_text("PELICAN_GMAIL_CLIENT_ID_STEM = 456-other")
        with self.assertRaisesRegex(RuntimeError, "Gmail"):
            self.deploy()
        self.install.assert_not_called()

    def test_mismatched_share_bundle_rejected(self):
        self.write_bundle(self.share, r.APP + ".Share")
        with self.assertRaisesRegex(RuntimeError, "identity"):
            self.deploy()
        self.install.assert_not_called()

    def test_successful_install_pinned_even_when_phone_disconnects_afterwards(self):
        self.url.side_effect = [None, None, RuntimeError("offline")]
        url = self.deploy()
        plist = self.root / "job.plist"
        bootstrap = self.mock(d.subprocess, "run")
        with self.assertRaisesRegex(RuntimeError, "offline"):
            d.finish_install(self.state, self.app_id, plist, "second", url, True)
        self.assertTrue(plist.exists())
        bootstrap.assert_called_once()
        self.assertEqual(json.loads((self.state / "installed.json").read_text())["url"], "installed")
        self.assertTrue((self.state / "source").exists())

    def test_failed_update_preserves_pin_and_can_retry(self):
        self.phone.update(url="previous", expires=self.dates, revision="old")
        r.save(self.state / "installed.json", self.phone)
        (self.state / "source").mkdir()
        (self.state / "source/previous").touch()
        self.url.side_effect = ["previous"] * 4 + ["installed"]
        self.install.side_effect = [RuntimeError("busy"), "installed"]
        with self.assertRaisesRegex(RuntimeError, "busy"):
            self.deploy(False)
        self.assertTrue((self.state / "source/previous").exists())
        self.assertEqual(json.loads((self.state / "installed.json").read_text()), self.phone)
        self.deploy(False)
        self.assertFalse(self.build.call_args.kwargs["register"])
        self.assertEqual(json.loads((self.state / "installed.json").read_text())["revision"], "new")
        self.assertTrue(any(self.state.glob("before-deploy-*/source/previous")))
