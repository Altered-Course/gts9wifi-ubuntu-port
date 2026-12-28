// SPDX-License-Identifier: MIT
//
// Tablet-specific quality-of-life modules for the Galaxy Tab S9 (SM-X710)
// running Ubuntu 26.04 / GNOME 50:
//   - ExtraDim            : dim OLED below minimum hardware backlight
//   - TouchLock           : ignore finger touches while keeping Wacom S Pen active
//   - EdgeGestures        : Android-style left/right edge swipe Back & Forward
//   - SpenRotationLock    : pause auto-rotate while S Pen is active
//   - AutoRefreshRate     : drop OLED to 60 Hz in Power Saver, restore 120 Hz otherwise
//   - KeepAwake           : inhibit idle blank/suspend (Caffeine)
//   - AutoMaximize        : opt-in auto-maximize for new normal windows
//   - DoubleTapTopBarSleep: double-tap empty top bar space to sleep (locks first)
//   - PortraitSplitScreen : portrait top/bottom 50-50 split-screen snap
//   - ScreenshotBridge    : session D-Bus screenshot helper for Power+VolDown combo
//   - Tab9QuickSettings   : single clean QuickMenuToggle inside Quick Settings

import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';
import * as QuickSettings from 'resource:///org/gnome/shell/ui/quickSettings.js';

import {helperAvailable, listControls, setControl} from './deviceControls.js';
import {triggerHaptic} from './haptic.js';

const FINGERPRINT_ACTIVE_LEASE = '/run/gts9wifi-fingerprint/active';
const TOP_BAR_SAFE_Y = 52;
const EDGE_MARGIN_PX = 26;
const EDGE_SWIPE_MIN_X = 72;
const EDGE_SWIPE_MAX_Y = 54;
const SPEN_ROTATE_RELEASE_MS = 5000;

function isFingerprintActive() {
    return GLib.file_test(FINGERPRINT_ACTIVE_LEASE, GLib.FileTest.EXISTS);
}

function getDefaultSeat() {
    const backend = global.stage?.context?.get_backend?.() ?? Clutter.get_default_backend();
    return backend.get_default_seat();
}

function isStylusDevice(device) {
    if (!device)
        return false;
    const dtype = device.get_device_type();
    if (dtype === Clutter.InputDeviceType.TABLET_TOOL_DEVICE ||
        dtype === Clutter.InputDeviceType.PEN_DEVICE ||
        dtype === Clutter.InputDeviceType.ERASER_DEVICE ||
        dtype === Clutter.InputDeviceType.TABLET_DEVICE)
        return true;
    const name = (device.get_device_name?.() ?? '').toLowerCase();
    return name.includes('wacom') || name.includes('wez01') || name.includes('stylus') || name.includes('pen');
}

export class ExtraDim {
    constructor(settings) {
        this._settings = settings;
        this._overlay = null;
        this._ids = [];
        this._leaseMonitor = null;
        this._leaseMonitorId = 0;
        this._leaseDirPollId = 0;
    }

    enable() {
        this._ids.push([this._settings, this._settings.connect('changed::extra-dim-enabled', () => this._sync())]);
        this._ids.push([this._settings, this._settings.connect('changed::extra-dim-level', () => this._sync())]);
        this._ids.push([Main.sessionMode, Main.sessionMode.connect('updated', () => this._sync())]);
        this._ids.push([Main.layoutManager, Main.layoutManager.connect('monitors-changed', () => this._resize())]);
        this._sync();
    }

    disable() {
        for (const [obj, id] of this._ids) {
            try {
                obj.disconnect(id);
            } catch {}
        }
        this._ids = [];
        this._stopLeaseWatch();
        this._destroyOverlay();
    }

    _ensureOverlay() {
        if (this._overlay)
            return;
        this._overlay = new St.Widget({
            reactive: false,
            visible: false,
            style: 'background-color: #000000;',
        });
        Main.layoutManager.addTopChrome(this._overlay, {
            trackFullscreen: false,
            affectsInputRegion: false,
            affectsStruts: false,
        });
        this._resize();
    }

    _destroyOverlay() {
        if (!this._overlay)
            return;
        try {
            Main.layoutManager.removeChrome(this._overlay);
            this._overlay.destroy();
        } catch {}
        this._overlay = null;
    }

    _resize() {
        if (!this._overlay)
            return;
        this._overlay.set_position(0, 0);
        this._overlay.set_size(global.stage.width, global.stage.height);
    }

    _attachLeaseMonitor() {
        if (this._leaseMonitor)
            return true;
        const dirPath = GLib.path_get_dirname(FINGERPRINT_ACTIVE_LEASE);
        if (!GLib.file_test(dirPath, GLib.FileTest.IS_DIR))
            return false;
        try {
            const dir = Gio.File.new_for_path(dirPath);
            this._leaseMonitor = dir.monitor_directory(Gio.FileMonitorFlags.NONE, null);
            this._leaseMonitorId = this._leaseMonitor.connect('changed', () => this._applyVisibility());
            return true;
        } catch {
            this._leaseMonitor = null;
            this._leaseMonitorId = 0;
            return false;
        }
    }

    _startLeaseWatch() {
        if (this._attachLeaseMonitor() || this._leaseDirPollId)
            return;
        // Runtime dir may appear after boot; wait quietly until we can attach inotify.
        this._leaseDirPollId = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 2, () => {
            if (this._attachLeaseMonitor()) {
                this._leaseDirPollId = 0;
                this._applyVisibility();
                return GLib.SOURCE_REMOVE;
            }
            return GLib.SOURCE_CONTINUE;
        });
    }

    _stopLeaseWatch() {
        if (this._leaseDirPollId) {
            GLib.source_remove(this._leaseDirPollId);
            this._leaseDirPollId = 0;
        }
        if (this._leaseMonitor) {
            if (this._leaseMonitorId) {
                try {
                    this._leaseMonitor.disconnect(this._leaseMonitorId);
                } catch {}
                this._leaseMonitorId = 0;
            }
            try {
                this._leaseMonitor.cancel();
            } catch {}
            this._leaseMonitor = null;
        }
    }

    _applyVisibility() {
        if (!this._overlay)
            return;
        const blocked = Main.sessionMode.isLocked || Main.sessionMode.isGreeter || isFingerprintActive();
        this._overlay.visible = !blocked;
    }

    _sync() {
        const enabled = this._settings.get_boolean('extra-dim-enabled');
        if (!enabled) {
            this._stopLeaseWatch();
            this._destroyOverlay();
            return;
        }
        this._ensureOverlay();
        this._resize();
        const level = Math.min(75, Math.max(10, this._settings.get_int('extra-dim-level')));
        this._overlay.opacity = Math.round((level / 100) * 255);
        this._applyVisibility();
        this._startLeaseWatch();
    }
}

