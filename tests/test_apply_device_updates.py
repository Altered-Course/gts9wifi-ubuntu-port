#!/usr/bin/env python3
"""Unit tests for scripts/apply-device-updates.sh."""

from pathlib import Path
import stat
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "apply-device-updates.sh"


class TestApplyDeviceUpdates(unittest.TestCase):
    def test_help_and_dry_run(self):
        res = subprocess.run(
            ["bash", str(SCRIPT), "--help"],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("--ssh USER@HOST", res.stdout)

        with tempfile.TemporaryDirectory() as td:
            res = subprocess.run(
                ["bash", str(SCRIPT), "--root", td, "--dry-run"],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("[dry-run]", res.stdout)
            self.assertEqual(list(Path(td).iterdir()), [])

    def test_refuses_non_tablet_host_without_force(self):
        # Running against live / on a normal build host must refuse cleanly.
        if Path("/usr/libexec/gts9wifi-device-control").exists():
            self.skipTest("running on an actual gts9wifi host")
        res = subprocess.run(
            ["bash", str(SCRIPT), "--dry-run"],
            capture_output=True, text=True, check=False,
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("does not look like a gts9wifi", res.stderr)

    def test_installs_files_and_backs_up_existing(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            old_pin = root / "etc/apt/preferences.d/gts9wifi-sensors"
            old_pin.parent.mkdir(parents=True)
            old_pin.write_text("Package: iio-sensor-proxy\n", encoding="utf-8")

            res = subprocess.run(
                ["bash", str(SCRIPT), "--root", td],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)

            doctor = root / "usr/bin/gts9wifi-doctor"
            self.assertTrue(doctor.is_file())
            self.assertEqual(stat.S_IMODE(doctor.stat().st_mode), 0o755)

            new_pin = old_pin.read_text(encoding="utf-8")
            self.assertIn("hexagonrpcd", new_pin)

            pp = (root / "usr/libexec/gts9wifi-power-profile").read_text(encoding="utf-8")
            self.assertIn("org.freedesktop.UPower.PowerProfiles", pp)

            dock = (root / "usr/share/glib-2.0/schemas/99-gts9wifi-android.gschema.override").read_text(encoding="utf-8")
            self.assertIn("tab9-extras.desktop", dock)
            self.assertIn("org.gnome.Software.desktop", dock)

            backups = list((root / "var/backups").glob("gts9wifi-device-updates-*/etc/apt/preferences.d/gts9wifi-sensors"))
            self.assertEqual(len(backups), 1)
            self.assertEqual(backups[0].read_text(encoding="utf-8"), "Package: iio-sensor-proxy\n")


if __name__ == "__main__":
    unittest.main()
