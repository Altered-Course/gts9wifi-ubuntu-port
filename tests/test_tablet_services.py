#!/usr/bin/env python3
"""Unit tests for gts9wifi-thermal-charge and gts9wifi-bt-autopause."""

from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
import tempfile
import unittest

REPO = Path(__file__).resolve().parent.parent


def load_script(name: str, rel_path: str):
    path = REPO / rel_path
    loader = SourceFileLoader(name, str(path))
    spec = spec_from_loader(name, loader)
    mod = module_from_spec(spec)
    loader.exec_module(mod)
    return mod


thermal_mod = load_script("gts9wifi_thermal_charge", "device/usr/libexec/gts9wifi-thermal-charge")
bt_mod = load_script("gts9wifi_bt_autopause", "device/usr/libexec/gts9wifi-bt-autopause")


class TestThermalChargeGuard(unittest.TestCase):
    def _make_env(self, root: Path, *, status="Charging", temp="350", fc="1", saved="1"):
        batt = root / "batt"
        batt.mkdir()
        (batt / "status").write_text(f"{status}\n", encoding="utf-8")
        (batt / "temp").write_text(f"{temp}\n", encoding="utf-8")
        fc_path = root / "fast_charge"
        fc_path.write_text(f"{fc}\n", encoding="utf-8")
        state_path = root / "fast-charge-state"
        if saved is not None:
            state_path.write_text(f"{saved}\n", encoding="utf-8")
        guard = thermal_mod.ThermalChargeGuard(
            battery_dir=batt,
            fast_charge_sysfs=fc_path,
            fast_charge_state=state_path,
        )
        return guard, batt, fc_path, state_path

    def test_throttles_at_42c_and_restores_at_38c(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            guard, batt, fc_path, state_path = self._make_env(root, temp="390")

            action, _ = guard.step()
            self.assertEqual(action, "ok")
            self.assertEqual(fc_path.read_text(encoding="utf-8").strip(), "1")

            # Hit 42.0 C -> throttle fast_charge without modifying user's saved state.
            (batt / "temp").write_text("420\n", encoding="utf-8")
            action, _ = guard.step()
            self.assertEqual(action, "throttled")
            self.assertTrue(guard.throttled)
            self.assertEqual(fc_path.read_text(encoding="utf-8").strip(), "0")
            self.assertEqual(state_path.read_text(encoding="utf-8").strip(), "1")

            # Hysteresis band (40.0 C) -> stay throttled.
            (batt / "temp").write_text("400\n", encoding="utf-8")
            action, _ = guard.step()
            self.assertEqual(action, "ok")
            self.assertTrue(guard.throttled)
            self.assertEqual(fc_path.read_text(encoding="utf-8").strip(), "0")

            # Cool to 38.0 C -> restore fast_charge to 1.
            (batt / "temp").write_text("380\n", encoding="utf-8")
            action, _ = guard.step()
            self.assertEqual(action, "restored")
            self.assertFalse(guard.throttled)
            self.assertEqual(fc_path.read_text(encoding="utf-8").strip(), "1")

    def test_respects_user_disabling_fast_charge_while_throttled(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            guard, batt, fc_path, state_path = self._make_env(root, temp="430")

            action, _ = guard.step()
            self.assertEqual(action, "throttled")
            self.assertEqual(fc_path.read_text(encoding="utf-8").strip(), "0")

            # User turns fast-charge off in Tab9 Extras while throttled.
            state_path.write_text("0\n", encoding="utf-8")
            (batt / "temp").write_text("350\n", encoding="utf-8")
            action, _ = guard.step()
            self.assertEqual(action, "user-disabled")
            self.assertFalse(guard.throttled)
            self.assertEqual(fc_path.read_text(encoding="utf-8").strip(), "0")

    def test_ignores_hot_battery_when_discharging(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            guard, _batt, fc_path, _state = self._make_env(root, status="Discharging", temp="440")
            action, _ = guard.step()
            self.assertEqual(action, "ok")
            self.assertFalse(guard.throttled)
            self.assertEqual(fc_path.read_text(encoding="utf-8").strip(), "1")


class TestBtAutoPause(unittest.TestCase):
    def test_audio_device_detection(self):
        self.assertTrue(bt_mod.is_audio_bt_device({"Icon": "audio-headphones"}))
        self.assertTrue(bt_mod.is_audio_bt_device({"Icon": "audio-headset"}))
        self.assertTrue(bt_mod.is_audio_bt_device({
            "UUIDs": ["0000110b-0000-1000-8000-00805f9b34fb"],
        }))
        self.assertTrue(bt_mod.is_audio_bt_device({
            "UUIDs": ["0000184E-0000-1000-8000-00805F9B34FB"],
        }))
        # Non-audio BLE devices (mouse, keyboard, S Pen) must not trigger autopause.
        self.assertFalse(bt_mod.is_audio_bt_device({
            "Icon": "input-keyboard",
            "UUIDs": ["00001812-0000-1000-8000-00805f9b34fb"],
        }))
        self.assertFalse(bt_mod.is_audio_bt_device({"Icon": "input-mouse", "UUIDs": []}))
        self.assertFalse(bt_mod.is_audio_bt_device({}))

    def test_only_pauses_when_last_audio_device_disconnects(self):
        class FakeParams:
            def __init__(self, payload):
                self._payload = payload

            def unpack(self):
                return self._payload

        watcher = object.__new__(bt_mod.BtAutoPause)
        watcher.system_bus = None
        watcher.session_bus = None
        watcher.connected_audio = {"/dev/buds", "/dev/speaker"}
        watcher._get_device_props = lambda _path: {}

        calls = []
        orig_pause = bt_mod.pause_mpris_players
        orig_mute = bt_mod.mute_default_sink
        bt_mod.pause_mpris_players = lambda _bus: (calls.append("pause") or 1)
        bt_mod.mute_default_sink = lambda: (calls.append("mute") or True)
        try:
            # First disconnect: speaker still connected -> do not pause or mute.
            watcher.on_properties_changed(
                None, None, "/dev/buds", None, None,
                FakeParams(("org.bluez.Device1", {"Connected": False}, [])),
            )
            self.assertEqual(calls, [])
            self.assertEqual(watcher.connected_audio, {"/dev/speaker"})

            # Last disconnect: no BT audio left -> pause and mute.
            watcher.on_properties_changed(
                None, None, "/dev/speaker", None, None,
                FakeParams(("org.bluez.Device1", {"Connected": False}, [])),
            )
            self.assertEqual(calls, ["pause", "mute"])
            self.assertEqual(watcher.connected_audio, set())
        finally:
            bt_mod.pause_mpris_players = orig_pause
            bt_mod.mute_default_sink = orig_mute


if __name__ == "__main__":
    unittest.main()