export class TouchLock {
    constructor(settings) {
        this._settings = settings;
        this._stageId = 0;
        this._settingsId = 0;
        this._sessionId = 0;
        this._monitorsId = 0;
        this._badge = null;
    }

    enable() {
        this._settingsId = this._settings.connect('changed::touch-lock-enabled', () => this._sync());
        this._sessionId = Main.sessionMode.connect('updated', () => this._syncBadge());
        this._monitorsId = Main.layoutManager.connect('monitors-changed', () => this._placeBadge());
        this._sync();
    }

    disable() {
        if (this._settingsId)
            this._settings.disconnect(this._settingsId);
        this._settingsId = 0;
        if (this._sessionId)
            Main.sessionMode.disconnect(this._sessionId);
        this._sessionId = 0;
        if (this._monitorsId)
            Main.layoutManager.disconnect(this._monitorsId);
        this._monitorsId = 0;
        this._disconnectStage();
        this._destroyBadge();
    }

    _sync() {
        const enabled = this._settings.get_boolean('touch-lock-enabled');
        if (enabled) {
            this._connectStage();
            this._ensureBadge();
        } else {
            this._disconnectStage();
            this._destroyBadge();
        }
    }

    _connectStage() {
        if (this._stageId)
            return;
        this._stageId = global.stage.connect('captured-event::touch', (_stage, event) => {
            if (Main.sessionMode.isLocked || Main.sessionMode.isGreeter || isFingerprintActive())
                return Clutter.EVENT_PROPAGATE;
            const device = event.get_device?.();
            if (isStylusDevice(device))
                return Clutter.EVENT_PROPAGATE;
            const [, y] = event.get_coords();
            // Always leave the top bar reachable so Quick Settings can unlock touch.
            if (y <= TOP_BAR_SAFE_Y)
                return Clutter.EVENT_PROPAGATE;
            if (Main.panel?.statusArea?.quickSettings?.menu?.isOpen)
                return Clutter.EVENT_PROPAGATE;
            return Clutter.EVENT_STOP;
        });
    }

    _disconnectStage() {
        if (this._stageId)
            global.stage.disconnect(this._stageId);
        this._stageId = 0;
    }

    _ensureBadge() {
        if (this._badge)
            return;
        this._badge = new St.Button({
            reactive: true,
            label: 'Touch locked · tap with S Pen to unlock',
            style: 'background-color: rgba(20, 20, 24, 0.82); color: #f4f4f5;' +
                'border: 1px solid rgba(255, 255, 255, 0.2); border-radius: 999px;' +
                'padding: 6px 14px; font-size: 12px; font-weight: 600;',
        });
        this._badge.connect('clicked', () => {
            triggerHaptic(15, 36000);
            this._settings.set_boolean('touch-lock-enabled', false);
        });
        Main.layoutManager.addTopChrome(this._badge, {trackFullscreen: true});
        this._placeBadge();
        this._syncBadge();
    }

    _destroyBadge() {
        if (!this._badge)
            return;
        try {
            Main.layoutManager.removeChrome(this._badge);
            this._badge.destroy();
        } catch {}
        this._badge = null;
    }

    _placeBadge() {
        if (!this._badge || !Main.layoutManager.primaryMonitor)
            return;
        const mon = Main.layoutManager.primaryMonitor;
        const [, natW] = this._badge.get_preferred_width(-1);
        const [, natH] = this._badge.get_preferred_height(-1);
        this._badge.set_position(
            Math.round(mon.x + (mon.width - natW) / 2),
            Math.round(mon.y + mon.height - natH - 18));
    }

    _syncBadge() {
        if (this._badge)
            this._badge.visible = !Main.sessionMode.isLocked && !Main.sessionMode.isGreeter;
    }
}

export class EdgeGestures {
    constructor(settings) {
        this._settings = settings;
        this._settingsId = 0;
        this._stageId = 0;
        this._active = null;
        this._virtualKeyboard = null;
        this._pill = null;
    }

    enable() {
        this._settingsId = this._settings.connect('changed::edge-gestures-enabled', () => this._sync());
        this._sync();
    }

    disable() {
        if (this._settingsId)
            this._settings.disconnect(this._settingsId);
        this._settingsId = 0;
        this._disconnectStage();
        this._destroyPill();
        this._virtualKeyboard = null;
        this._active = null;
    }

    _sync() {
        if (this._settings.get_boolean('edge-gestures-enabled'))
            this._connectStage();
        else
            this._disconnectStage();
    }

    _connectStage() {
        if (this._stageId)
            return;
        this._stageId = global.stage.connect('captured-event::touch', (_stage, event) => {
            this._onTouch(event);
            return Clutter.EVENT_PROPAGATE;
        });
    }

    _disconnectStage() {
        if (this._stageId)
            global.stage.disconnect(this._stageId);
        this._stageId = 0;
        this._active = null;
    }

    _inKeyboardBox(x, y) {
        if (!Main.keyboard?.visible)
            return false;
        const box = Main.layoutManager.keyboardBox;
        if (!box?.visible)
            return false;
        const [bx, by] = box.get_transformed_position();
        const [bw, bh] = box.get_transformed_size();
        return x >= bx && x <= bx + bw && y >= by && y <= by + bh;
    }

