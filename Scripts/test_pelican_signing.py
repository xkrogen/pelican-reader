import signal
import subprocess
import unittest
from datetime import datetime, timezone
from pathlib import Path
from plistlib import dumps, loads
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

import pelican_signing as signing


TEAM = "TESTTEAM01"
DEVICE = "test-device-01"
EXPIRATION = datetime(2030, 1, 22, 15, 40, tzinfo=timezone.utc)
EPOCH = int(EXPIRATION.timestamp())
GROUPS = "com.apple.security.application-groups"
SECONDARY_APP_ID = "io.github.xkrogen.PelicanReader.Secondary"
SECONDARY_SHARE_ID = f"{SECONDARY_APP_ID}.Share"
SECONDARY_GROUP = f"group.{SECONDARY_APP_ID}"


def entitlements(bundle_id, team=TEAM, *, app_group=signing.APP_GROUP):
    return {
        "application-identifier": f"{team}.{bundle_id}",
        "com.apple.developer.team-identifier": team,
        GROUPS: [app_group],
    }


def profile(bundle_id, team=TEAM, devices=None, *, app_group=signing.APP_GROUP):
    return {
        "TeamIdentifier": [team],
        "ProvisionedDevices": [DEVICE] if devices is None else devices,
        "Entitlements": entitlements(bundle_id, team, app_group=app_group),
        "ExpirationDate": EXPIRATION.replace(tzinfo=None),
    }


