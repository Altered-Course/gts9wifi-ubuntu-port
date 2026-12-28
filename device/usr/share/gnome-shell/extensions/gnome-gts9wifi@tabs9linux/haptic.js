// SPDX-License-Identifier: MIT
//
// Non-blocking haptic pulse helper for the Tab S9 vibration motor.
// Spawns /usr/libexec/gts9wifi-haptic asynchronously with simple rate-limiting
// so GNOME Shell's compositor loop is never stalled.

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

const HAPTIC_BIN = '/usr/libexec/gts9wifi-haptic';
const MIN_INTERVAL_US = 45_000;

let lastPulseUs = 0;

export function triggerHaptic(durationMs = 18, strength = 42000) {
    const nowUs = GLib.get_monotonic_time();
    if (nowUs - lastPulseUs < MIN_INTERVAL_US)
        return;
    if (!GLib.file_test(HAPTIC_BIN, GLib.FileTest.IS_EXECUTABLE))
        return;
    lastPulseUs = nowUs;
    try {
        Gio.Subprocess.new(
            [HAPTIC_BIN, String(durationMs), String(strength)],
            Gio.SubprocessFlags.NONE);
    } catch {
        // Ignore missing/unaccessible vibrator hardware.
    }
}
