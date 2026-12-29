#!/bin/bash
# SPDX-License-Identifier: MIT
# Apply post-build Ubuntu 26.04 device fixes and smoothness polish directly onto
# a running Galaxy Tab S9 Wi-Fi (SM-X710) without rebuilding the 2 GB installer zip.
#
# Updates installed:
#   - /usr/bin/gts9wifi-doctor (first-boot health checker & sanitized report)
#   - /etc/apt/preferences.d/gts9wifi-sensors (pins hexagonrpcd + iio-sensor-proxy)
#   - /usr/libexec/gts9wifi-power-profile (UPower PowerProfiles, performance mode, compositor nice)
#   - /usr/lib/systemd/user/org.gnome.Shell@.service.d/10-gts9wifi-120hz.conf (GNOME 50 120 Hz pacing)
#   - /usr/lib/udev/rules.d/71-gts9wifi-mmc-readahead.rules (bfq + 256 KiB readahead for SD & USB, no USB storage autosuspend)
#   - /usr/lib/udev/rules.d/90-gts9wifi-hide-android.rules (match internal UFS by ufshc, never hide USB drives)
#   - /usr/libexec/gts9wifi-usb-gadget (skip peripheral gadget & autosuspend when booted from USB)
#   - /usr/local/sbin/ubuntu-to-android (ufshc-safe boot partition check for USB-booted Ubuntu)
#   - /etc/firefox/policies/policies.json (RAM cache, 60s sessionstore, touch UI density, GTK4 file picker)
#   - /etc/systemd/journald.conf.d/20-gts9wifi-sdcard.conf (5m journal sync + rate limit)
#   - /etc/UPower/UPower.conf.d/90-gts9wifi-critical-battery.conf (clean 5% power-off for USB/SD safety)
#   - /usr/lib/systemd/system-sleep/90-gts9wifi-sync (pre-suspend filesystem sync)
#   - /etc/default/apport & /etc/apt/apt.conf.d/20auto-upgrades (disable crash popups & background apt stalls)
#   - /usr/libexec/gts9wifi-haptic & /usr/libexec/gts9wifi-power-key (haptics + Power+VolDown screenshots)
#   - /etc/environment.d/62-gts9wifi-wayland.conf (native Wayland for Electron, Qt, Firefox, SDL2)
#   - /usr/libexec/gts9wifi-thermal-charge + systemd service (42 °C fast-charge step-down, 38 °C restore)
#   - /usr/libexec/gts9wifi-bt-autopause + user service (auto-pause MPRIS & mute on BT audio disconnect)
#   - /etc/sudoers.d/gts9wifi-recovery (0440, passwordless Reboot to Recovery from Quick Settings)
#   - Tab9 Extras tablet pack (Extra Dim, S Pen Touch Lock & rotation lock, Edge Back/Forward, Auto 60 Hz,
#     Keep Awake, Auto-maximize, Double-tap top bar sleep, Portrait 50-50 split-screen, Quick Settings
#     menu with 2-tap Switch to Android & Reboot to Recovery, Live status & gts9wifi-doctor UI)
#   - Touch-friendly GTK3/GTK4 scrollbar & headerbar CSS, OLED dark + auto-hide dock gschema defaults
#   - /etc/fstab rootfs mount options (noatime,lazytime; default 5s commit) + fstrim.timer
#   - /etc/chromium.d/90-gts9wifi (unset GTK4 TU_DEBUG=flushall + 256 MiB /tmp RAM cache for Chromium)
#   - /etc/sysctl.d/90-gts9wifi-zram.conf & /etc/tmpfiles.d/90-gts9wifi-thp.conf (zram watermarks + THP madvise)
#   - /usr/lib/systemd/user/localsearch-3.service.d/10-gts9wifi-idle.conf (idle I/O & CPU cap for file indexer)
#   - Tabula OSK (Android/Gboard-style GNOME 50 keyboard + helper at /usr/local/bin/gts9wifi-install-tabula-osk)
#
# Usage:
#   # On the tablet (applies everything + installs Tabula OSK):
#   sudo bash scripts/apply-device-updates.sh
#
#   # From your PC over USB (172.16.42.1) or Wi-Fi SSH:
#   bash scripts/apply-device-updates.sh --ssh ubuntu@172.16.42.1
#
# Options:
#   --ssh USER@HOST        Copy files over SSH and apply remotely with interactive sudo
#   --no-osk               Skip installing Tabula OSK (keep stock GNOME on-screen keyboard)
#   --with-typing-booster  Also install ibus-typing-booster for multi-language predictions
#   --dry-run              Show what would be backed up and installed without writing
#   --root DIR             Install into an alternate rootfs directory (offline/testing; skips OSK download)
#   --force                Bypass the gts9wifi tablet safety check
#   -h, --help             Show this help
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
ssh_target=""
dry_run=0
target_root="/"
force=0
install_osk=1
with_typing_booster=0