    _onTouch(event) {
        if (Main.sessionMode.isLocked || Main.sessionMode.isGreeter ||
            isFingerprintActive() || this._settings.get_boolean('touch-lock-enabled')) {
            this._active = null;
            return;
        }
        if (isStylusDevice(event.get_device?.()))
            return;
        const mon = Main.layoutManager.primaryMonitor;
        if (!mon)
            return;
        const seq = event.get_event_sequence?.();
        const slot = typeof seq?.get_slot === 'function' ? seq.get_slot() : String(seq ?? 0);
        const [x, y] = event.get_coords();
        const type = event.type();

        if (type === Clutter.EventType.TOUCH_BEGIN) {
            if (this._active !== null) {
                this._active = null; // Multi-touch cancels edge gesture.
                return;
            }
            if (y <= TOP_BAR_SAFE_Y || this._inKeyboardBox(x, y))
                return;
            const fromLeft = (x - mon.x) <= EDGE_MARGIN_PX;
            const fromRight = (mon.x + mon.width - x) <= EDGE_MARGIN_PX;
            if (fromLeft || fromRight) {
                this._active = {
                    slot,
                    side: fromLeft ? 'left' : 'right',
                    startX: x,
                    startY: y,
                    triggered: false,
                };
            }
            return;
        }

        if (!this._active || this._active.slot !== slot)
            return;

        if (type === Clutter.EventType.TOUCH_UPDATE) {
            const dx = this._active.side === 'left'
                ? (x - this._active.startX)
                : (this._active.startX - x);
            const dy = Math.abs(y - this._active.startY);
            if (dy > EDGE_SWIPE_MAX_Y) {
                this._active = null;
                return;
            }
            if (!this._active.triggered && dx >= EDGE_SWIPE_MIN_X) {
                this._active.triggered = true;
                this._fire(this._active.side, y, mon);
            }
            return;
        }

        if (type === Clutter.EventType.TOUCH_END || type === Clutter.EventType.TOUCH_CANCEL)
            this._active = null;
    }

    _showPill(side, y, mon) {
        if (!this._pill) {
            this._pill = new St.Label({
                reactive: false,
                visible: false,
                style: 'background-color: rgba(30, 30, 36, 0.85); color: white;' +
                    'border: 1px solid rgba(255, 255, 255, 0.25); border-radius: 24px;' +
                    'width: 44px; height: 44px; text-align: center; font-size: 24px; padding-top: 4px;',
            });
            Main.layoutManager.addTopChrome(this._pill, {trackFullscreen: true, affectsInputRegion: false});
        }
        this._pill.remove_all_transitions?.();
        this._pill.text = side === 'left' ? '‹' : '›';
        const px = side === 'left' ? mon.x + 14 : mon.x + mon.width - 58;
        const py = Math.min(Math.max(Math.round(y - 22), mon.y + TOP_BAR_SAFE_Y), mon.y + mon.height - 64);
        this._pill.set_position(px, py);
        this._pill.opacity = 240;
        this._pill.show();
        this._pill.ease({
            opacity: 0,
            duration: 240,
            mode: Clutter.AnimationMode.EASE_OUT_QUAD,
            onComplete: () => this._pill?.hide(),
        });
    }

    _destroyPill() {
        if (!this._pill)
            return;
        try {
            this._pill.remove_all_transitions?.();
            Main.layoutManager.removeChrome(this._pill);
            this._pill.destroy();
        } catch {}
        this._pill = null;
    }

    _ensureVirtualKeyboard() {
        if (!this._virtualKeyboard) {
            this._virtualKeyboard = getDefaultSeat().create_virtual_device(
                Clutter.InputDeviceType.KEYBOARD_DEVICE);
        }
        return this._virtualKeyboard;
    }

    _fire(side, y, mon) {
        this._showPill(side, y, mon);
        triggerHaptic(14, 34000);
        const navKey = side === 'left' ? Clutter.KEY_Left : Clutter.KEY_Right;
        try {
            const vk = this._ensureVirtualKeyboard();
            const nowUs = GLib.get_monotonic_time();
            vk.notify_keyval(nowUs, Clutter.KEY_Alt_L, Clutter.KeyState.PRESSED);
            vk.notify_keyval(nowUs + 5000, navKey, Clutter.KeyState.PRESSED);
            vk.notify_keyval(nowUs + 15000, navKey, Clutter.KeyState.RELEASED);
            vk.notify_keyval(nowUs + 20000, Clutter.KEY_Alt_L, Clutter.KeyState.RELEASED);
        } catch (e) {
            console.error(`GTS9WIFI edge gesture failed: ${e.message}`);
        }
    }
}

export class SpenRotationLock {
    constructor(settings) {
        this._settings = settings;
        this._touchSettings = null;
        this._settingsId = 0;
        this._stageId = 0;
        this._releaseId = 0;
        this._lockedByPen = false;
    }

    enable() {
        try {
            this._touchSettings = new Gio.Settings({
                schema_id: 'org.gnome.settings-daemon.peripherals.touchscreen',
            });
        } catch {
            return;
        }
        this._settingsId = this._settings.connect('changed::spen-rotation-lock', () => this._sync());
        this._sync();
    }

    disable() {
        if (this._settingsId)
            this._settings.disconnect(this._settingsId);
        this._settingsId = 0;
        this._disconnectStage();
        this._restore();
        this._touchSettings = null;
    }

    _sync() {
        if (this._settings.get_boolean('spen-rotation-lock'))
            this._connectStage();
        else {
            this._disconnectStage();
            this._restore();
        }
    }

    _connectStage() {
        if (this._stageId)
            return;
        this._stageId = global.stage.connect('captured-event', (_stage, event) => {
            if (!isStylusDevice(event.get_device?.()))
                return Clutter.EVENT_PROPAGATE;
            this._onPenActivity();
            return Clutter.EVENT_PROPAGATE;
        });
    }

    _disconnectStage() {
        if (this._stageId)
            global.stage.disconnect(this._stageId);
        this._stageId = 0;
    }

    _onPenActivity() {
        if (!this._touchSettings)
            return;
        if (!this._lockedByPen && !this._touchSettings.get_boolean('orientation-lock')) {
            this._lockedByPen = true;
            this._touchSettings.set_boolean('orientation-lock', true);
        }
        if (this._releaseId)
            GLib.source_remove(this._releaseId);
        this._releaseId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, SPEN_ROTATE_RELEASE_MS, () => {
            this._releaseId = 0;
            this._restore();
            return GLib.SOURCE_REMOVE;
        });
    }

    _restore() {
        if (this._releaseId) {
            GLib.source_remove(this._releaseId);
            this._releaseId = 0;
        }
        if (this._lockedByPen && this._touchSettings) {
            this._lockedByPen = false;
            try {
                this._touchSettings.set_boolean('orientation-lock', false);
            } catch {}
        }
    }
}

