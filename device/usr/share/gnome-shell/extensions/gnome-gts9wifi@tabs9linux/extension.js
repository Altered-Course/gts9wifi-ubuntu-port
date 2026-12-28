// SPDX-License-Identifier: MIT
//
// Tab9 Extras extension for Galaxy Tab S9 Wi-Fi (SM-X710) Linux ports.
// Coordinates device controls, OSK helpers, touch right-click, sleep-warning
// suppression, and tablet polish modules (Extra Dim, S Pen Touch Lock,
// edge gestures, S Pen rotation lock, auto 60/120 Hz, Keep Awake,
// Auto Maximize, and Quick Settings controls).

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

import {KeyboardButton} from './keyboardButton.js';
import {OskFocus} from './oskFocus.js';
import {SleepWarning} from './sleepWarning.js';
import {
    AutoMaximize,
    AutoRefreshRate,
    DoubleTapTopBarSleep,
    EdgeGestures,
    ExtraDim,
    KeepAwake,
    PortraitSplitScreen,
    ScreenshotBridge,
    SpenRotationLock,
    Tab9QuickSettings,
    TouchLock,
} from './tabletPolish.js';
import {TouchRightClick} from './touchRightClick.js';

export default class Gts9wifiExtension extends Extension {
    enable() {
        const settings = this.getSettings();
        this._oskFocus = new OskFocus();
        this._keyboardButton = new KeyboardButton(settings);
        this._touchRightClick = new TouchRightClick(settings,
            (x, y) => this._keyboardButton?.containsPoint(x, y) ?? false);
        this._sleepWarning = new SleepWarning();
        this._tabletModules = [
            this._oskFocus,
            this._keyboardButton,
            this._touchRightClick,
            this._sleepWarning,
            new ExtraDim(settings),
            new TouchLock(settings),
            new EdgeGestures(settings),
            new SpenRotationLock(settings),
            new AutoRefreshRate(settings),
            new KeepAwake(settings),
            new AutoMaximize(settings),
            new DoubleTapTopBarSleep(settings),
            new PortraitSplitScreen(settings),
            new ScreenshotBridge(),
            new Tab9QuickSettings(settings),
        ];

        for (const mod of this._tabletModules) {
            try {
                mod.enable();
            } catch (e) {
                console.error(`gnome-gts9wifi: module enable failed: ${e.message}`);
            }
        }
    }

    disable() {
        if (this._tabletModules) {
            for (let i = this._tabletModules.length - 1; i >= 0; i--) {
                try {
                    this._tabletModules[i].disable();
                } catch (e) {
                    console.error(`gnome-gts9wifi: module disable failed: ${e.message}`);
                }
            }
        }
        this._tabletModules = null;
        this._sleepWarning = null;
        this._touchRightClick = null;
        this._keyboardButton = null;
        this._oskFocus = null;
    }
}