usage() {
	sed -n '2,49p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
	case "$1" in
		--ssh) ssh_target=${2:?missing USER@HOST for --ssh}; shift 2 ;;
		--no-osk) install_osk=0; shift ;;
		--with-typing-booster) with_typing_booster=1; shift ;;
		--dry-run) dry_run=1; shift ;;
		--root) target_root=${2:?missing DIR for --root}; shift 2 ;;
		--force) force=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
	esac
done

# Format: mode|repo-relative-source|target-absolute-path
FILES=(
	"0755|device/usr/bin/gts9wifi-doctor|/usr/bin/gts9wifi-doctor"
	"0644|device/etc/apt/preferences.d/gts9wifi-sensors|/etc/apt/preferences.d/gts9wifi-sensors"
	"0644|device/etc/apt/apt.conf.d/20auto-upgrades|/etc/apt/apt.conf.d/20auto-upgrades"
	"0644|device/etc/chromium.d/90-gts9wifi|/etc/chromium.d/90-gts9wifi"
	"0644|device/etc/default/apport|/etc/default/apport"
	"0644|device/etc/sysctl.d/90-gts9wifi-zram.conf|/etc/sysctl.d/90-gts9wifi-zram.conf"
	"0644|device/etc/tmpfiles.d/90-gts9wifi-thp.conf|/etc/tmpfiles.d/90-gts9wifi-thp.conf"
	"0644|device/etc/UPower/UPower.conf.d/90-gts9wifi-critical-battery.conf|/etc/UPower/UPower.conf.d/90-gts9wifi-critical-battery.conf"
	"0644|device/etc/environment.d/61-gts9wifi-gsk.conf|/etc/environment.d/61-gts9wifi-gsk.conf"
	"0644|device/etc/environment.d/62-gts9wifi-wayland.conf|/etc/environment.d/62-gts9wifi-wayland.conf"
	"0440|device/etc/sudoers.d/gts9wifi-recovery|/etc/sudoers.d/gts9wifi-recovery"
	"0644|device/etc/skel/.config/gtk-3.0/gtk.css|/etc/skel/.config/gtk-3.0/gtk.css"
	"0644|device/etc/skel/.config/gtk-4.0/gtk.css|/etc/skel/.config/gtk-4.0/gtk.css"
	"0755|device/usr/libexec/gts9wifi-power-profile|/usr/libexec/gts9wifi-power-profile"
	"0755|device/usr/libexec/gts9wifi-power-key|/usr/libexec/gts9wifi-power-key"
	"0755|device/usr/libexec/gts9wifi-haptic|/usr/libexec/gts9wifi-haptic"
	"0755|device/usr/libexec/gts9wifi-thermal-charge|/usr/libexec/gts9wifi-thermal-charge"
	"0755|device/usr/libexec/gts9wifi-bt-autopause|/usr/libexec/gts9wifi-bt-autopause"
	"0755|device/usr/libexec/gts9wifi-usb-gadget|/usr/libexec/gts9wifi-usb-gadget"
	"0755|device/usr/lib/systemd/system-sleep/90-gts9wifi-sync|/usr/lib/systemd/system-sleep/90-gts9wifi-sync"
	"0644|device/usr/lib/systemd/system/gts9wifi-thermal-charge.service|/usr/lib/systemd/system/gts9wifi-thermal-charge.service"
	"0644|device/usr/lib/systemd/user/gts9wifi-bt-autopause.service|/usr/lib/systemd/user/gts9wifi-bt-autopause.service"
	"0644|device/usr/lib/systemd/user/localsearch-3.service.d/10-gts9wifi-idle.conf|/usr/lib/systemd/user/localsearch-3.service.d/10-gts9wifi-idle.conf"
	"0644|device/usr/lib/systemd/user/org.gnome.Shell@.service.d/10-gts9wifi-120hz.conf|/usr/lib/systemd/user/org.gnome.Shell@.service.d/10-gts9wifi-120hz.conf"
	"0644|device/usr/lib/udev/rules.d/71-gts9wifi-mmc-readahead.rules|/usr/lib/udev/rules.d/71-gts9wifi-mmc-readahead.rules"
	"0644|device/usr/lib/udev/rules.d/72-gts9wifi-power-key.rules|/usr/lib/udev/rules.d/72-gts9wifi-power-key.rules"
	"0644|device/usr/lib/udev/rules.d/90-gts9wifi-hide-android.rules|/usr/lib/udev/rules.d/90-gts9wifi-hide-android.rules"
	"0644|device/etc/firefox/policies/policies.json|/etc/firefox/policies/policies.json"
	"0644|device/etc/systemd/journald.conf.d/20-gts9wifi-sdcard.conf|/etc/systemd/journald.conf.d/20-gts9wifi-sdcard.conf"
	"0644|device/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/extension.js|/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/extension.js"
	"0644|device/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/prefs.js|/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/prefs.js"
	"0644|device/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/haptic.js|/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/haptic.js"
	"0644|device/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/tabletPolish.js|/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/tabletPolish.js"
	"0644|device/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/oskFocus.js|/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/oskFocus.js"
	"0644|device/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/touchRightClick.js|/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/touchRightClick.js"
	"0644|device/usr/share/gnome-shell/extensions/gts9wifi-fingerprint-overlay@tabs9linux/extension.js|/usr/share/gnome-shell/extensions/gts9wifi-fingerprint-overlay@tabs9linux/extension.js"
	"0644|device/usr/share/glib-2.0/schemas/org.gnome.shell.extensions.gts9wifi.gschema.xml|/usr/share/glib-2.0/schemas/org.gnome.shell.extensions.gts9wifi.gschema.xml"
	"0644|device/usr/share/glib-2.0/schemas/98-gts9wifi-device.gschema.override|/usr/share/glib-2.0/schemas/98-gts9wifi-device.gschema.override"
	"0644|dualboot/99-gts9wifi-android.gschema.override|/usr/share/glib-2.0/schemas/99-gts9wifi-android.gschema.override"
	"0755|dualboot/ubuntu-to-android|/usr/local/sbin/ubuntu-to-android"
	"0755|scripts/install-tabula-osk.sh|/usr/local/bin/gts9wifi-install-tabula-osk"
	"0755|scripts/install-tablet-extras.sh|/usr/local/bin/gts9wifi-install-tablet-extras"
)