export class AutoRefreshRate {
    constructor(settings) {
        this._settings = settings;
        this._settingsId = 0;
        this._proxy = null;
        this._proxyId = 0;
        this._appliedLow = false;
    }

    enable() {
        this._settingsId = this._settings.connect('changed::auto-60hz-power-saver', () => this._sync());
        Gio.DBusProxy.new_for_bus(
            Gio.BusType.SYSTEM,
            Gio.DBusProxyFlags.NONE,
            null,
            'org.freedesktop.UPower.PowerProfiles',
            '/org/freedesktop/UPower/PowerProfiles',
            'org.freedesktop.UPower.PowerProfiles',
            null,
            (_src, res) => {
                try {
                    this._proxy = Gio.DBusProxy.new_for_bus_finish(res);
                    if (!this._settingsId)
                        return; // Disabled while connecting.
                    this._proxyId = this._proxy.connect('g-properties-changed', () => this._sync());
                    this._sync();
                } catch {}
            });
    }

    disable() {
        if (this._settingsId)
            this._settings.disconnect(this._settingsId);
        this._settingsId = 0;
        if (this._proxy && this._proxyId)
            this._proxy.disconnect(this._proxyId);
        this._proxyId = 0;
        this._proxy = null;
        if (this._appliedLow) {
            this._appliedLow = false;
            this._applyRefreshTarget(false);
        }
    }

    _sync() {
        if (!this._settings.get_boolean('auto-60hz-power-saver')) {
            if (this._appliedLow) {
                this._appliedLow = false;
                this._applyRefreshTarget(false);
            }
            return;
        }
        if (!this._proxy)
            return;
        const prop = this._proxy.get_cached_property('ActiveProfile');
        if (!prop)
            return;
        const profile = prop.unpack();
        const wantLow = profile === 'power-saver';
        this._appliedLow = wantLow;
        this._applyRefreshTarget(wantLow);
    }

    _applyRefreshTarget(wantLow) {
        Gio.DBus.session.call(
            'org.gnome.Mutter.DisplayConfig',
            '/org/gnome/Mutter/DisplayConfig',
            'org.gnome.Mutter.DisplayConfig',
            'GetCurrentState',
            null,
            null,
            Gio.DBusCallFlags.NONE,
            2000,
            null,
            (conn, res) => {
                let state;
                try {
                    state = conn.call_finish(res).deepUnpack();
                } catch {
                    return;
                }
                try {
                    const [serial, monitors, logicalMonitors] = state;
                    const modeByConnector = new Map();
                    let changed = false;

                    for (const [spec, modes, props] of monitors) {
                        const connector = spec[0];
                        const isBuiltin = Boolean(props['is-builtin']?.deepUnpack?.() ?? props['is-builtin']) ||
                            connector.startsWith('DSI-');
                        let current = null;
                        for (const m of modes) {
                            const mprops = m[6] ?? {};
                            if (mprops['is-current']?.deepUnpack?.() ?? mprops['is-current']) {
                                current = m;
                                break;
                            }
                        }
                        if (!current)
                            continue;
                        let chosen = current;
                        if (isBuiltin) {
                            const sameRes = modes.filter(m => m[1] === current[1] && m[2] === current[2]);
                            if (sameRes.length >= 2) {
                                sameRes.sort((a, b) => a[3] - b[3]);
                                const lowCand = sameRes.find(m => m[3] >= 59) ?? sameRes[0];
                                chosen = wantLow ? lowCand : sameRes[sameRes.length - 1];
                                if (chosen[0] !== current[0])
                                    changed = true;
                            }
                        }
                        modeByConnector.set(connector, chosen[0]);
                    }

                    if (!changed)
                        return;

                    const newLogical = [];
                    for (const [x, y, scale, transform, primary, monSpecs] of logicalMonitors) {
                        const items = [];
                        for (const s of monSpecs) {
                            const modeId = modeByConnector.get(s[0]);
                            if (!modeId)
                                return; // Active connector missing a current mode; abort safely.
                            items.push([s[0], modeId, {}]);
                        }
                        newLogical.push([x, y, scale, transform, primary, items]);
                    }

                    conn.call(
                        'org.gnome.Mutter.DisplayConfig',
                        '/org/gnome/Mutter/DisplayConfig',
                        'org.gnome.Mutter.DisplayConfig',
                        'ApplyMonitorsConfig',
                        new GLib.Variant('(uua(iiduba(ssa{sv}))a{sv})', [serial, 1, newLogical, {}]),
                        null,
                        Gio.DBusCallFlags.NONE,
                        3000,
                        null,
                        () => {});
                } catch (e) {
                    console.error(`GTS9WIFI refresh-rate switch failed: ${e.message}`);
                }
            });
    }
}

export class KeepAwake {
    constructor(settings) {
        this._settings = settings;
        this._settingsId = 0;
        this._cookie = 0;
    }

    enable() {
        this._settingsId = this._settings.connect('changed::caffeine-enabled', () => this._sync());
        this._sync();
    }

    disable() {
        if (this._settingsId)
            this._settings.disconnect(this._settingsId);
        this._settingsId = 0;
        this._uninhibit();
    }

    _sync() {
        if (this._settings.get_boolean('caffeine-enabled'))
            this._inhibit();
        else
            this._uninhibit();
    }

    _inhibit() {
        if (this._cookie)
            return;
        Gio.DBus.session.call(
            'org.gnome.SessionManager',
            '/org/gnome/SessionManager',
            'org.gnome.SessionManager',
            'Inhibit',
            new GLib.Variant('(susu)', ['Tab9 Extras', 0, 'Keep screen awake enabled', 8]),
            null,
            Gio.DBusCallFlags.NONE,
            2000,
            null,
            (conn, res) => {
                try {
                    const [cookie] = conn.call_finish(res).deepUnpack();
                    if (this._settings.get_boolean('caffeine-enabled') && this._settingsId)
                        this._cookie = cookie;
                    else
                        this._uninhibitCookie(cookie);
                } catch {}
            });
    }

