#!/usr/bin/env python3
"""Unit tests for device/usr/bin/gts9wifi-doctor."""

from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
import json
from pathlib import Path
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parent.parent
DOCTOR_PATH = REPO / "device" / "usr" / "bin" / "gts9wifi-doctor"


def load_doctor():
    loader = SourceFileLoader("gts9wifi_doctor", str(DOCTOR_PATH))
    spec = spec_from_loader(loader.name, loader)
    mod = module_from_spec(spec)
    sys.modules[loader.name] = mod
    loader.exec_module(mod)
    return mod


doctor = load_doctor()


class FakeProbe(doctor.SystemProbe):
    def __init__(
        self,
        *,
        files=None,
        dirs=None,
        commands=None,
        which_map=None,
        uname="7.2.0-gts9wifi",
        free_gib=42.5,
    ):
        super().__init__("/")
        self.files = dict(files or {})
        self.dirs = {k: list(v) for k, v in (dirs or {}).items()}
        self.commands = dict(commands or {})
        self.which_map = dict(which_map or {})
        self._uname = uname
        self._free_gib = free_gib

    def exists(self, p: str) -> bool:
        return p in self.files or p in self.dirs

    def is_dir(self, p: str) -> bool:
        return p in self.dirs

    def read_text(self, p: str):
        return self.files.get(p)

    def list_dir(self, p: str):
        return list(self.dirs.get(p, []))

    def uname_release(self) -> str:
        return self._uname

    def which(self, cmd: str):
        return self.which_map.get(cmd)

    def disk_free_gib(self, p: str):
        return self._free_gib

    def run(self, argv, timeout=8.0):
        key = tuple(argv)
        if key in self.commands:
            return self.commands[key]
        return 1, "", f"unexpected command: {argv}"