# Updated only when already present on the target (e.g. GalaxyDeck installs).
OPTIONAL_EXISTING_FILES=(
	"0755|packaging/steam/gts9wifi-steam|/usr/libexec/gts9wifi-steam"
)

# Obsolete files superseded by Ubuntu 26.04 / GNOME 50 equivalents.
OBSOLETE_FILES=(
	"/usr/lib/systemd/user/org.gnome.Shell@wayland.service.d/10-gts9wifi-120hz.conf"
)

for entry in "${FILES[@]}" "${OPTIONAL_EXISTING_FILES[@]}"; do
	IFS='|' read -r _ src _ <<< "$entry"
	[ -f "$repo_dir/$src" ] || { echo "missing source file in repo: $src" >&2; exit 1; }
done

# Remote SSH mode: upload a tiny tarball via scp, then run remotely with a real TTY for sudo.
if [ -n "$ssh_target" ]; then
	rel_paths=("scripts/apply-device-updates.sh")
	for entry in "${FILES[@]}" "${OPTIONAL_EXISTING_FILES[@]}"; do
		IFS='|' read -r _ src _ <<< "$entry"
		rel_paths+=("$src")
	done
	remote_flags=""
	[ "$dry_run" -eq 1 ] && remote_flags+=" --dry-run"
	[ "$force" -eq 1 ] && remote_flags+=" --force"
	[ "$install_osk" -eq 0 ] && remote_flags+=" --no-osk"
	[ "$with_typing_booster" -eq 1 ] && remote_flags+=" --with-typing-booster"
	local_tar=$(mktemp /tmp/gts9wifi-updates.XXXXXX.tar.gz)
	trap 'rm -f "$local_tar"' EXIT
	tar -C "$repo_dir" -czf "$local_tar" "${rel_paths[@]}"
	remote_tar="/tmp/gts9wifi-updates.$$.tar.gz"
	echo "== Uploading updates to $ssh_target"
	scp -q "$local_tar" "$ssh_target:$remote_tar"
	ssh -t "$ssh_target" "set -euo pipefail; tmp=\$(mktemp -d /tmp/gts9wifi-update.XXXXXX); trap 'rm -rf \"\$tmp\" \"$remote_tar\"' EXIT; tar -xzf \"$remote_tar\" -C \"\$tmp\"; sudo bash \"\$tmp/scripts/apply-device-updates.sh\"$remote_flags"
	exit 0