    _uninhibit() {
        if (!this._cookie)
            return;
        const cookie = this._cookie;
        this._cookie = 0;
        this._uninhibitCookie(cookie);
    }

    _uninhibitCookie(cookie) {
        try {
            Gio.DBus.session.call(
                'org.gnome.SessionManager',
                '/org/gnome/SessionManager',
                'org.gnome.SessionManager',
                'Uninhibit',
                new GLib.Variant('(u)', [cookie]),
                null,
                Gio.DBusCallFlags.NONE,
                2000,
                null,
                () => {});
        } catch {}
    }
}

export class AutoMaximize {
    constructor(settings) {
        this._settings = settings;
        this._settingsId = 0;
        this._winId = 0;
    }

    enable() {
        this._settingsId = this._settings.connect('changed::auto-maximize-windows', () => this._sync());
        this._sync();
    }

    disable() {
        if (this._settingsId)
            this._settings.disconnect(this._settingsId);
        this._settingsId = 0;
        this._disconnect();
    }

    _sync() {
        if (this._settings.get_boolean('auto-maximize-windows'))
            this._connect();
        else
            this._disconnect();
    }

    _connect() {
        if (this._winId)
            return;
        this._winId = global.display.connect('window-created', (_display, win) => {
            if (!win || win.get_window_type() !== Meta.WindowType.NORMAL)
                return;
            if (win.is_skip_taskbar() || win.get_transient_for())
                return;
            GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
                try {
                    if (win.can_maximize() && !win.is_fullscreen() && !win.is_attached_dialog?.())
                        maximizeWindow(win);
                } catch {}
                return GLib.SOURCE_REMOVE;
            });
        });
    }

    _disconnect() {
        if (this._winId)
            global.display.disconnect(this._winId);
        this._winId = 0;
    }
}

const DOUBLE_TAP_WINDOW_US = 380_000;
const DOUBLE_TAP_MAX_DIST_PX = 44;
const SLEEP_LOCK_WAIT_MS = 2000;
const CONFIRM_TIMEOUT_MS = 5000;
const SCREENSHOT_IFACE_XML = `
<node>
  <interface name="org.gnome.Shell.Extensions.Gts9wifi">
    <method name="TakeScreenshot">
      <arg type="s" direction="in" name="filename"/>
      <arg type="b" direction="out" name="ok"/>
    </method>
  </interface>
</node>`;

export class DoubleTapTopBarSleep {
    constructor(settings) {
        this._settings = settings;
        this._settingsId = 0;
        this._panelId = 0;
        this._lockPollId = 0;
        this._screensaverSettings = null;
        this._lastTap = null;
    }

    enable() {
        try {
            this._screensaverSettings = new Gio.Settings({schema_id: 'org.gnome.desktop.screensaver'});
        } catch {
            this._screensaverSettings = null;
        }
        this._settingsId = this._settings.connect('changed::double-tap-topbar-sleep', () => this._sync());
        this._sync();
    }

    disable() {
        if (this._settingsId)
            this._settings.disconnect(this._settingsId);
        this._settingsId = 0;
        this._cancelLockPoll();
        this._disconnectPanel();
        this._screensaverSettings = null;
    }

    _sync() {
        if (this._settings.get_boolean('double-tap-topbar-sleep'))
            this._connectPanel();
        else
            this._disconnectPanel();
    }

    _connectPanel() {
        if (this._panelId || !Main.panel)
            return;
        this._panelId = Main.panel.connect('captured-event', (_panel, event) => this._onPanelEvent(event));
    }

    _disconnectPanel() {
        if (this._panelId && Main.panel)
            Main.panel.disconnect(this._panelId);
        this._panelId = 0;
        this._lastTap = null;
    }

    _cancelLockPoll() {
        if (this._lockPollId) {
            GLib.source_remove(this._lockPollId);
            this._lockPollId = 0;
        }
    }

    _isEmptyPanelActor(actor) {
        return actor === Main.panel ||
            actor === Main.panel?._leftBox ||
            actor === Main.panel?._centerBox ||
            actor === Main.panel?._rightBox;
    }

    _onPanelEvent(event) {
        if (Main.sessionMode.isLocked || Main.sessionMode.isGreeter || isFingerprintActive())
            return Clutter.EVENT_PROPAGATE;
        if (Main.overview?.visible || Main.panel?.menuManager?.activeMenu) {
            this._lastTap = null;
            return Clutter.EVENT_PROPAGATE;
        }
        const type = event.type();
        if (type === Clutter.EventType.BUTTON_PRESS) {
            if (event.get_button() !== 1 || event.is_pointer_emulated?.())
                return Clutter.EVENT_PROPAGATE;
        } else if (type !== Clutter.EventType.TOUCH_BEGIN) {
            return Clutter.EVENT_PROPAGATE;
        }

        const source = event.get_source?.();
        if (!this._isEmptyPanelActor(source)) {
            this._lastTap = null;
            return Clutter.EVENT_PROPAGATE;
        }

        const [x, y] = event.get_coords();
        const nowUs = GLib.get_monotonic_time();
        if (this._lastTap &&
            (nowUs - this._lastTap.timeUs) <= DOUBLE_TAP_WINDOW_US &&
            Math.hypot(x - this._lastTap.x, y - this._lastTap.y) <= DOUBLE_TAP_MAX_DIST_PX) {
            this._lastTap = null;
            this._sleep();
            return Clutter.EVENT_STOP;
        }

        this._lastTap = {timeUs: nowUs, x, y};
        return Clutter.EVENT_PROPAGATE;
    }

    _blankDisplay() {
        try {
            Gio.DBus.session.call(
                'org.gnome.Mutter.DisplayConfig',
                '/org/gnome/Mutter/DisplayConfig',
                'org.freedesktop.DBus.Properties',
                'Set',
                new GLib.Variant('(ssv)', [
                    'org.gnome.Mutter.DisplayConfig',
                    'PowerSaveMode',
                    new GLib.Variant('i', 3),
                ]),
                null,
                Gio.DBusCallFlags.NONE,
                2000,
                null,
                () => {});
        } catch (e) {
            console.error(`GTS9WIFI display blank failed: ${e.message}`);
        }
    }

