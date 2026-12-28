#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Install and configure Tabula OSK (GNOME 50/51) with Android/Gboard-style
# tablet defaults tuned for the Galaxy Tab S9 Wi-Fi (SM-X710).
#
# Usage:
#   bash scripts/install-tabula-osk.sh [OPTIONS]
#
# Options:
#   --version TAG          Install a specific release tag (default: latest)
#   --with-typing-booster  Also install ibus-typing-booster via apt and enable it
#   --keep-floating-btn    Keep Tab9 Extras' floating keyboard button enabled
#   --keep-qs-tile         Keep Tabula OSK's Quick Settings tile (hidden by default)
#   --uninstall            Uninstall Tabula OSK and re-enable Tab9 Extras' button
#   --dry-run              Print planned actions without changing anything
#   -h, --help             Show this help
set -euo pipefail

UUID="tabula-osk@besho-sho"
EXT_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions/$UUID"
VERSION="latest"
WITH_TB=0
SKIP_APT=0
KEEP_BTN=0
KEEP_QS_TILE=0
UNINSTALL=0
DRY_RUN=0

usage() {
	sed -n '3,16p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
	case "$1" in
		--version) VERSION=${2:?missing tag for --version}; shift 2 ;;
		--with-typing-booster) WITH_TB=1; shift ;;
		--skip-apt) SKIP_APT=1; shift ;;
		--keep-floating-btn) KEEP_BTN=1; shift ;;
		--keep-qs-tile) KEEP_QS_TILE=1; shift ;;
		--uninstall) UNINSTALL=1; shift ;;
		--dry-run) DRY_RUN=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
	esac
done

# When invoked over SSH or sudo -u, connect to the active user session bus if available.
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "/run/user/$(id -u)/bus" ]; then
	export XDG_RUNTIME_DIR="/run/user/$(id -u)"
	export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
fi

run() {
	if [ "$DRY_RUN" -eq 1 ]; then
		echo "  [dry-run] $*"
	else
		"$@"
	fi
}

if [ "$UNINSTALL" -eq 1 ]; then
	echo "== Uninstalling $UUID"
	if command -v gnome-extensions >/dev/null 2>&1; then
		run gnome-extensions disable "$UUID" 2>/dev/null || true
		run gnome-extensions uninstall "$UUID" 2>/dev/null || true
	elif [ -d "$EXT_DIR" ]; then
		run rm -rf "$EXT_DIR"
	fi
	if command -v gsettings >/dev/null 2>&1 && \
	   gsettings list-schemas 2>/dev/null | grep -qx 'org.gnome.shell.extensions.gts9wifi'; then
		run gsettings set org.gnome.shell.extensions.gts9wifi keyboard-button true
	fi
	echo "Done. Log out and back in to return to GNOME's built-in on-screen keyboard."
	exit 0
fi

if [ "$VERSION" = latest ]; then
	URL="https://github.com/BeShO-ShO/tabula-osk/releases/latest/download/tabula-osk@besho-sho.shell-extension.zip"
else
	URL="https://github.com/BeShO-ShO/tabula-osk/releases/download/$VERSION/tabula-osk@besho-sho.shell-extension.zip"
fi

if [ "$DRY_RUN" -eq 0 ]; then
	for cmd in curl gnome-extensions gsettings; do
		command -v "$cmd" >/dev/null 2>&1 || { echo "missing required tool: $cmd" >&2; exit 1; }
	done
fi

tmp=$(mktemp -d /tmp/tabula-osk.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
zip="$tmp/$UUID.shell-extension.zip"

echo "== Downloading Tabula OSK ($VERSION)"
run curl -fSL "$URL" -o "$zip"

echo "== Installing GNOME Shell extension ($UUID)"
run gnome-extensions install --force "$zip"

if [ "$KEEP_QS_TILE" -eq 0 ]; then
	if [ "$DRY_RUN" -eq 1 ]; then
		echo "  [dry-run] disable Tabula OSK Quick Settings tile in $EXT_DIR/extension.js"
	elif [ -f "$EXT_DIR/extension.js" ]; then
		sed -i 's|^\([[:space:]]*\)this\._buildQuickToggle();|\1// this._buildQuickToggle();|' \
			"$EXT_DIR/extension.js"
	fi
fi

if [ "$WITH_TB" -eq 1 ] && [ "$SKIP_APT" -eq 0 ]; then
	echo "== Installing ibus-typing-booster"
	run sudo apt-get update -qq
	run sudo apt-get install -y ibus-typing-booster
fi

echo "== Applying Galaxy Tab S9 Android/Gboard defaults"
SCHEMA_DIR="$EXT_DIR/schemas"
apply_key() {
	run gsettings --schemadir "$SCHEMA_DIR" set org.gnome.shell.extensions.tabula-osk "$1" "$2"
}

apply_key theme "'material'"
apply_key layout-variant "'phone'"
apply_key layout-cycle "['phone', 'us']"
apply_key dock-bottom "true"
apply_key dock-full-strip "true"
apply_key full-strip-centered-keys "true"
apply_key height-percent "34"
apply_key height-percent-portrait "26"
apply_key auto-show "true"
apply_key auto-show-touch-only "true"
apply_key hide-on-hardware-key "true"
apply_key suggestions-enabled "true"
apply_key swipe-typing "true"
apply_key clipboard-chip "true"
apply_key long-press "true"
apply_key auto-capitalize "true"
apply_key double-space-period "true"
if [ "$WITH_TB" -eq 1 ]; then
	apply_key use-typing-booster "true"
fi

if [ "$KEEP_BTN" -eq 0 ]; then
	if [ "$DRY_RUN" -eq 1 ]; then
		echo "  [dry-run] gsettings set org.gnome.shell.extensions.gts9wifi keyboard-button false"
	elif gsettings list-schemas 2>/dev/null | grep -qx 'org.gnome.shell.extensions.gts9wifi'; then
		gsettings set org.gnome.shell.extensions.gts9wifi keyboard-button false
	fi
fi

echo "== Enabling $UUID"
enabled=0
if [ "$DRY_RUN" -eq 1 ]; then
	echo "  [dry-run] gnome-extensions enable $UUID"
	enabled=1
elif gnome-extensions enable "$UUID" 2>/dev/null; then
	enabled=1
fi

echo ""
echo "=============================================="
echo " Tabula OSK installed with Gboard tablet preset!"
if [ "$enabled" -eq 0 ]; then
	echo " On Wayland, log out and back in first, then run:"
	echo "   gnome-extensions enable $UUID"
else
	echo " Log out and back in if the new keyboard does not appear right away."
fi
echo " Customize anytime: gnome-extensions prefs $UUID"
echo "=============================================="
