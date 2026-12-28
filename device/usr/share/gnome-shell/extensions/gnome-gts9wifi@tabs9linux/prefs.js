// SPDX-License-Identifier: MIT
//
// The extension's own settings page, reachable from the Extensions app or with
//   gnome-extensions prefs gnome-gts9wifi@tabs9linux

import Adw from 'gi://Adw';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk';

import {ExtensionPreferences, gettext as _} from 'resource:///org/gnome/Shell/Extensions/js/extensions/prefs.js';

import {helperAvailable, listControls, setControl} from './deviceControls.js';

function readText(path) {
    try {
        const [, bytes] = GLib.file_get_contents(path);
        return new TextDecoder().decode(bytes).trim();
    } catch {
        return null;
    }
}

function readBatterySummary() {
    const base = ['/sys/class/power_supply/sm5714-battery', '/sys/class/power_supply/battery']
        .find(p => GLib.file_test(p, GLib.FileTest.IS_DIR));
    if (!base)
        return null;
    const cap = readText(`${base}/capacity`);
    const status = readText(`${base}/status`) || 'Unknown';
    const tempRaw = readText(`${base}/temp`);
    const voltRaw = readText(`${base}/voltage_now`);
    const currRaw = readText(`${base}/current_now`);

    const parts = [];
    if (cap !== null)
        parts.push(`${cap}% (${status})`);
    if (voltRaw && currRaw && /^-?\d+$/.test(voltRaw) && /^-?\d+$/.test(currRaw)) {
        const watts = (Number(voltRaw) * Number(currRaw)) / 1e12;
        if (Number.isFinite(watts))
            parts.push(`${watts >= 0 ? '+' : ''}${watts.toFixed(1)} W`);
    }
    if (tempRaw && /^-?\d+$/.test(tempRaw))
        parts.push(`${(Number(tempRaw) / 10).toFixed(1)} °C`);
    return parts.join(' · ') || null;
}

function readRootStorageSummary() {
    const mounts = readText('/proc/mounts') || '';
    let rootDev = null;
    for (const line of mounts.split('\n')) {
        const cols = line.split(' ');
        if (cols[1] === '/') {
            rootDev = cols[0];
            break;
        }
    }
    if (!rootDev)
        return null;
    const devBase = rootDev.replace('/dev/', '');
    let disk = devBase;
    let bus = 'block';
    const mMmc = devBase.match(/^(mmcblk\d+)p\d+$/);
    const mSd = devBase.match(/^(sd[a-z]+)\d+$/);
    if (mMmc) {
        disk = mMmc[1];
        bus = 'microSD';
    } else if (mSd) {
        disk = mSd[1];
        bus = 'USB';
    }
    const schedRaw = readText(`/sys/block/${disk}/queue/scheduler`) || '';
    const mSched = schedRaw.match(/\[([^\]]+)\]/);
    const sched = mSched ? mSched[1] : null;
    const parts = [`${bus} (${disk})`];
    if (sched)
        parts.push(`scheduler: ${sched}`);
    return parts.join(' · ');
}

export default class Gts9wifiPreferences extends ExtensionPreferences {
    fillPreferencesWindow(window) {
        const settings = this.getSettings();
        const page = new Adw.PreferencesPage({
            title: _('Device controls'),
            icon_name: 'preferences-system-symbolic',
        });

        const statusGroup = this._statusGroup(window);
        if (statusGroup)
            page.add(statusGroup);

        const controls = helperAvailable() ? listControls() : [];
        if (controls.length === 0) {
            const group = new Adw.PreferencesGroup();
            group.add(new Adw.ActionRow({
                title: _('No device controls found'),
                subtitle: _('Hardware charging/wake toggles only appear on the Galaxy Tab S9 Wi-Fi (SM-X710) Linux ports.'),
            }));
            page.add(group);
        } else {
            const groups = new Map();
            for (const control of controls) {
                if (!groups.has(control.group)) {
                    const group = new Adw.PreferencesGroup({title: control.group});
                    groups.set(control.group, group);
                    page.add(group);
                }

                const row = new Adw.SwitchRow({
                    title: control.label,
                    subtitle: control.description,
                    active: control.enabled,
                });

                // Reverting `active` after a refusal re-emits this signal, so guard
                // against recursing into it.
                let reverting = false;
                row.connect('notify::active', () => {
                    if (reverting)
                        return;
                    if (setControl(control.name, row.active))
                        return;

                    reverting = true;
                    row.active = !row.active;
                    reverting = false;
                });

                groups.get(control.group).add(row);
            }
        }

        page.add(this._displayGroup(settings));
        page.add(this._tabletGroup(settings));
        const boot = this._bootGroup();
        if (boot)
            page.add(boot);
        page.add(this._lockGroup());
        page.add(this._touchscreenGroup(settings));
        page.add(this._keyboardGroup(settings));
        window.add(page);
    }

