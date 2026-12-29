#!/usr/bin/env python3
"""Unit tests for USB drive boot, installer, and runtime support."""

import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parent.parent


class TestUsbStorageSupport(unittest.TestCase):
    def test_shell_syntax_all_usb_scripts(self):
        posix_scripts = [
            "installer/install.sh",
            "installer/restore.sh",
            "installer/magisk/module/gts9w.sh",
            "dualboot/to-ubuntu.sh",
            "device/usr/libexec/gts9wifi-usb-gadget",
        ]
        bash_scripts = [
            "dualboot/ubuntu-to-android",
            "scripts/finish-install.sh",
            "scripts/write-ubuntu-drive.sh",
            "scripts/apply-device-updates.sh",
        ]
        for rel in posix_scripts:
            res = subprocess.run(["sh", "-n", str(REPO / rel)], capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, f"sh -n failed for {rel}: {res.stderr}")
        for rel in bash_scripts:
            res = subprocess.run(["bash", "-n", str(REPO / rel)], capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, f"bash -n failed for {rel}: {res.stderr}")

    def test_usb_gadget_skips_binding_when_root_is_on_usb(self):
        gadget = REPO / "device/usr/libexec/gts9wifi-usb-gadget"
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            fake_bin = td_path / "bin"
            fake_bin.mkdir()

            # Fake sysfs tree showing sdg under a USB host controller.
            usb_dev = td_path / "sys/devices/platform/soc@0/a600000.usb/xhci-hcd.0.auto/usb2/2-1"
            usb_block = usb_dev / "2-1:1.0/host0/target0:0:0/0:0:0:0/block/sdg"
            usb_block.mkdir(parents=True)
            (usb_dev / "idVendor").write_text("0781\n", encoding="utf-8")
            (usb_dev / "power").mkdir()
            pwr = usb_dev / "power/control"
            pwr.write_text("auto\n", encoding="utf-8")
            persist = usb_dev / "power/persist"
            persist.write_text("0\n", encoding="utf-8")
            fake_run = td_path / "run"

            def mk_tool(name: str, body: str):
                p = fake_bin / name
                p.write_text("#!/bin/sh\n" + body, encoding="utf-8")
                p.chmod(0o755)

            mk_tool("findmnt", "echo /dev/sdg3\n")
            mk_tool("lsblk", "echo sdg\n")
            mk_tool("readlink", f"echo '{usb_block}'\n")
            # Fail loudly if the script tries to touch configfs/modprobe/ip.
            for forbidden in ("modprobe", "mount", "ip"):
                mk_tool(forbidden, f"echo 'FORBIDDEN:{forbidden}' >&2; exit 99\n")

            env = dict(os.environ)
            env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
            env["GTS9W_RUN_DIR"] = str(fake_run)
            res = subprocess.run(["sh", str(gadget)], env=env, capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("root is on USB (/dev/sdg3)", res.stdout)
            self.assertEqual(pwr.read_text(encoding="utf-8").strip(), "on")
            self.assertEqual(persist.read_text(encoding="utf-8").strip(), "1")
            sleep_conf = fake_run / "systemd/sleep.conf.d/90-gts9wifi-usb-root.conf"
            self.assertTrue(sleep_conf.is_file())
            self.assertIn("AllowSuspend=no", sleep_conf.read_text(encoding="utf-8"))

    def test_write_ubuntu_drive_help_and_safety_guards(self):
        script = REPO / "scripts/write-ubuntu-drive.sh"
        self.assertTrue(bool(script.stat().st_mode & stat.S_IXUSR))

        res_help = subprocess.run(["bash", str(script), "--help"], capture_output=True, text=True)
        self.assertEqual(res_help.returncode, 0, res_help.stderr)
        self.assertIn("write-ubuntu-drive.sh", res_help.stdout)
        self.assertIn("--fingerprint", res_help.stdout)

        with tempfile.TemporaryDirectory() as td:
            fake_zip = Path(td) / "ubuntu.zip"
            fake_zip.write_bytes(b"not-a-real-zip")
            not_blk = Path(td) / "not-a-block-dev"
            not_blk.write_bytes(b"")
            res = subprocess.run(
                ["bash", str(script), "--dry-run", str(fake_zip), str(not_blk)],
                capture_output=True, text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("not a block device", res.stderr)

    def test_udev_rules_handle_usb_and_ufs_safely(self):
        hide = (REPO / "device/usr/lib/udev/rules.d/90-gts9wifi-hide-android.rules").read_text(encoding="utf-8")
        self.assertIn('KERNELS=="*ufshc*"', hide)
        self.assertIn('ENV{ID_BUS}!="usb"', hide)
        self.assertNotIn('KERNEL=="sd[a-f]*"', hide)

        tune = (REPO / "device/usr/lib/udev/rules.d/71-gts9wifi-mmc-readahead.rules").read_text(encoding="utf-8")
        self.assertIn('KERNEL=="mmcblk[0-9]"', tune)
        self.assertIn('ENV{ID_BUS}=="usb"', tune)
        self.assertIn('ATTR{bInterfaceClass}=="08"', tune)
        self.assertIn('ATTR{../power/control}="on"', tune)

    def test_android_scripts_avoid_awk_and_gadget_uses_bus_paths(self):
        for rel in (
            "installer/install.sh",
            "installer/restore.sh",
            "installer/magisk/module/gts9w.sh",
            "dualboot/to-ubuntu.sh",
        ):
            text = (REPO / rel).read_text(encoding="utf-8")
            self.assertNotRegex(text, r"(?m)^[^#\n]*\bawk\b", f"{rel} should not depend on awk (missing in Android toybox)")

        gadget = (REPO / "device/usr/libexec/gts9wifi-usb-gadget").read_text(encoding="utf-8")
        self.assertIn("/sys/bus/platform/devices/a600000.usb/power/control", gadget)
        self.assertIn("/sys/bus/platform/devices/88e8000.phy/power/control", gadget)

    def test_install_tabula_osk_syntax_help_and_dry_run(self):
        script = REPO / "scripts/install-tabula-osk.sh"
        self.assertTrue(bool(script.stat().st_mode & stat.S_IXUSR))
        res_syn = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True)
        self.assertEqual(res_syn.returncode, 0, res_syn.stderr)

        res_help = subprocess.run(["bash", str(script), "--help"], capture_output=True, text=True)
        self.assertEqual(res_help.returncode, 0, res_help.stderr)
        self.assertIn("--with-typing-booster", res_help.stdout)
        self.assertIn("--keep-qs-tile", res_help.stdout)
        self.assertNotIn("set -euo pipefail", res_help.stdout)

        res_dry = subprocess.run(
            ["bash", str(script), "--dry-run", "--with-typing-booster"],
            capture_output=True, text=True,
        )
        self.assertEqual(res_dry.returncode, 0, res_dry.stderr)
        self.assertIn("[dry-run] curl", res_dry.stdout)
        self.assertIn("[dry-run] disable Tabula OSK Quick Settings tile", res_dry.stdout)
        self.assertIn("theme 'material'", res_dry.stdout)
        self.assertIn("layout-variant 'phone'", res_dry.stdout)
        self.assertIn("swipe-typing true", res_dry.stdout)
        self.assertIn("use-typing-booster true", res_dry.stdout)

        res_keep = subprocess.run(
            ["bash", str(script), "--dry-run", "--keep-qs-tile"],
            capture_output=True, text=True,
        )
        self.assertEqual(res_keep.returncode, 0, res_keep.stderr)
        self.assertNotIn("disable Tabula OSK Quick Settings tile", res_keep.stdout)

    def test_write_ubuntu_drive_strips_btrfs_subvolume_suffix(self):
        text = (REPO / "scripts/write-ubuntu-drive.sh").read_text(encoding="utf-8")
        self.assertIn("mdev=${mdev%%[*}", text)

    def test_install_tablet_extras_syntax_list_and_dry_run(self):
        script = REPO / "scripts/install-tablet-extras.sh"
        self.assertTrue(bool(script.stat().st_mode & stat.S_IXUSR))
        res_syn = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True)
        self.assertEqual(res_syn.returncode, 0, res_syn.stderr)

        res_help = subprocess.run(["bash", str(script), "--help"], capture_output=True, text=True)
        self.assertEqual(res_help.returncode, 0, res_help.stderr)
        self.assertIn("--extensions", res_help.stdout)
        self.assertIn("--mesa-fresh", res_help.stdout)
        self.assertNotIn("set -euo pipefail", res_help.stdout)

        res_list = subprocess.run(["bash", str(script), "--list"], capture_output=True, text=True)
        self.assertEqual(res_list.returncode, 0, res_list.stderr)
        self.assertIn("quick-settings-audio-panel@rayzeq.github.io", res_list.stdout)
        self.assertIn("com.github.flxzt.rnote", res_list.stdout)
        self.assertIn("kisak-mesa", res_list.stdout)

        res_dry = subprocess.run(
            ["bash", str(script), "--dry-run", "--all"],
            capture_output=True, text=True,
        )
        self.assertEqual(res_dry.returncode, 0, res_dry.stderr)
        self.assertIn("[dry-run] gnome-extensions enable blur-my-shell@aunetx", res_dry.stdout)
        self.assertIn("static-blur=true", res_dry.stdout)
        self.assertIn("com.github.flxzt.rnote", res_dry.stdout)
        self.assertIn("org.kde.krita", res_dry.stdout)
        self.assertIn("info.febvre.Komikku", res_dry.stdout)
        self.assertNotIn("ppa:kisak/kisak-mesa", res_dry.stdout)

        res_mesa = subprocess.run(
            ["bash", str(script), "--dry-run", "--mesa-fresh"],
            capture_output=True, text=True,
        )
        self.assertEqual(res_mesa.returncode, 0, res_mesa.stderr)
        self.assertIn("[dry-run] sudo add-apt-repository -y ppa:kisak/kisak-mesa", res_mesa.stdout)


if __name__ == "__main__":
    unittest.main()
