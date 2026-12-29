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

            old_120 = root / "usr/lib/systemd/user/org.gnome.Shell@wayland.service.d/10-gts9wifi-120hz.conf"
            old_120.parent.mkdir(parents=True)
            old_120.write_text("[Service]\nEnvironment=CLUTTER_PAINT=disable-dynamic-max-render-time\n", encoding="utf-8")

            fstab = root / "etc/fstab"
            fstab.parent.mkdir(parents=True, exist_ok=True)
            fstab.write_text(
                "LABEL=GTS9W_ROOT\t/\text4\tdefaults,noatime,errors=remount-ro\t0 1\n"
                "LABEL=GTS9W_BOOT\t/boot\text4\tdefaults,noatime\t0 2\n",
                encoding="utf-8",
            )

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
            self.assertIn("COMPOSITOR_UCLAMP_PERFORMANCE", pp)

            new_120 = root / "usr/lib/systemd/user/org.gnome.Shell@.service.d/10-gts9wifi-120hz.conf"
            self.assertTrue(new_120.is_file())
            self.assertIn("disable-dynamic-max-render-time", new_120.read_text(encoding="utf-8"))
            self.assertFalse(old_120.exists())

            udev = (root / "usr/lib/udev/rules.d/71-gts9wifi-mmc-readahead.rules").read_text(encoding="utf-8")
            self.assertIn('ATTR{queue/scheduler}="bfq"', udev)
            self.assertIn('ENV{ID_BUS}=="usb"', udev)
            self.assertIn('ATTR{bInterfaceClass}=="08"', udev)

            hide = (root / "usr/lib/udev/rules.d/90-gts9wifi-hide-android.rules").read_text(encoding="utf-8")
            self.assertIn('KERNELS=="*ufshc*"', hide)
            self.assertNotIn('KERNEL=="sd[a-f]*"', hide)

            gadget = root / "usr/libexec/gts9wifi-usb-gadget"
            self.assertTrue(gadget.is_file())
            self.assertEqual(stat.S_IMODE(gadget.stat().st_mode), 0o755)
            self.assertIn("is_usb_root", gadget.read_text(encoding="utf-8"))

            u2a = root / "usr/local/sbin/ubuntu-to-android"
            self.assertTrue(u2a.is_file())
            self.assertEqual(stat.S_IMODE(u2a.stat().st_mode), 0o755)
            self.assertIn("is_internal_ufs_part", u2a.read_text(encoding="utf-8"))

            osk = root / "usr/local/bin/gts9wifi-install-tabula-osk"
            self.assertTrue(osk.is_file())
            self.assertEqual(stat.S_IMODE(osk.stat().st_mode), 0o755)
            self.assertIn("tabula-osk@besho-sho", osk.read_text(encoding="utf-8"))

            extras = root / "usr/local/bin/gts9wifi-install-tablet-extras"
            self.assertTrue(extras.is_file())
            self.assertEqual(stat.S_IMODE(extras.stat().st_mode), 0o755)
            self.assertIn("com.github.flxzt.rnote", extras.read_text(encoding="utf-8"))

            upower = (root / "etc/UPower/UPower.conf.d/90-gts9wifi-critical-battery.conf").read_text(encoding="utf-8")
            self.assertIn("PercentageAction=5", upower)
            self.assertIn("CriticalPowerAction=PowerOff", upower)

            sync_hook = root / "usr/lib/systemd/system-sleep/90-gts9wifi-sync"
            self.assertTrue(sync_hook.is_file())
            self.assertEqual(stat.S_IMODE(sync_hook.stat().st_mode), 0o755)

            haptic = root / "usr/libexec/gts9wifi-haptic"
            self.assertTrue(haptic.is_file())
            self.assertEqual(stat.S_IMODE(haptic.stat().st_mode), 0o755)

            self.assertEqual((root / "etc/default/apport").read_text(encoding="utf-8").strip().splitlines()[-1], "enabled=0")
            self.assertIn('Unattended-Upgrade "0"', (root / "etc/apt/apt.conf.d/20auto-upgrades").read_text(encoding="utf-8"))
            self.assertIn("min-width: 14px", (root / "etc/skel/.config/gtk-4.0/gtk.css").read_text(encoding="utf-8"))
            gtk3_css = (root / "etc/skel/.config/gtk-3.0/gtk.css").read_text(encoding="utf-8")
            self.assertIn("decoration:backdrop", gtk3_css)
            self.assertIn("box-shadow: 0 0 0 1px", gtk3_css)

            chromium_cfg = root / "etc/chromium.d/90-gts9wifi"
            self.assertTrue(chromium_cfg.is_file())
            chromium_text = chromium_cfg.read_text(encoding="utf-8")
            self.assertIn("unset TU_DEBUG", chromium_text)
            self.assertIn("--disk-cache-size=268435456", chromium_text)
            sh_res = subprocess.run(
                ["sh", "-c", f'TU_DEBUG=flushall; export TU_DEBUG; . "{chromium_cfg}"; printf "%s|%s" "${{TU_DEBUG:-UNSET}}" "$CHROMIUM_FLAGS"'],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(sh_res.returncode, 0, sh_res.stderr)
            self.assertTrue(sh_res.stdout.startswith("UNSET|"), sh_res.stdout)
            self.assertIn("--disk-cache-dir=/tmp/chromium-cache-", sh_res.stdout)

            zram_sysctl = (root / "etc/sysctl.d/90-gts9wifi-zram.conf").read_text(encoding="utf-8")
            self.assertIn("vm.watermark_boost_factor = 0", zram_sysctl)
            self.assertIn("vm.watermark_scale_factor = 125", zram_sysctl)

            thp_cfg = (root / "etc/tmpfiles.d/90-gts9wifi-thp.conf").read_text(encoding="utf-8")
            self.assertIn("/sys/kernel/mm/transparent_hugepage/enabled - - - - madvise", thp_cfg)
            self.assertIn("/sys/kernel/mm/transparent_hugepage/defrag - - - - madvise", thp_cfg)

            ls_cfg = (root / "usr/lib/systemd/user/localsearch-3.service.d/10-gts9wifi-idle.conf").read_text(encoding="utf-8")
            self.assertIn("IOSchedulingClass=idle", ls_cfg)
            self.assertIn("CPUQuota=15%", ls_cfg)
            self.assertIn("MemoryHigh=256M", ls_cfg)

            kfrag = (REPO / "kernel/config/config-gts9wifi-ubuntu.fragment").read_text(encoding="utf-8")
            for sym in (
                "CONFIG_LRU_GEN=y",
                "CONFIG_LRU_GEN_ENABLED=y",
                "CONFIG_TRANSPARENT_HUGEPAGE_MADVISE=y",
                "CONFIG_QCOM_ICC_BWMON=y",
                "CONFIG_TCP_CONG_BBR=y",
                "CONFIG_NET_SCH_FQ=y",
                "CONFIG_NET_SCH_FQ_CODEL=y",
                "CONFIG_NTSYNC=y",
            ):
                self.assertIn(sym, kfrag)

            polish_js = (root / "usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/tabletPolish.js").read_text(encoding="utf-8")
            self.assertIn("ExtraDim", polish_js)
            self.assertIn("DoubleTapTopBarSleep", polish_js)
            self.assertIn("PortraitSplitScreen", polish_js)
            self.assertIn("ScreenshotBridge", polish_js)
            self.assertIn("Confirm: Switch to Android?", polish_js)
            self.assertIn("Confirm: Reboot to Recovery?", polish_js)

            pk_py = (root / "usr/libexec/gts9wifi-power-key").read_text(encoding="utf-8")
            self.assertIn("org.gnome.Shell.Extensions.Gts9wifi", pk_py)
            self.assertIn("org.freedesktop.portal.Screenshot", pk_py)

            ext_schema = (root / "usr/share/glib-2.0/schemas/org.gnome.shell.extensions.gts9wifi.gschema.xml").read_text(encoding="utf-8")
            self.assertIn("extra-dim-enabled", ext_schema)
            self.assertIn("double-tap-topbar-sleep", ext_schema)
            self.assertIn("portrait-split-screen", ext_schema)

            wayland_env = (root / "etc/environment.d/62-gts9wifi-wayland.conf").read_text(encoding="utf-8")
            self.assertIn("ELECTRON_OZONE_PLATFORM_HINT=auto", wayland_env)
            self.assertIn('QT_QPA_PLATFORM="wayland;xcb"', wayland_env)
            self.assertIn("MOZ_ENABLE_WAYLAND=1", wayland_env)
            self.assertIn("SDL_VIDEODRIVER=wayland,x11", wayland_env)

            recovery_sudo = root / "etc/sudoers.d/gts9wifi-recovery"
            self.assertTrue(recovery_sudo.is_file())
            self.assertEqual(stat.S_IMODE(recovery_sudo.stat().st_mode), 0o440)
            self.assertIn("/usr/bin/systemctl reboot recovery", recovery_sudo.read_text(encoding="utf-8"))

            thermal = root / "usr/libexec/gts9wifi-thermal-charge"
            self.assertTrue(thermal.is_file())
            self.assertEqual(stat.S_IMODE(thermal.stat().st_mode), 0o755)
            self.assertTrue((root / "usr/lib/systemd/system/gts9wifi-thermal-charge.service").is_file())
            thermal_want = root / "etc/systemd/system/multi-user.target.wants/gts9wifi-thermal-charge.service"
            self.assertTrue(thermal_want.is_symlink())
            self.assertEqual(str(thermal_want.readlink()), "/usr/lib/systemd/system/gts9wifi-thermal-charge.service")

            bt_ap = root / "usr/libexec/gts9wifi-bt-autopause"
            self.assertTrue(bt_ap.is_file())
            self.assertEqual(stat.S_IMODE(bt_ap.stat().st_mode), 0o755)
            self.assertTrue((root / "usr/lib/systemd/user/gts9wifi-bt-autopause.service").is_file())
            bt_want = root / "etc/systemd/user/graphical-session.target.wants/gts9wifi-bt-autopause.service"
            self.assertTrue(bt_want.is_symlink())
            self.assertEqual(str(bt_want.readlink()), "/usr/lib/systemd/user/gts9wifi-bt-autopause.service")

            ff = (root / "etc/firefox/policies/policies.json").read_text(encoding="utf-8")
            self.assertIn("browser.cache.disk.enable", ff)
            self.assertIn("browser.uidensity", ff)
            self.assertIn("widget.use-xdg-desktop-portal.file-picker", ff)

            jd = (root / "etc/systemd/journald.conf.d/20-gts9wifi-sdcard.conf").read_text(encoding="utf-8")
            self.assertIn("SyncIntervalSec=5m", jd)

            gschema = (root / "usr/share/glib-2.0/schemas/98-gts9wifi-device.gschema.override").read_text(encoding="utf-8")
            self.assertIn("font-antialiasing='grayscale'", gschema)
            self.assertIn("color-scheme='prefer-dark'", gschema)
            self.assertIn("dock-fixed=false", gschema)

            gsk = (root / "etc/environment.d/61-gts9wifi-gsk.conf").read_text(encoding="utf-8")
            self.assertIn("GSK_RENDERER=vulkan", gsk)
            self.assertIn("TU_DEBUG=flushall", gsk)
            # gts9wifi-steam is optional and must not be created if absent.
            steam = root / "usr/libexec/gts9wifi-steam"
            self.assertFalse(steam.exists())

            dock = (root / "usr/share/glib-2.0/schemas/99-gts9wifi-android.gschema.override").read_text(encoding="utf-8")
            self.assertIn("tab9-extras.desktop", dock)
            self.assertIn("org.gnome.Software.desktop", dock)

            updated_fstab = fstab.read_text(encoding="utf-8")
            self.assertIn("lazytime", updated_fstab)
            self.assertNotIn("commit=60", updated_fstab)
            self.assertIn("LABEL=GTS9W_BOOT", updated_fstab)

            backups = list((root / "var/backups").glob("gts9wifi-device-updates-*/etc/apt/preferences.d/gts9wifi-sensors"))
            self.assertEqual(len(backups), 1)
            self.assertEqual(backups[0].read_text(encoding="utf-8"), "Package: iio-sensor-proxy\n")

            old_120_backups = list((root / "var/backups").glob("gts9wifi-device-updates-*/usr/lib/systemd/user/org.gnome.Shell@wayland.service.d/10-gts9wifi-120hz.conf"))
            self.assertEqual(len(old_120_backups), 1)

            # Re-running with an existing gts9wifi-steam updates it and stays idempotent on fstab.
            steam.parent.mkdir(parents=True, exist_ok=True)
            steam.write_text("#!/bin/bash\n# old steam\n", encoding="utf-8")
            res2 = subprocess.run(
                ["bash", str(SCRIPT), "--root", td],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(res2.returncode, 0, res2.stderr)
            self.assertEqual(fstab.read_text(encoding="utf-8").count("lazytime"), 1)
            self.assertIn("unset TU_DEBUG", steam.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