def healthy_probe() -> FakeProbe:
    files = {
        "/etc/os-release": 'VERSION_ID="26.04"\nVERSION_CODENAME=resolute\nPRETTY_NAME="Ubuntu 26.04.1 LTS"\n',
        "/usr/lib/modules/7.2.0-gts9wifi/modules.dep": "kernel/drivers/net/wireless/ath/ath11k/ath11k.ko:\n",
        "/proc/device-tree/model": "Samsung Galaxy Tab S9 Wi-Fi (SM-X710)\x00",
        "/boot/dtbs/sm8550-samsung-gts9wifi.dtb": "",
        "/proc/swaps": "Filename\tType\tSize\n/dev/zram0\tpartition\t5800000\n",
        "/sys/block/zram0/comp_algorithm": "lzo-rle [zstd]",
        "/proc/mounts": "\n".join([
            "/dev/mmcblk1p3 / ext4 rw,noatime 0 0",
            "/dev/mmcblk1p2 /boot ext4 rw,noatime 0 0",
            "/dev/mapper/vendor /vendor ext4 ro,nosuid,nodev 0 0",
            "/dev/sda10 /vendor/dsp ext4 ro,noload 0 0",
            "/dev/sda11 /vendor/firmware_mnt vfat ro 0 0",
            "/dev/sda12 /mnt/vendor/persist ext4 ro,noload,nosuid 0 0",
        ]),
        "/dev/disk/by-label/GTS9W_BACK": "",
        "/dev/dri/renderD128": "",
        "/sys/class/backlight/ae94000.dsi.0/brightness": "1200",
        "/sys/class/backlight/ae94000.dsi.0/max_brightness": "4095",
        "/usr/lib/systemd/user/org.gnome.Shell@.service.d/10-gts9wifi-120hz.conf": "",
        "/sys/block/mmcblk1/queue/scheduler": "mq-deadline kyber [bfq] none",
        "/usr/lib/gts9wifi-turnip/share/vulkan/icd.d/freedreno_icd.aarch64.json": "",
        "/usr/lib/gts9wifi-gamescope/bin/gamescope": "",
        "/sys/class/video4linux/video17/name": "qcom-iris-decoder",
        "/usr/lib/aarch64-linux-gnu/dri/msm_drv_video.so": "",
        "/usr/lib/firmware/ath11k/WCN6855/hw2.1/board-2.bin": "",
        "/proc/asound/cards": " 0 [SM8550         ]: sm8550 - Samsung Galaxy Tab S9\n",
        "/sys/bus/i2c/devices/10-0049/double_tap_to_wake": "1",
        "/sys/class/input/event3/device/name": "Wacom WEZ01 Pen",
        "/sys/class/input/event1/device/name": "pmic_pwrkey",
        "/sys/bus/i2c/devices/6-0049/fast_charge": "0",
        "/sys/bus/i2c/devices/6-0049/charge_limit": "1",
        "/sys/bus/i2c/devices/6-0049/charge_bypass": "0",
        "/sys/devices/system/cpu/cpufreq/policy7/cpuinfo_max_freq": "3360000",
        "/dev/fastrpc-adsp": "",
        "/usr/share/wireplumber/wireplumber.conf.d/51-gts9wifi-cameras.conf": "",
        "/dev/udmabuf": "",
        "/dev/tee0": "",
        "/dev/k250a": "",
        "/dev/esfp0": "",
        "/var/lib/gts9wifi/fingerprint/firmware/calib.dat": "",
        "/var/lib/gts9wifi/fingerprint/firmware/egoptbds.dat": "",
        "/usr/lib/aarch64-linux-gnu/libgts9wifi-presented.so": "",
        "/usr/lib/aarch64-linux-gnu/girepository-1.0/Gts9wifiPresented-1.0.typelib": "",
        "/etc/apt/preferences.d/gts9wifi-cameras": "",
        "/etc/apt/preferences.d/gts9wifi-fprint": "",
        "/etc/apt/preferences.d/gts9wifi-initramfs": "",
        "/etc/apt/preferences.d/gts9wifi-sensors": "",
        "/etc/update-manager/release-upgrades": "[DEFAULT]\nPrompt=never\n",
    }
    dirs = {
        "/sys/block": ["mmcblk1", "zram0"],
        "/sys/class/video4linux": ["video17"],
        "/sys/class/net": ["lo", "wlan0"],
        "/sys/class/net/wlan0/wireless": [],
        "/sys/class/bluetooth/hci0": [],
        "/sys/class/input": ["event1", "event3"],
        "/usr/share/qcom/sm8550/Samsung/gts9wifi": [],
        "/var/lib/flatpak/app/io.github.streetpea.Chiaki4deck/current": [],
    }
    commands = {
        ("vulkaninfo", "--summary"): (0, "deviceName = Turnip Adreno (TM) 740", ""),
        ("dpkg-query", "-W", "-f=${Status}\t${Version}\n", "qcom-va-driver"): (
            0, "install ok installed\t1.2.0+git20261211-gts9wifi1", ""
        ),
        ("vainfo", "--display", "drm", "--device", "/dev/dri/renderD128"): (
            0, "VAProfileH264High\nVAProfileHEVCMain\nVAProfileVP9Profile0\nVAProfileAV1Profile0", ""
        ),
        ("dpkg-query", "-W", "-f=${Status}\t${Version}\n", "firefox"): (
            0, "install ok installed\t162.0.2~build1", ""
        ),
        ("iw", "dev", "wlan0", "link"): (
            0, "Connected to aa:bb:cc:dd:ee:ff (on wlan0)\n\tSSID: HomeNet\n\tfreq: 5180\n\tsignal: -44 dBm", ""
        ),
        ("systemctl", "is-active", "gts9wifi-bt-address.service"): (0, "active", ""),
        ("systemctl", "--user", "is-active", "pipewire.service"): (0, "active", ""),
        ("systemctl", "--user", "is-active", "wireplumber.service"): (0, "active", ""),
        ("systemctl", "is-active", "gts9wifi-power-profile.service"): (0, "active", ""),
        ("systemctl", "is-active", "pd-mapper.service"): (0, "active", ""),
        ("systemctl", "is-active", "hexagonrpcd-adsp-sensorspd.service"): (0, "active", ""),
        ("systemctl", "is-active", "iio-sensor-proxy.service"): (0, "active", ""),
        ("dpkg-query", "-W", "-f=${Status}\t${Version}\n", "iio-sensor-proxy"): (
            0, "install ok installed\t3.9-1ubuntu1+gts9wifi1", ""
        ),
        ("dpkg-query", "-W", "-f=${Status}\t${Version}\n", "libcamera-gts9u"): (
            0, "install ok installed\t0.7.2+53.g62d4bfc-gts9wifi1", ""
        ),
        ("dpkg-query", "-W", "-f=${Status}\t${Version}\n", "libspa-0.2-libcamera-gts9u"): (
            0, "install ok installed\t1.6.2-1ubuntu1.3+gts9wifi1", ""
        ),
        ("cam", "--list"): (0, "Available cameras:\n1: Rear\n2: Front", ""),
        ("dpkg-query", "-W", "-f=${Status}\t${Version}\n", "libfprint-2-2"): (
            0, "install ok installed\t1:1.95.1+tod1-0ubuntu2+gts9wifi1", ""
        ),
        ("systemctl", "is-active", "gts9wifi-fingerprint-ui.service"): (0, "active", ""),
        ("systemctl", "is-active", "gts9wifi-fingerprint-secure.service"): (0, "active", ""),
        ("systemctl", "is-active", "fprintd.service"): (3, "inactive", ""),
        ("gnome-extensions", "info", "gnome-gts9wifi@tabs9linux"): (0, "State: ACTIVE\nEnabled: Yes", ""),
        ("gnome-extensions", "info", "gts9wifi-fingerprint-overlay@tabs9linux"): (0, "State: ACTIVE\nEnabled: Yes", ""),
        ("dpkg-query", "-W", "-f=${Status}\t${Version}\n", "waydroid"): (0, "install ok installed\t1.6.3", ""),
    }
    which_map = {
        "vulkaninfo": "/usr/bin/vulkaninfo",
        "vainfo": "/usr/bin/vainfo",
        "iw": "/usr/sbin/iw",
        "cam": "/usr/bin/cam",
        "gnome-extensions": "/usr/bin/gnome-extensions",
    }
    return FakeProbe(files=files, dirs=dirs, commands=commands, which_map=which_map)