fi

# Strip trailing slash unless target_root is "/".
target_root=${target_root%/}
[ -n "$target_root" ] || target_root="/"

dest_path() {
	if [ "$target_root" = "/" ]; then
		printf '%s' "$1"
	else
		printf '%s%s' "$target_root" "$1"
	fi
}

# Safety guard: avoid accidentally installing tablet configs onto a PC.
if [ "$force" -eq 0 ] && [ "$target_root" = "/" ]; then
	if [ ! -e /usr/libexec/gts9wifi-device-control ] && [ ! -e /etc/apt/preferences.d/gts9wifi-cameras ]; then
		echo "Refusing to apply: this host does not look like a gts9wifi Ubuntu installation." >&2
		echo "Use --ssh ubuntu@172.16.42.1 from your PC, or pass --force if intentional." >&2
		exit 1
	fi
fi

if [ "$dry_run" -eq 0 ] && [ "$target_root" = "/" ] && [ "$(id -u)" -ne 0 ]; then
	echo "Run as root (sudo bash $0) or use --dry-run." >&2
	exit 1
fi

ts=$(date +%Y%m%d-%H%M%S)
backup_dir=$(dest_path "/var/backups/gts9wifi-device-updates-$ts")

backup_existing() {
	local rel=$1
	local full
	full=$(dest_path "$rel")
	if [ -e "$full" ]; then
		mkdir -p "$backup_dir$(dirname "$rel")"
		cp -a "$full" "$backup_dir$rel"
	fi
}

echo "== gts9wifi Ubuntu 26.04 live device updates (root=$target_root${dry_run:+, dry-run})"
for entry in "${FILES[@]}"; do
	IFS='|' read -r mode src dst <<< "$entry"
	full_dst=$(dest_path "$dst")
	if [ "$dry_run" -eq 1 ]; then
		if [ -e "$full_dst" ]; then
			echo "  [dry-run] backup & update ($mode): $full_dst"
		else
			echo "  [dry-run] install ($mode):         $full_dst"
		fi
		continue
	fi
	backup_existing "$dst"
	install -D -m "$mode" "$repo_dir/$src" "$full_dst"
	echo "  installed ($mode): $full_dst"