    _suspendNow() {
        try {
            Gio.DBus.system.call(
                'org.freedesktop.login1',
                '/org/freedesktop/login1',
                'org.freedesktop.login1.Manager',
                'Suspend',
                new GLib.Variant('(b)', [false]),
                null,
                Gio.DBusCallFlags.NONE,
                3000,
                null,
                (conn, res) => {
                    try {
                        conn.call_finish(res);
                    } catch {
                        // Suspend disabled (e.g. USB-root boot): blank OLED instead.
                        this._blankDisplay();
                    }
                });
        } catch (e) {
            console.error(`GTS9WIFI double-tap sleep failed: ${e.message}`);
            this._blankDisplay();
        }
    }

    _sleep() {
        if (this._lockPollId)
            return;
        triggerHaptic(18, 42000);
        // Match gts9wifi-power-key: lock before requesting logind Suspend so
        // GNOME's lock animation finishes before the OLED powers down (avoiding
        // logind's 5 s delay-inhibitor timeout on every suspend).
        const wantLock = this._screensaverSettings?.get_boolean('lock-enabled') ?? false;
        if (!wantLock || Main.screenShield?.locked || !Main.screenShield?.lock) {
            this._suspendNow();
            return;
        }
        try {
            Main.screenShield.lock(true);
        } catch {
            this._suspendNow();
            return;
        }
        let waitedMs = 0;
        this._lockPollId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 100, () => {
            waitedMs += 100;
            if (!Main.screenShield?.locked && waitedMs < SLEEP_LOCK_WAIT_MS)
                return GLib.SOURCE_CONTINUE;
            this._lockPollId = 0;
            this._suspendNow();
            return GLib.SOURCE_REMOVE;
        });
    }
}

export class ScreenshotBridge {
    constructor() {
        this._dbus = null;
        this._flash = null;
    }

    enable() {
        try {
            this._dbus = Gio.DBusExportedObject.wrapJSObject(SCREENSHOT_IFACE_XML, this);
            this._dbus.export(Gio.DBus.session, '/org/gnome/Shell/Extensions/Gts9wifi');
        } catch (e) {
            console.error(`GTS9WIFI ScreenshotBridge export failed: ${e.message}`);
            this._dbus = null;
        }
    }

    disable() {
        if (this._dbus) {
            try {
                this._dbus.unexport();
            } catch {}
            this._dbus = null;
        }
        if (this._flash) {
            try {
                this._flash.remove_all_transitions?.();
                Main.layoutManager.removeChrome(this._flash);
                this._flash.destroy();
            } catch {}
            this._flash = null;
        }
    }

    _showFlash() {
        if (!this._flash) {
            this._flash = new St.Widget({
                reactive: false,
                visible: false,
                style: 'background-color: #ffffff;',
            });
            Main.layoutManager.addTopChrome(this._flash, {
                trackFullscreen: true,
                affectsInputRegion: false,
                affectsStruts: false,
            });
        }
        this._flash.remove_all_transitions?.();
        this._flash.set_position(0, 0);
        this._flash.set_size(global.stage.width, global.stage.height);
        this._flash.opacity = 160;
        this._flash.show();
        this._flash.ease({
            opacity: 0,
            duration: 180,
            mode: Clutter.AnimationMode.EASE_OUT_QUAD,
            onComplete: () => this._flash?.hide(),
        });
    }

    TakeScreenshot(filename) {
        if (Main.sessionMode.isLocked || Main.sessionMode.isGreeter || isFingerprintActive())
            return false;
        const target = filename && filename.trim()
            ? filename.trim()
            : GLib.build_filenamev([
                GLib.get_home_dir(), 'Pictures', 'Screenshots',
                `Screenshot-${GLib.DateTime.new_now_local().format('%Y-%m-%d_%H-%M-%S')}.png`,
            ]);
        try {
            const parent = GLib.path_get_dirname(target);
            GLib.mkdir_with_parents(parent, 0o755);
            const stream = Gio.MemoryOutputStream.new_resizable();
            const shooter = new Shell.Screenshot();
            shooter.screenshot(false, stream, (src, res) => {
                try {
                    src.screenshot_finish(res);
                    stream.close(null);
                    const bytes = stream.steal_as_bytes();
                    try {
                        St.Clipboard.get_default().set_content(
                            St.ClipboardType.CLIPBOARD, 'image/png', bytes);
                    } catch {}
                    this._showFlash();
                    const file = Gio.File.new_for_path(target);
                    file.replace_contents_bytes_async(
                        bytes, null, false, Gio.FileCreateFlags.REPLACE_DESTINATION, null,
                        (f, writeRes) => {
                            try {
                                f.replace_contents_finish(writeRes);
                                Main.notify('Screenshot saved', GLib.path_get_basename(target));
                            } catch (writeErr) {
                                console.error(`GTS9WIFI screenshot write failed: ${writeErr.message}`);
                            }
                        });
                } catch (e) {
                    console.error(`GTS9WIFI Shell.Screenshot failed: ${e.message}`);
                    try {
                        Main.screenshotUI?.open();
                    } catch {}
                }
            });
            return true;
        } catch (e) {
            console.error(`GTS9WIFI TakeScreenshot failed: ${e.message}`);
            try {
                Main.screenshotUI?.open();
            } catch {}
            return false;
        }
    }
}

// Meta.Window maximize API: GNOME <= 48 takes Meta.MaximizeFlags and has
// get_maximized(); GNOME 49+ dropped both (no-arg maximize()/unmaximize(),
// is_maximized()). Feature-detect so one extension works on 46-50.
function isWindowMaximized(win) {
    if (typeof win.get_maximized === 'function')
        return win.get_maximized() !== 0;
    return !!win.is_maximized?.();
}

function maximizeWindow(win) {
    if (typeof win.get_maximized === 'function')
        win.maximize(Meta.MaximizeFlags.BOTH);
    else
        win.maximize();
}

function unmaximizeWindow(win) {
    if (typeof win.get_maximized === 'function')
        win.unmaximize(Meta.MaximizeFlags.BOTH);
    else
        win.unmaximize();
}