    _statusGroup(window) {
        const batt = readBatterySummary();
        const storage = readRootStorageSummary();
        const hasDoctor = GLib.file_test('/usr/bin/gts9wifi-doctor', GLib.FileTest.IS_EXECUTABLE);
        if (!batt && !storage && !hasDoctor)
            return null;

        const group = new Adw.PreferencesGroup({title: _('Live status')});
        if (batt) {
            group.add(new Adw.ActionRow({
                title: _('Battery & power'),
                subtitle: batt,
            }));
        }
        if (storage) {
            group.add(new Adw.ActionRow({
                title: _('Ubuntu boot drive'),
                subtitle: storage,
            }));
        }
        if (hasDoctor) {
            const row = new Adw.ActionRow({
                title: _('System health check'),
                subtitle: _('Run gts9wifi-doctor across all 11 hardware subsystems.'),
            });
            const btn = new Gtk.Button({
                label: _('Run'),
                valign: Gtk.Align.CENTER,
            });
            btn.connect('clicked', () => this._runDoctorDialog(window, btn));
            row.add_suffix(btn);
            row.activatable_widget = btn;
            group.add(row);
        }
        return group;
    }

    _runDoctorDialog(window, btn) {
        btn.sensitive = false;
        btn.label = _('Checking…');
        try {
            const proc = Gio.Subprocess.new(
                ['/usr/bin/gts9wifi-doctor', '--no-color'],
                Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE);
            proc.communicate_utf8_async(null, null, (p, res) => {
                btn.sensitive = true;
                btn.label = _('Run');
                let out = '';
                try {
                    const [, stdout, stderr] = p.communicate_utf8_finish(res);
                    out = (stdout || stderr || 'No output').trim();
                } catch (e) {
                    out = `Error running gts9wifi-doctor: ${e.message}`;
                }
                const dialog = new Adw.Dialog({
                    title: _('gts9wifi-doctor'),
                    content_width: 560,
                    content_height: 480,
                });
                const box = new Gtk.Box({
                    orientation: Gtk.Orientation.VERTICAL,
                    spacing: 8,
                    margin_top: 12,
                    margin_bottom: 12,
                    margin_start: 12,
                    margin_end: 12,
                });
                const view = new Gtk.TextView({
                    editable: false,
                    monospace: true,
                    wrap_mode: Gtk.WrapMode.WORD_CHAR,
                });
                view.buffer.set_text(out, -1);
                const scroll = new Gtk.ScrolledWindow({vexpand: true, hexpand: true});
                scroll.set_child(view);
                const copyBtn = new Gtk.Button({label: _('Copy report')});
                copyBtn.connect('clicked', () => {
                    window.get_clipboard()?.set(out);
                    copyBtn.label = _('Copied');
                });
                box.append(scroll);
                box.append(copyBtn);
                dialog.set_child(box);
                dialog.present(window);
            });
        } catch {
            btn.sensitive = true;
            btn.label = _('Run');
        }
    }