class TestGts9wifiDoctor(unittest.TestCase):
    def test_all_sections_pass_on_healthy_tablet(self):
        probe = healthy_probe()
        results = doctor.run_checks(probe)
        non_pass = [r for r in results if r.status != doctor.PASS]
        self.assertEqual(non_pass, [], f"unexpected non-PASS results: {non_pass}")
        summary = doctor.format_text(results, use_color=False)
        self.assertIn("0 failed", summary)
        self.assertIn("0 warnings", summary)

    def test_detects_rw_android_mount_as_fail(self):
        probe = healthy_probe()
        probe.files["/proc/mounts"] = probe.files["/proc/mounts"].replace(
            "/mnt/vendor/persist ext4 ro,noload,nosuid",
            "/mnt/vendor/persist ext4 rw,nosuid",
        )
        results = doctor.run_checks(probe, sections=["storage"])
        persist = [r for r in results if r.name == "Android mount /mnt/vendor/persist"][0]
        self.assertEqual(persist.status, doctor.FAIL)
        self.assertIn("READ-WRITE", persist.detail)

    def test_missing_fingerprint_calibration_warns_gracefully(self):
        probe = healthy_probe()
        del probe.files["/var/lib/gts9wifi/fingerprint/firmware/calib.dat"]
        probe.commands[("systemctl", "is-active", "gts9wifi-fingerprint-secure.service")] = (3, "inactive", "")
        results = doctor.run_checks(probe, sections=["fingerprint"])
        by_name = {r.name: r for r in results}
        self.assertEqual(by_name["Factory sensor calibration"].status, doctor.WARN)
        self.assertEqual(by_name["gts9wifi-fingerprint-secure.service"].status, doctor.WARN)

    def test_sanitize_redacts_sensitive_fields_but_keeps_loopback(self):
        raw = (
            "Connected to 12:34:56:ab:cd:ef\n"
            "  SSID: MySecretWifi\n"
            "  addr 192.168.1.42 loopback 127.0.0.1\n"
            "  path /home/altered-course/Games-2\n"
        )
        cleaned = doctor.sanitize_text(raw)
        self.assertNotIn("12:34:56:ab:cd:ef", cleaned)
        self.assertNotIn("MySecretWifi", cleaned)
        self.assertNotIn("192.168.1.42", cleaned)
        self.assertNotIn("altered-course", cleaned)
        self.assertIn("<MAC>", cleaned)
        self.assertIn("SSID: <REDACTED>", cleaned)
        self.assertIn("<IPv4>", cleaned)
        self.assertIn("127.0.0.1", cleaned)
        self.assertIn("/home/<USER>/Games-2", cleaned)

    def test_json_serialization(self):
        probe = healthy_probe()
        results = doctor.run_checks(probe, sections=["video"])
        encoded = json.dumps([r.__dict__ for r in results])
        decoded = json.loads(encoded)
        self.assertTrue(any(r["name"] == "VA-API hardware decode" and r["status"] == "PASS" for r in decoded))

    def test_report_writes_file(self):
        with tempfile.TemporaryDirectory() as td:
            out = Path(td) / "report.txt"
            rc = doctor.main(["--section", "system", "--no-color", "--report", str(out)])
            self.assertIn(rc, (0, 1))
            self.assertTrue(out.is_file())
            content = out.read_text(encoding="utf-8")
            self.assertIn("gts9wifi-doctor", content)
            self.assertIn("Failed system units", content)

    def test_obsolete_120hz_dropin_and_untuned_scheduler_warn(self):
        probe = healthy_probe()
        del probe.files["/usr/lib/systemd/user/org.gnome.Shell@.service.d/10-gts9wifi-120hz.conf"]
        probe.files["/usr/lib/systemd/user/org.gnome.Shell@wayland.service.d/10-gts9wifi-120hz.conf"] = ""
        probe.files["/sys/block/mmcblk1/queue/scheduler"] = "[mq-deadline] kyber bfq none"

        results = doctor.run_checks(probe, sections=["storage", "graphics"])
        by_name = {r.name: r for r in results}
        self.assertEqual(by_name["120 Hz Mutter pacing drop-in"].status, doctor.WARN)
        self.assertIn("obsolete", by_name["120 Hz Mutter pacing drop-in"].detail)
        self.assertEqual(by_name["microSD I/O scheduler"].status, doctor.WARN)
        self.assertIn("mq-deadline", by_name["microSD I/O scheduler"].detail)

    def test_usb_root_storage_scheduler_check(self):
        probe = healthy_probe()
        probe.files["/proc/mounts"] = (
            probe.files["/proc/mounts"]
            .replace("/dev/mmcblk1p3 / ", "/dev/sdg3 / ")
            .replace("/dev/mmcblk1p2 /boot ", "/dev/sdg2 /boot ")
        )
        probe.dirs["/sys/block"] = ["sdg", "zram0"]
        probe.files["/sys/block/sdg/queue/scheduler"] = "mq-deadline kyber [bfq] none"

        results = doctor.run_checks(probe, sections=["storage"])
        by_name = {r.name: r for r in results}
        self.assertEqual(by_name["USB root I/O scheduler"].status, doctor.PASS)
        self.assertIn("sdg=bfq", by_name["USB root I/O scheduler"].detail)

        probe.files["/sys/block/sdg/queue/scheduler"] = "[mq-deadline] kyber bfq none"
        results2 = doctor.run_checks(probe, sections=["storage"])
        by_name2 = {r.name: r for r in results2}
        self.assertEqual(by_name2["USB root I/O scheduler"].status, doctor.WARN)

    def test_errored_enabled_extension_reports_fail(self):
        probe = healthy_probe()
        probe.commands[("gnome-extensions", "info", "gnome-gts9wifi@tabs9linux")] = (
            0, "State: ERROR\nEnabled: Yes", "",
        )
        results = doctor.run_checks(probe, sections=["desktop-safety"])
        by_name = {r.name: r for r in results}
        self.assertEqual(by_name["GNOME extension gnome-gts9wifi@tabs9linux"].status, doctor.FAIL)

    def test_probe_run_forces_c_locale(self):
        real_probe = doctor.SystemProbe("/")
        rc, out, _err = real_probe.run(
            [sys.executable, "-c", "import os; print(os.environ.get('LC_ALL'), os.environ.get('LANG'))"]
        )
        self.assertEqual(rc, 0)
        self.assertEqual(out, "C C")


if __name__ == "__main__":
    unittest.main()