done

for entry in "${OPTIONAL_EXISTING_FILES[@]}"; do
	IFS='|' read -r mode src dst <<< "$entry"
	full_dst=$(dest_path "$dst")
	[ -e "$full_dst" ] || continue
	if [ "$dry_run" -eq 1 ]; then
		echo "  [dry-run] backup & update ($mode): $full_dst"
		continue
	fi
	backup_existing "$dst"
	install -D -m "$mode" "$repo_dir/$src" "$full_dst"
	echo "  updated ($mode):   $full_dst"
done

for obs in "${OBSOLETE_FILES[@]}"; do
	full_obs=$(dest_path "$obs")
	[ -e "$full_obs" ] || continue
	if [ "$dry_run" -eq 1 ]; then
		echo "  [dry-run] backup & remove obsolete: $full_obs"
		continue
	fi
	backup_existing "$obs"
	rm -f "$full_obs"
	rmdir "$(dirname "$full_obs")" 2>/dev/null || true
	echo "  removed obsolete:  $full_obs"
done

# Upgrade /etc/fstab GTS9W_ROOT mount options to noatime,lazytime (without commit=60 for crash safety).
fstab=$(dest_path "/etc/fstab")
if [ -f "$fstab" ] && grep -q '^LABEL=GTS9W_ROOT[[:space:]]' "$fstab"; then
	if ! grep -E '^LABEL=GTS9W_ROOT[[:space:]]' "$fstab" | grep -q 'lazytime' || \
	   grep -E '^LABEL=GTS9W_ROOT[[:space:]]' "$fstab" | grep -q 'commit=60'; then
		if [ "$dry_run" -eq 1 ]; then
			echo "  [dry-run] backup & update fstab:    $fstab (ensure lazytime, default commit)"
		else
			backup_existing "/etc/fstab"
			python3 - "$fstab" <<'PY'
import sys
path = sys.argv[1]
lines = open(path, encoding='utf-8').read().splitlines(keepends=True)
out = []
for line in lines:
    if line.startswith('LABEL=GTS9W_ROOT') and not line.lstrip().startswith('#'):
        parts = line.split()
        if len(parts) >= 4 and parts[1] == '/':
            opts = [o for o in parts[3].split(',') if o and o != 'commit=60']
            for extra in ('noatime', 'lazytime'):
                if extra not in opts:
                    opts.append(extra)
            parts[3] = ','.join(opts)
            line = '\t'.join(parts) + '\n'
    out.append(line)
open(path, 'w', encoding='utf-8').writelines(out)
PY
			echo "  updated fstab:     $fstab (set noatime,lazytime)"
		fi
	fi
fi

if [ "$dry_run" -eq 1 ]; then
	echo "== Dry run complete (no files changed)"
	exit 0
fi

# Enable new systemd units via wants symlinks so offline --root installs
# (such as scripts/write-ubuntu-drive.sh) boot with both services active.
mkdir -p "$(dest_path "/etc/systemd/system/multi-user.target.wants")"
ln -sfn /usr/lib/systemd/system/gts9wifi-thermal-charge.service \
	"$(dest_path "/etc/systemd/system/multi-user.target.wants/gts9wifi-thermal-charge.service")"
mkdir -p "$(dest_path "/etc/systemd/user/graphical-session.target.wants")"
ln -sfn /usr/lib/systemd/user/gts9wifi-bt-autopause.service \
	"$(dest_path "/etc/systemd/user/graphical-session.target.wants/gts9wifi-bt-autopause.service")"

if [ -d "$backup_dir" ]; then
	echo "== Previous files backed up under: $backup_dir"