class SigningTests(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.home = Path(temporary.name).resolve()
        self.state = self.home / "state"
        self.state.mkdir()
        self.root = self.home / "source"
        (self.root / "Config").mkdir(parents=True)
        (self.root / "Config/Local.xcconfig").touch()
        self.app = self.state / "BuildData/Build/Products/Debug-iphoneos/PelicanReader.app"
        self.share = self.app / "PlugIns/PelicanShare.appex"
        self.signed = {}
        self.write_bundles(signing.APP_ID, signing.SHARE_ID, signing.APP_GROUP)
        self.cache = self.home / "Library/Developer/Xcode/UserData/Provisioning Profiles"
        self.cache.mkdir(parents=True)
        self.old = {
            self.cache / "app.mobileprovision": dumps(profile(signing.APP_ID)),
            self.cache / "share.mobileprovision": dumps(profile(signing.SHARE_ID)),
        }
        for path, payload in self.old.items():
            path.write_bytes(payload)
        self.tools = self.enter(patch.object(signing, "_tool", side_effect=self.run_tool))
        self.enter(patch.object(Path, "home", return_value=self.home))

    def write_bundles(self, app_id, share_id, app_group):
        for bundle, bundle_id in ((self.app, app_id), (self.share, share_id)):
            bundle.mkdir(parents=True, exist_ok=True)
            (bundle / "Info.plist").write_bytes(dumps({"CFBundleIdentifier": bundle_id}))
            (bundle / "embedded.mobileprovision").write_bytes(dumps(profile(bundle_id, app_group=app_group)))
            self.signed[bundle] = entitlements(bundle_id, app_group=app_group)

    def enter(self, context):
        instance = context.__enter__()
        self.addCleanup(context.__exit__, None, None, None)
        return instance

    def run_tool(self, command, error):
        path = Path(command[-1])
        if command[:4] == ["/usr/bin/codesign", "--verify", "--deep", "--strict"]:
            self.assertEqual(path, self.app)
            return b""
        if command[:5] == ["/usr/bin/codesign", "--display", "--entitlements", "-", "--xml"]:
            return dumps(self.signed[path])
        if command[:4] == ["/usr/bin/security", "cms", "-D", "-i"]:
            return path.read_bytes()
        self.fail("Unexpected signing tool invocation")

    def refresh(self, previous=None):
        if previous is None:
            previous = {signing.APP_ID: EPOCH - 86_400, signing.SHARE_ID: EPOCH - 86_400}
        with patch.object(signing.time, "time", return_value=EPOCH - signing.MINIMUM_LIFETIME):
            return signing.refresh(self.root, self.state, TEAM, DEVICE, previous)

    def assert_restored(self):
        for path, payload in self.old.items():
            self.assertEqual(path.read_bytes(), payload)
        self.assertFalse((self.state / "signing-profile-backup").exists())

    def test_inspects_both_bundles_and_returns_utc_expiration(self):
        self.assertEqual(
            signing.inspect_app(self.app, TEAM, DEVICE),
            {signing.APP_ID: EPOCH, signing.SHARE_ID: EPOCH},
        )
        self.assertEqual(self.tools.call_args_list[0].args[0][1:4], ["--verify", "--deep", "--strict"])

    def test_rejects_share_extension_with_wrong_bundle_identifier(self):
        (self.share / "Info.plist").write_bytes(dumps({"CFBundleIdentifier": signing.APP_ID}))
        with self.assertRaises(signing.SigningError):
            signing.inspect_app(self.app, TEAM, DEVICE)

    def test_rejects_mismatched_signed_entitlements(self):
        for key, value in (
            ("application-identifier", f"{TEAM}.{signing.APP_ID}"),
            ("com.apple.developer.team-identifier", "OTHERTEAM1"),
            (GROUPS, [signing.APP_GROUP, "group.other"]),
        ):
            with self.subTest(key=key):
                self.signed[self.share] = entitlements(signing.SHARE_ID)
                self.signed[self.share][key] = value
                with self.assertRaises(signing.SigningError):
                    signing.inspect_app(self.app, TEAM, DEVICE)

    def test_rejects_unmatched_embedded_profiles(self):
        for value in (
            profile(signing.APP_ID),
            profile(signing.SHARE_ID, team="OTHERTEAM1"),
            profile(signing.SHARE_ID, devices=[f"{DEVICE}-other"]),
            {**profile(signing.SHARE_ID), "Entitlements": {**entitlements(signing.SHARE_ID), GROUPS: []}},
        ):
            with self.subTest(profile=value):
                (self.share / "embedded.mobileprovision").write_bytes(dumps(value))
                with self.assertRaises(signing.SigningError):
                    signing.inspect_app(self.app, TEAM, DEVICE)

    def test_refresh_only_moves_matching_cache_entries(self):
        unrelated = {
            "other-app.mobileprovision": dumps(profile(f"{signing.APP_ID}.Other")),
            "other-team.mobileprovision": dumps(profile(signing.APP_ID, team="OTHERTEAM1")),
            "other-phone.mobileprovision": dumps(profile(signing.APP_ID, devices=[f"{DEVICE}-other"])),
            "wildcard.mobileprovision": dumps(profile("io.github.xkrogen.*")),
            "invalid.mobileprovision": b"not a profile",
        }
        for name, payload in unrelated.items():
            (self.cache / name).write_bytes(payload)
        (self.cache / "alias.mobileprovision").symlink_to(next(iter(self.old)))

        def build(root, state, team, udid, app_id):
            self.assertEqual((root, state, team, udid), (self.root, self.state, TEAM, DEVICE))
            self.assertEqual(app_id, signing.APP_ID)
            self.assertTrue(all(not path.exists() for path in self.old))
            for name, payload in unrelated.items():
                self.assertEqual((self.cache / name).read_bytes(), payload)
            self.assertTrue((self.cache / "alias.mobileprovision").is_symlink())
            (self.cache / "new.mobileprovision").write_bytes(dumps(profile(signing.APP_ID)))

        with patch.object(signing, "_build", side_effect=build):
            self.assertEqual(self.refresh(), self.app)
        saved = self.state / "signing-profile-previous"
        self.assertEqual({p.name: p.read_bytes() for p in saved.iterdir()}, {p.name: v for p, v in self.old.items()})
        self.assertTrue((self.cache / "new.mobileprovision").is_file())

    def test_inspects_both_secondary_bundles(self):
        self.write_bundles(SECONDARY_APP_ID, SECONDARY_SHARE_ID, SECONDARY_GROUP)
        self.assertEqual(
            signing.inspect_app(self.app, TEAM, DEVICE, app_id=SECONDARY_APP_ID),
            {SECONDARY_APP_ID: EPOCH, SECONDARY_SHARE_ID: EPOCH},
        )
        with self.assertRaisesRegex(signing.SigningError, "Unexpected app bundle identifier"):
            signing.inspect_app(self.app, TEAM, DEVICE)

    def test_secondary_rejects_primary_app_group_in_either_signature_or_profile(self):
        self.write_bundles(SECONDARY_APP_ID, SECONDARY_SHARE_ID, SECONDARY_GROUP)
        self.signed[self.share][GROUPS] = [signing.APP_GROUP]
        with self.assertRaisesRegex(signing.SigningError, "Unexpected share extension signed entitlements"):
            signing.inspect_app(self.app, TEAM, DEVICE, app_id=SECONDARY_APP_ID)

        self.signed[self.share][GROUPS] = [SECONDARY_GROUP]
        (self.share / "embedded.mobileprovision").write_bytes(dumps(profile(SECONDARY_SHARE_ID)))
        with self.assertRaisesRegex(signing.SigningError, "share extension provisioning profile lacks"):
            signing.inspect_app(self.app, TEAM, DEVICE, app_id=SECONDARY_APP_ID)

    def test_refresh_secondary_rotates_only_its_team_and_device_profiles(self):
        self.write_bundles(SECONDARY_APP_ID, SECONDARY_SHARE_ID, SECONDARY_GROUP)
        matching = {
            f"secondary-{index}.mobileprovision": dumps(profile(bundle_id, app_group=SECONDARY_GROUP))
            for index, bundle_id in enumerate((SECONDARY_APP_ID, SECONDARY_SHARE_ID))
        }
        unrelated = {
            **{path.name: payload for path, payload in self.old.items()},
            "secondary-other-team.mobileprovision": dumps(profile(SECONDARY_APP_ID, team="OTHERTEAM1")),
            "secondary-other-device.mobileprovision": dumps(profile(SECONDARY_SHARE_ID, devices=[f"{DEVICE}-other"])),
        }
        for name, payload in {**matching, **unrelated}.items():
            (self.cache / name).write_bytes(payload)

        def build(root, state, team, udid, app_id):
            self.assertEqual((root, state, team, udid, app_id), (self.root, self.state, TEAM, DEVICE, SECONDARY_APP_ID))
            self.assertEqual({path.name: path.read_bytes() for path in self.cache.iterdir()}, unrelated)

        previous = {SECONDARY_APP_ID: EPOCH - 86_400, SECONDARY_SHARE_ID: EPOCH - 86_400}
        with patch.object(signing, "_build", side_effect=build):
            with patch.object(signing.time, "time", return_value=EPOCH - signing.MINIMUM_LIFETIME):
                self.assertEqual(
                    signing.refresh(self.root, self.state, TEAM, DEVICE, previous, app_id=SECONDARY_APP_ID),
                    self.app,
                )
        saved = self.state / "signing-profile-previous"
        self.assertEqual({path.name: path.read_bytes() for path in saved.iterdir()}, matching)
        self.assertEqual({path.name: path.read_bytes() for path in self.cache.iterdir()}, unrelated)

    def test_refresh_secondary_rejects_primary_previous_expirations(self):
        previous = {signing.APP_ID: EPOCH - 86_400, signing.SHARE_ID: EPOCH - 86_400}
        with patch.object(signing, "_build") as build:
            with self.assertRaisesRegex(signing.SigningError, "Both previous provisioning expirations are required"):
                signing.refresh(self.root, self.state, TEAM, DEVICE, previous, app_id=SECONDARY_APP_ID)
        build.assert_not_called()
        self.assert_restored()

    def test_rejects_unchanged_or_short_lived_profile_and_restores_cache(self):
        with patch.object(signing, "_build"):
            previous = {signing.APP_ID: EPOCH - 86_400, signing.SHARE_ID: EPOCH}
            with self.assertRaises(signing.SigningError):
                self.refresh(previous)
            self.assert_restored()

            share_profile = self.share / "embedded.mobileprovision"
            value = loads(share_profile.read_bytes())
            value["ExpirationDate"] = datetime.fromtimestamp(EPOCH - 1, tz=timezone.utc).replace(tzinfo=None)
            share_profile.write_bytes(dumps(value))
            with self.assertRaises(signing.SigningError):
                self.refresh()
            self.assert_restored()

    def test_restores_profiles_on_sigterm_and_reinstates_previous_handler(self):
        old_handler = signal.getsignal(signal.SIGTERM)
        with patch.object(signing, "_build", side_effect=lambda *args: signal.raise_signal(signal.SIGTERM)):
            with self.assertRaisesRegex(signing.SigningError, "interrupted"):
                self.refresh()
        self.assert_restored()
        self.assertEqual(signal.getsignal(signal.SIGTERM), old_handler)

    def test_recovers_backups_from_interrupted_prior_run(self):
        backup = self.state / "signing-profile-backup"
        backup.mkdir()
        path = next(iter(self.old))
        path.rename(backup / path.name)
        with patch.object(signing, "_build", side_effect=signing.SigningError("build failed")):
            with self.assertRaisesRegex(signing.SigningError, "build failed"):
                self.refresh()
        self.assert_restored()

    def test_recovery_keeps_conflicting_cache_file_and_original_copy(self):
        path = next(iter(self.old))

        def fail_build(*args):
            path.write_bytes(b"different replacement")
            raise signing.SigningError("build failed")

        with patch.object(signing, "_build", side_effect=fail_build):
            with self.assertRaisesRegex(signing.SigningError, "Recovery copies"):
                self.refresh()
        self.assertEqual(path.read_bytes(), b"different replacement")
        self.assertEqual((self.state / "signing-profile-backup" / path.name).read_bytes(), self.old[path])
        other = next(candidate for candidate in self.old if candidate != path)
        self.assertEqual(other.read_bytes(), self.old[other])

    def test_times_out_build_privately_and_restores_cache(self):
        process = Mock(pid=1234)
        process.wait.side_effect = [subprocess.TimeoutExpired([DEVICE, TEAM], timeout=1), -9]
        with patch.object(signing.subprocess, "Popen", return_value=process) as launch:
            with patch.object(signing.os, "killpg") as kill:
                with self.assertRaisesRegex(signing.SigningError, r"timed out\. See signing-build\.log\."):
                    self.refresh()
        command = launch.call_args.args[0]
        self.assertIn(f"platform=iOS,id={DEVICE}", command)
        self.assertIn(f"DEVELOPMENT_TEAM={TEAM}", command)
        self.assertIn("-allowProvisioningUpdates", command)
        self.assertNotIn("-allowProvisioningDeviceRegistration", command)
        self.assertFalse(any(argument.startswith(("PELICAN_BUNDLE_ID=", "APP_GROUP_IDENTIFIER=")) for argument in command))
        self.assertEqual(command[command.index("-clonedSourcePackagesDirPath") + 1], str(self.state / "SourcePackages"))
        self.assertEqual((self.state / "signing-build.log").stat().st_mode & 0o777, 0o600)
        kill.assert_called_once_with(process.pid, signal.SIGKILL)
        self.assert_restored()

    def test_build_uses_secondary_settings_and_registers_only_when_requested(self):
        process = Mock()
        process.wait.return_value = 0
        for register in False, True:
            with self.subTest(register=register):
                with patch.object(signing.subprocess, "Popen", return_value=process) as launch:
                    signing._build(self.root, self.state, TEAM, DEVICE, app_id=SECONDARY_APP_ID, register=register)
                command = launch.call_args.args[0]
                self.assertIn(f"PELICAN_BUNDLE_ID={SECONDARY_APP_ID}", command)
                self.assertIn(f"APP_GROUP_IDENTIFIER={SECONDARY_GROUP}", command)
                self.assertIn("-allowProvisioningUpdates", command)
                self.assertEqual("-allowProvisioningDeviceRegistration" in command, register)


if __name__ == "__main__":
    unittest.main()