export function snapWindowHalf(win, half) {
    if (!win || win.get_window_type() !== Meta.WindowType.NORMAL || !win.can_maximize())
        return false;
    const monIdx = win.get_monitor();
    const work = Main.layoutManager.getWorkAreaForMonitor(monIdx);
    if (!work || work.width <= 0 || work.height <= 0)
        return false;
    const topH = Math.floor(work.height / 2);
    const bottomH = work.height - topH;
    const y = half === 'top' ? work.y : work.y + topH;
    const h = half === 'top' ? topH : bottomH;
    try {
        if (isWindowMaximized(win))
            unmaximizeWindow(win);
        win.move_resize_frame(true, work.x, y, work.width, h);
        GLib.timeout_add(GLib.PRIORITY_DEFAULT, 80, () => {
            try {
                if (win.get_compositor_private?.())
                    win.move_resize_frame(true, work.x, y, work.width, h);
            } catch {}
            return GLib.SOURCE_REMOVE;
        });
        return true;
    } catch (e) {
        console.error(`GTS9WIFI split snap failed: ${e.message}`);
        return false;
    }
}

export function snapFocusedWindowHalf(half) {
    let win = global.display.get_focus_window();
    if (!win || win.get_window_type() !== Meta.WindowType.NORMAL || !win.can_maximize()) {
        const ws = global.workspace_manager.get_active_workspace();
        const stacked = global.display.sort_windows_by_stacking(ws.list_windows()).reverse();
        win = stacked.find(w =>
            w.get_window_type() === Meta.WindowType.NORMAL &&
            !w.minimized &&
            !w.is_skip_taskbar() &&
            w.can_maximize());
    }
    return snapWindowHalf(win, half);
}

export class PortraitSplitScreen {
    constructor(settings) {
        this._settings = settings;
        this._settingsId = 0;
        this._grabEndId = 0;
    }

    enable() {
        this._settingsId = this._settings.connect('changed::portrait-split-screen', () => this._sync());
        this._sync();
    }

    disable() {
        if (this._settingsId)
            this._settings.disconnect(this._settingsId);
        this._settingsId = 0;
        this._disconnect();
    }

    _sync() {
        if (this._settings.get_boolean('portrait-split-screen'))
            this._connect();
        else
            this._disconnect();
    }

    _connect() {
        if (this._grabEndId)
            return;
        this._grabEndId = global.display.connect('grab-op-end', (_display, win, op) => {
            if (op !== Meta.GrabOp.MOVING || !win)
                return;
            if (win.get_window_type() !== Meta.WindowType.NORMAL || !win.can_maximize())
                return;
            const mon = Main.layoutManager.monitors?.[win.get_monitor()];
            if (!mon || mon.height <= mon.width)
                return; // Portrait monitors only.
            const [, py] = global.get_pointer();
            const bottomZone = Math.max(96, Math.round(mon.height * 0.12));
            if (py >= mon.y + mon.height - bottomZone) {
                if (snapWindowHalf(win, 'bottom'))
                    triggerHaptic(14, 34000);
            }
        });
    }

    _disconnect() {
        if (this._grabEndId)
            global.display.disconnect(this._grabEndId);
        this._grabEndId = 0;
    }
}

function spawnDetached(argv) {
    try {
        Gio.Subprocess.new(argv, Gio.SubprocessFlags.NONE);
    } catch (e) {
        console.error(`GTS9WIFI command failed (${argv.join(' ')}): ${e.message}`);
    }
}