fi

if [ "$target_root" = "/" ]; then
	if command -v glib-compile-schemas >/dev/null 2>&1; then
		glib-compile-schemas /usr/share/glib-2.0/schemas/
		echo "== Recompiled GLib schemas"
	fi
	if command -v udevadm >/dev/null 2>&1; then
		udevadm control --reload-rules 2>/dev/null || true
		udevadm trigger --subsystem-match=block --action=change 2>/dev/null || true
		udevadm trigger --subsystem-match=input --action=change 2>/dev/null || true
		echo "== Reloaded udev block & input rules (bfq, USB safety, haptics, VolDown)"
	fi
	mount -o remount,noatime,lazytime / 2>/dev/null || true
	if command -v sysctl >/dev/null 2>&1 && [ -f /etc/sysctl.d/90-gts9wifi-zram.conf ]; then
		sysctl -q -p /etc/sysctl.d/90-gts9wifi-zram.conf 2>/dev/null || true
		echo "== Applied zram & memory watermark sysctls"
	fi
	if command -v systemd-tmpfiles >/dev/null 2>&1 && [ -f /etc/tmpfiles.d/90-gts9wifi-thp.conf ]; then
		systemd-tmpfiles --create /etc/tmpfiles.d/90-gts9wifi-thp.conf 2>/dev/null || true
		echo "== Applied Transparent Huge Pages madvise policy"
	fi
	if command -v systemctl >/dev/null 2>&1; then
		systemctl daemon-reload 2>/dev/null || true
		if systemctl is-active --quiet gts9wifi-power-profile.service 2>/dev/null; then
			systemctl restart gts9wifi-power-profile.service
			echo "== Restarted gts9wifi-power-profile.service"
		fi
		systemctl enable gts9wifi-thermal-charge.service >/dev/null 2>&1 || true
		systemctl restart gts9wifi-thermal-charge.service >/dev/null 2>&1 || true
		systemctl --global enable gts9wifi-bt-autopause.service >/dev/null 2>&1 || true
		systemctl restart systemd-journald.service 2>/dev/null || true
		systemctl restart upower.service 2>/dev/null || true
		systemctl enable --now fstrim.timer >/dev/null 2>&1 || true
		systemctl disable --now fwupd-refresh.timer >/dev/null 2>&1 || true
	fi
	root_src=$(findmnt -no SOURCE / 2>/dev/null || true)
	root_pk=$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -1 || true)
	if [ -n "$root_pk" ] && readlink -f "/sys/block/$root_pk" 2>/dev/null | grep -q '/usb'; then
		/usr/libexec/gts9wifi-usb-gadget || true
	fi
	desk_user=${SUDO_USER:-ubuntu}
	if [ "$desk_user" = root ] || ! id "$desk_user" >/dev/null 2>&1; then
		desk_user=$(awk -F: '$3 >= 1000 && $3 < 65534 { print $1; exit }' /etc/passwd || true)
	fi
	if [ -n "$desk_user" ] && id "$desk_user" >/dev/null 2>&1; then
		desk_uid=$(id -u "$desk_user")
		desk_home=$(getent passwd "$desk_user" | cut -d: -f6)
		if [ -n "$desk_home" ] && [ -d "$desk_home" ]; then
			for gtk_dir in gtk-3.0 gtk-4.0; do
				if [ ! -e "$desk_home/.config/$gtk_dir/gtk.css" ] && [ -f "/etc/skel/.config/$gtk_dir/gtk.css" ]; then
					install -d -o "$desk_user" -g "$desk_user" -m 0755 "$desk_home/.config/$gtk_dir"
					install -o "$desk_user" -g "$desk_user" -m 0644 "/etc/skel/.config/$gtk_dir/gtk.css" "$desk_home/.config/$gtk_dir/gtk.css"
					echo "  seeded touch CSS:  $desk_home/.config/$gtk_dir/gtk.css"
				fi
			done
			gtk3_css="$desk_home/.config/gtk-3.0/gtk.css"
			if [ -f "$gtk3_css" ] && ! grep -q 'decoration' "$gtk3_css"; then
				cat >> "$gtk3_css" <<'EOF'