    _displayGroup(settings) {
        const group = new Adw.PreferencesGroup({title: _('Display & OLED')});

        const hzRow = new Adw.SwitchRow({
            title: _('Drop to 60 Hz in Power Saver'),
            subtitle: _('Automatically switch the OLED to 60 Hz when Power Saver is enabled, and restore 120 Hz in Balanced or Performance.'),
        });
        settings.bind('auto-60hz-power-saver', hzRow, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(hzRow);

        const dimRow = new Adw.SwitchRow({
            title: _('Extra Dim'),
            subtitle: _('Dim the OLED below minimum hardware backlight for dark rooms (pauses automatically for the fingerprint reader).'),
        });
        settings.bind('extra-dim-enabled', dimRow, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(dimRow);

        const dimLevelRow = new Adw.SpinRow({
            title: _('Extra Dim strength (%)'),
            subtitle: _('Darkness level when Extra Dim is active.'),
            adjustment: new Gtk.Adjustment({
                lower: 10,
                upper: 75,
                step_increment: 5,
                page_increment: 10,
                value: settings.get_int('extra-dim-level'),
            }),
        });
        settings.bind('extra-dim-level', dimLevelRow, 'value', Gio.SettingsBindFlags.DEFAULT);
        settings.bind('extra-dim-enabled', dimLevelRow, 'sensitive', Gio.SettingsBindFlags.GET);
        group.add(dimLevelRow);

        const awakeRow = new Adw.SwitchRow({
            title: _('Keep screen awake'),
            subtitle: _('Prevent idle screen blanking and suspend while reading or watching content.'),
        });
        settings.bind('caffeine-enabled', awakeRow, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(awakeRow);

        return group;
    }

    _tabletGroup(settings) {
        const group = new Adw.PreferencesGroup({title: _('Tablet & S Pen')});

        const lockRow = new Adw.SwitchRow({
            title: _('S Pen Touch Lock'),
            subtitle: _('Ignore finger touches below the top bar while keeping the S Pen active for palm-free drawing and note-taking.'),
        });
        settings.bind('touch-lock-enabled', lockRow, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(lockRow);

        const rotRow = new Adw.SwitchRow({
            title: _('Pause auto-rotate while using S Pen'),
            subtitle: _('Temporarily lock orientation while the S Pen is hovering or writing so the screen does not flip flat on a desk.'),
        });
        settings.bind('spen-rotation-lock', rotRow, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(rotRow);

        const edgeRow = new Adw.SwitchRow({
            title: _('Edge-swipe Back and Forward'),
            subtitle: _('Swipe inward from the left or right screen edge to navigate Back or Forward (Android style).'),
        });
        settings.bind('edge-gestures-enabled', edgeRow, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(edgeRow);

        const tapSleepRow = new Adw.SwitchRow({
            title: _('Double-tap top bar to sleep'),
            subtitle: _('Double-tap empty space on the top panel to put the tablet to sleep without reaching for the power key.'),
        });
        settings.bind('double-tap-topbar-sleep', tapSleepRow, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(tapSleepRow);

        const splitRow = new Adw.SwitchRow({
            title: _('Portrait top/bottom split-screen'),
            subtitle: _('Drag a window to the bottom edge in portrait mode, or use Quick Settings, to snap apps 50-50 top and bottom.'),
        });
        settings.bind('portrait-split-screen', splitRow, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(splitRow);

        const maxRow = new Adw.SwitchRow({
            title: _('Auto-maximize new apps'),
            subtitle: _('Open new normal app windows maximized on the 11-inch screen (you can still snap side-by-side anytime).'),
        });
        settings.bind('auto-maximize-windows', maxRow, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(maxRow);

        const qsRow = new Adw.SwitchRow({
            title: _('Tab9 Tablet menu in Quick Settings'),
            subtitle: _('Add a 1-tap menu in GNOME Quick Settings for Charge Bypass, 80 % limit, Extra Dim, Touch Lock, Keep Awake, Portrait Split, Screenshot, Switch to Android, and Reboot to Recovery.'),
        });
        settings.bind('quick-settings-toggles', qsRow, 'active', Gio.SettingsBindFlags.DEFAULT);
        group.add(qsRow);

        return group;
    }

    _bootGroup() {
        let lines;
        try {
            const [, bytes] = GLib.file_get_contents('/usr/share/gts9wifi/boot-animation/animations.list');
            lines = new TextDecoder().decode(bytes).split('\n');
        } catch {
            return null;
        }
        const ids = [];
        const labels = new Gtk.StringList();
        for (const line of lines) {
            const [id, label] = line.split('|');
            if (!id)
                continue;
            ids.push(id);
            labels.append(label || id);
        }
        if (ids.length === 0)
            return null;

        const choice = '/var/lib/gts9wifi/boot-animation';
        let current = 'blackhole';
        try {
            current = new TextDecoder().decode(GLib.file_get_contents(choice)[1]).trim();
        } catch {}

        const group = new Adw.PreferencesGroup({title: _('Boot')});
        const row = new Adw.ComboRow({
            title: _('Boot animation'),
            subtitle: _('Shown from the moment the screen comes on until the login screen.'),
            model: labels,
            selected: Math.max(0, ids.indexOf(current)),
        });
        row.connect('notify::selected', () => {
            try {
                GLib.file_set_contents(choice, `${ids[row.selected]}\n`);
            } catch (e) {
                logError(e, 'gts9wifi: cannot save the boot animation');
            }
        });
        group.add(row);
        return group;
    }

    _lockGroup() {
        const group = new Adw.PreferencesGroup({title: _('Screen lock')});
        this._screensaver = new Gio.Settings({schema_id: 'org.gnome.desktop.screensaver'});
        const row = new Adw.SwitchRow({
            title: _('Wake without the password'),
            subtitle: _('The password is asked once, at login: after that the power key and the screen timeout only turn the screen off, and waking goes straight back to the desktop.'),
        });
        this._screensaver.bind('lock-enabled', row, 'active',
            Gio.SettingsBindFlags.DEFAULT | Gio.SettingsBindFlags.INVERT_BOOLEAN);
        row.connect('notify::active', () => {
            if (this._screensaver.settings_schema.has_key('ubuntu-lock-on-suspend'))
                this._screensaver.set_boolean('ubuntu-lock-on-suspend', !row.active);
        });
        group.add(row);
        return group;
    }

    _touchscreenGroup(settings) {
        const group = new Adw.PreferencesGroup({title: _('Touchscreen')});
        const modes = ['off', 'two-finger-tap', 'long-press', 'both'];
        const labels = Gtk.StringList.new([
            _('Off'),
            _('Two-finger tap'),
            _('One-finger long press'),
            _('Both (two-finger tap + long press)'),
        ]);

        const current = settings.get_string('touch-right-click-mode');
        const modeRow = new Adw.ComboRow({
            title: _('Touchscreen right-click'),
            subtitle: _('Trigger a global right-click (including X11/Wayland apps) by finger touch without affecting scroll, pinch-zoom, or the on-screen keyboard.'),
            model: labels,
            selected: Math.max(0, modes.indexOf(current)),
        });

        const delayRow = new Adw.SpinRow({
            title: _('Long-press delay (ms)'),
            subtitle: _('How long to hold one finger still before right-click arms (lift to open menu).'),
            adjustment: new Gtk.Adjustment({
                lower: 300,
                upper: 1200,
                step_increment: 50,
                page_increment: 100,
                value: settings.get_int('touch-right-click-delay'),
            }),
        });
        settings.bind('touch-right-click-delay', delayRow, 'value',
            Gio.SettingsBindFlags.DEFAULT);

        const hapticRow = new Adw.SwitchRow({
            title: _('Haptic buzz on right-click'),
            subtitle: _('Play a subtle vibration pulse when long-press or two-finger right-click triggers.'),
        });
        settings.bind('touch-right-click-haptics', hapticRow, 'active',
            Gio.SettingsBindFlags.DEFAULT);

        const syncSensitivity = mode => {
            delayRow.sensitive = mode === 'long-press' || mode === 'both';
            hapticRow.sensitive = mode !== 'off';
        };
        syncSensitivity(current);

        let syncing = false;
        modeRow.connect('notify::selected', () => {
            if (syncing)
                return;
            const mode = modes[modeRow.selected] ?? 'two-finger-tap';
            settings.set_string('touch-right-click-mode', mode);
            syncSensitivity(mode);
        });
        settings.connect('changed::touch-right-click-mode', () => {
            const mode = settings.get_string('touch-right-click-mode');
            const idx = modes.indexOf(mode);
            syncSensitivity(mode);
            if (idx >= 0 && modeRow.selected !== idx) {
                syncing = true;
                modeRow.selected = idx;
                syncing = false;
            }
        });

        group.add(modeRow);
        group.add(delayRow);
        group.add(hapticRow);
        return group;
    }

    _keyboardGroup(settings) {
        const group = new Adw.PreferencesGroup({title: _('Keyboard')});
        const row = new Adw.SwitchRow({
            title: _('Floating keyboard button'),
            subtitle: _('A draggable button that opens the on-screen keyboard, for apps that do not open it on their own (X11 apps, Wine).'),
        });
        settings.bind('keyboard-button', row, 'active',
            Gio.SettingsBindFlags.DEFAULT);
        group.add(row);
        return group;
    }
}