const Tab9QuickToggle = GObject.registerClass(
class Tab9QuickToggle extends QuickSettings.QuickMenuToggle {
    _init(settings) {
        super._init({
            title: 'Tab9 Tablet',
            iconName: 'computer-symbolic',
            toggleMode: false,
        });
        this._settings = settings;
        this._items = new Map();
        this._settingIds = [];
        this._confirmStates = new Map();
        this._actionTimers = new Set();

        this.menu.setHeader('computer-symbolic', 'Tab9 Tablet Controls');
        this._buildMenu();

        this.connect('clicked', () => this.menu.toggle());
        this.menu.connect('open-state-changed', (_m, open) => {
            if (open)
                this._refreshControls();
            else
                this._resetConfirms();
        });

        for (const key of ['extra-dim-enabled', 'touch-lock-enabled', 'caffeine-enabled']) {
            this._settingIds.push(this._settings.connect(`changed::${key}`, () => {
                this._syncSettingItems();
                this._updateSummary();
            }));
        }
        this._syncSettingItems();
        this._updateSummary();
    }

    _scheduleAction(delayMs, fn) {
        const id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, delayMs, () => {
            this._actionTimers.delete(id);
            fn();
            return GLib.SOURCE_REMOVE;
        });
        this._actionTimers.add(id);
    }

    _addSwitch(id, label, onToggle) {
        const item = new PopupMenu.PopupSwitchMenuItem(label, false);
        item.connect('toggled', (_i, state) => {
            triggerHaptic(14, 34000);
            onToggle(state, item);
            this._updateSummary();
        });
        this.menu.addMenuItem(item);
        this._items.set(id, item);
        return item;
    }

    _addConfirmAction(id, label, confirmLabel, iconName, onConfirm) {
        const item = new PopupMenu.PopupImageMenuItem(label, iconName);
        const state = {item, label, confirmLabel, armed: false, timerId: 0};
        this._confirmStates.set(id, state);

        // Override activate so the first tap keeps the Quick Settings menu open
        // to show the 5-second confirmation prompt instead of immediately firing.
        item.activate = () => {
            if (!state.armed) {
                this._resetConfirms();
                state.armed = true;
                item.label.text = confirmLabel;
                triggerHaptic(12, 30000);
                state.timerId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, CONFIRM_TIMEOUT_MS, () => {
                    state.timerId = 0;
                    state.armed = false;
                    item.label.text = label;
                    return GLib.SOURCE_REMOVE;
                });
                return;
            }
            this._resetConfirms();
            triggerHaptic(22, 46000);
            Main.panel?.statusArea?.quickSettings?.menu?.close();
            onConfirm();
        };

        this.menu.addMenuItem(item);
        return item;
    }

    _resetConfirms() {
        for (const state of this._confirmStates.values()) {
            if (state.timerId) {
                GLib.source_remove(state.timerId);
                state.timerId = 0;
            }
            if (state.armed) {
                state.armed = false;
                state.item.label.text = state.label;
            }
        }
    }

    _buildMenu() {
        if (helperAvailable()) {
            this._addSwitch('charge-bypass', 'Charging bypass', (state, item) => {
                if (!setControl('charge-bypass', state))
                    item.setToggleState(!state);
            });
            this._addSwitch('charge-limit', 'Limit charging to 80 %', (state, item) => {
                if (!setControl('charge-limit', state))
                    item.setToggleState(!state);
            });
            this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        }

        this._addSwitch('extra-dim', 'Extra Dim (OLED)', state => {
            this._settings.set_boolean('extra-dim-enabled', state);
        });
        this._addSwitch('touch-lock', 'S Pen Touch Lock', state => {
            this._settings.set_boolean('touch-lock-enabled', state);
        });
        this._addSwitch('caffeine', 'Keep Screen Awake', state => {
            this._settings.set_boolean('caffeine-enabled', state);
        });

        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        const splitTop = new PopupMenu.PopupImageMenuItem('Split Top Half', 'go-top-symbolic');
        splitTop.connect('activate', () => {
            Main.panel?.statusArea?.quickSettings?.menu?.close();
            this._scheduleAction(180, () => {
                if (snapFocusedWindowHalf('top'))
                    triggerHaptic(14, 34000);
            });
        });
        this.menu.addMenuItem(splitTop);

        const splitBottom = new PopupMenu.PopupImageMenuItem('Split Bottom Half', 'go-bottom-symbolic');
        splitBottom.connect('activate', () => {
            Main.panel?.statusArea?.quickSettings?.menu?.close();
            this._scheduleAction(180, () => {
                if (snapFocusedWindowHalf('bottom'))
                    triggerHaptic(14, 34000);
            });
        });
        this.menu.addMenuItem(splitBottom);

        const shot = new PopupMenu.PopupImageMenuItem('Take Screenshot', 'camera-photo-symbolic');
        shot.connect('activate', () => {
            triggerHaptic(18, 42000);
            Main.panel?.statusArea?.quickSettings?.menu?.close();
            this._scheduleAction(250, () => {
                try {
                    Main.screenshotUI?.open();
                } catch {}
            });
        });
        this.menu.addMenuItem(shot);

        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        const hasAndroidGui = GLib.file_test('/usr/local/bin/gts9wifi-to-android', GLib.FileTest.IS_EXECUTABLE);
        const hasAndroidSbin = GLib.file_test('/usr/local/sbin/ubuntu-to-android', GLib.FileTest.IS_EXECUTABLE);
        if (hasAndroidGui || hasAndroidSbin) {
            this._addConfirmAction(
                'switch-android',
                'Switch to Android',
                'Confirm: Switch to Android?',
                'phone-symbolic',
                () => spawnDetached(hasAndroidGui
                    ? ['/usr/local/bin/gts9wifi-to-android']
                    : ['sudo', '-n', '/usr/local/sbin/ubuntu-to-android']));
        }
        this._addConfirmAction(
            'reboot-recovery',
            'Reboot to Recovery',
            'Confirm: Reboot to Recovery?',
            'system-reboot-symbolic',
            () => spawnDetached(['sudo', '-n', '/usr/bin/systemctl', 'reboot', 'recovery']));

        this._refreshControls();
    }

    _refreshControls() {
        if (!helperAvailable())
            return;
        for (const c of listControls()) {
            const item = this._items.get(c.name);
            if (item)
                item.setToggleState(c.enabled);
        }
        this._updateSummary();
    }

    _syncSettingItems() {
        this._items.get('extra-dim')?.setToggleState(this._settings.get_boolean('extra-dim-enabled'));
        this._items.get('touch-lock')?.setToggleState(this._settings.get_boolean('touch-lock-enabled'));
        this._items.get('caffeine')?.setToggleState(this._settings.get_boolean('caffeine-enabled'));
    }

    _updateSummary() {
        const active = [];
        if (this._items.get('charge-bypass')?.state)
            active.push('Bypass');
        if (this._settings.get_boolean('extra-dim-enabled'))
            active.push('Dim');
        if (this._settings.get_boolean('touch-lock-enabled'))
            active.push('Pen only');
        if (this._settings.get_boolean('caffeine-enabled'))
            active.push('Awake');
        this.checked = active.length > 0;
        this.subtitle = active.join(' · ') || null;
    }

    destroy() {
        this._resetConfirms();
        for (const id of this._actionTimers) {
            try {
                GLib.source_remove(id);
            } catch {}
        }
        this._actionTimers.clear();
        for (const id of this._settingIds) {
            try {
                this._settings.disconnect(id);
            } catch {}
        }
        this._settingIds = [];
        super.destroy();
    }
});

const Tab9QuickIndicator = GObject.registerClass(
class Tab9QuickIndicator extends QuickSettings.SystemIndicator {
    _init(settings) {
        super._init();
        this._toggle = new Tab9QuickToggle(settings);
        this.quickSettingsItems.push(this._toggle);
    }

    destroy() {
        this.quickSettingsItems.forEach(item => item.destroy());
        super.destroy();
    }
});

export class Tab9QuickSettings {
    constructor(settings) {
        this._settings = settings;
        this._settingsId = 0;
        this._indicator = null;
    }

    enable() {
        this._settingsId = this._settings.connect('changed::quick-settings-toggles', () => this._sync());
        this._sync();
    }

    disable() {
        if (this._settingsId)
            this._settings.disconnect(this._settingsId);
        this._settingsId = 0;
        this._destroyIndicator();
    }

    _sync() {
        if (this._settings.get_boolean('quick-settings-toggles'))
            this._createIndicator();
        else
            this._destroyIndicator();
    }

    _createIndicator() {
        if (this._indicator)
            return;
        try {
            this._indicator = new Tab9QuickIndicator(this._settings);
            Main.panel.statusArea.quickSettings.addExternalIndicator(this._indicator);
        } catch (e) {
            console.error(`GTS9WIFI Quick Settings init failed: ${e.message}`);
            this._destroyIndicator();
        }
    }

    _destroyIndicator() {
        if (!this._indicator)
            return;
        try {
            this._indicator.destroy();
        } catch {}
        this._indicator = null;
    }
}