/* Replace Cairo CPU-blurred CSD drop shadows with a crisp 1px border so GTK3
   window resizing stays responsive at 2560x1600 / 120 Hz. Leave margin alone
   so touch/mouse edge resize handles stay easy to grab. */
decoration,
decoration:backdrop {
    box-shadow: 0 0 0 1px rgba(128, 128, 128, 0.32);
}
EOF
				chown "$desk_user:$desk_user" "$gtk3_css"
				echo "  updated GTK3 CSS:  $gtk3_css (disabled CPU drop shadows)"
			fi
		fi
		if command -v systemctl >/dev/null 2>&1 && [ -S "/run/user/$desk_uid/bus" ]; then
			sudo -u "$desk_user" \
				XDG_RUNTIME_DIR="/run/user/$desk_uid" \
				DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$desk_uid/bus" \
				systemctl --user daemon-reload >/dev/null 2>&1 || true
			sudo -u "$desk_user" \
				XDG_RUNTIME_DIR="/run/user/$desk_uid" \
				DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$desk_uid/bus" \
				systemctl --user restart gts9wifi-bt-autopause.service >/dev/null 2>&1 || true
			sudo -u "$desk_user" \
				XDG_RUNTIME_DIR="/run/user/$desk_uid" \
				DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$desk_uid/bus" \
				systemctl --user try-restart gts9wifi-power-key.service >/dev/null 2>&1 || true
			sudo -u "$desk_user" \
				XDG_RUNTIME_DIR="/run/user/$desk_uid" \
				DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$desk_uid/bus" \
				systemctl --user try-restart localsearch-3.service >/dev/null 2>&1 || true
		fi
		if [ "$install_osk" -eq 1 ]; then
			if [ "$with_typing_booster" -eq 1 ] && ! dpkg -s ibus-typing-booster >/dev/null 2>&1; then
				echo "== Installing ibus-typing-booster"
				apt-get update -qq && apt-get install -y ibus-typing-booster || \
					echo "  ! Could not install ibus-typing-booster (offline?)"
			fi
			osk_args=(--skip-apt)
			[ "$with_typing_booster" -eq 1 ] && osk_args+=(--with-typing-booster)
			echo "== Installing Tabula OSK for user '$desk_user'"
			if [ -S "/run/user/$desk_uid/bus" ]; then
				sudo -u "$desk_user" \
					XDG_RUNTIME_DIR="/run/user/$desk_uid" \
					DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$desk_uid/bus" \
					bash /usr/local/bin/gts9wifi-install-tabula-osk "${osk_args[@]}" || \
					echo "  ! Tabula OSK install skipped (offline or download failed). Run 'gts9wifi-install-tabula-osk' once online."
			elif command -v dbus-run-session >/dev/null 2>&1; then
				sudo -u "$desk_user" dbus-run-session -- \
					bash /usr/local/bin/gts9wifi-install-tabula-osk "${osk_args[@]}" || \
					echo "  ! Tabula OSK install skipped (offline or download failed). Run 'gts9wifi-install-tabula-osk' once online."
			else
				sudo -u "$desk_user" \
					bash /usr/local/bin/gts9wifi-install-tabula-osk "${osk_args[@]}" || \
					echo "  ! Tabula OSK install skipped (offline or download failed). Run 'gts9wifi-install-tabula-osk' once online."
			fi
		fi
	fi
	echo ""
	echo "Done! Log out and back in (or reboot) for 120 Hz GNOME Shell pacing, Tab9 Extras tablet pack, OLED defaults, and Tabula OSK."
	echo "Run 'gts9wifi-doctor --report' to verify all hardware subsystems."
fi
