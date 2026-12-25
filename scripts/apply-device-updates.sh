#!/bin/bash
# SPDX-License-Identifier: MIT
# Apply post-build Ubuntu 26.04 device fixes directly onto a running Galaxy
# Tab S9 Wi-Fi (SM-X710) without rebuilding the 2 GB installer zip.
#
# Updates installed:
#   - /usr/bin/gts9wifi-doctor (first-boot health checker & sanitized report)
#   - /etc/apt/preferences.d/gts9wifi-sensors (pins hexagonrpcd + iio-sensor-proxy)
#   - /usr/libexec/gts9wifi-power-profile (org.freedesktop.UPower.PowerProfiles)
#   - GNOME 50/51-ready backend lookup in gnome-gts9wifi & fingerprint overlay
#   - /usr/share/glib-2.0/schemas/99-gts9wifi-android.gschema.override (dock apps)
#
# Usage:
#   # On the tablet:
#   sudo bash scripts/apply-device-updates.sh
#
#   # From your PC over USB (172.16.42.1) or Wi-Fi SSH:
#   bash scripts/apply-device-updates.sh --ssh ubuntu@172.16.42.1
#
# Options:
#   --ssh USER@HOST   Stream files over SSH and apply remotely with sudo
#   --dry-run         Show what would be backed up and installed without writing
#   --root DIR        Install into an alternate rootfs directory (for testing)
#   --force           Bypass the gts9wifi tablet safety check
#   -h, --help        Show this help
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
ssh_target=""
dry_run=0
target_root="/"
force=0

usage() {
	sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
	case "$1" in
		--ssh) ssh_target=${2:?missing USER@HOST for --ssh}; shift 2 ;;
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
	"0755|device/usr/libexec/gts9wifi-power-profile|/usr/libexec/gts9wifi-power-profile"
	"0644|device/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/oskFocus.js|/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/oskFocus.js"
	"0644|device/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/touchRightClick.js|/usr/share/gnome-shell/extensions/gnome-gts9wifi@tabs9linux/touchRightClick.js"
	"0644|device/usr/share/gnome-shell/extensions/gts9wifi-fingerprint-overlay@tabs9linux/extension.js|/usr/share/gnome-shell/extensions/gts9wifi-fingerprint-overlay@tabs9linux/extension.js"
	"0644|dualboot/99-gts9wifi-android.gschema.override|/usr/share/glib-2.0/schemas/99-gts9wifi-android.gschema.override"
)

for entry in "${FILES[@]}"; do
	IFS='|' read -r _ src _ <<< "$entry"
	[ -f "$repo_dir/$src" ] || { echo "missing source file in repo: $src" >&2; exit 1; }
done

# Remote SSH mode: stream a tiny tarball with this script + the 7 payload files.
if [ -n "$ssh_target" ]; then
	rel_paths=("scripts/apply-device-updates.sh")
	for entry in "${FILES[@]}"; do
		IFS='|' read -r _ src _ <<< "$entry"
		rel_paths+=("$src")
	done
	remote_flags=""
	[ "$dry_run" -eq 1 ] && remote_flags+=" --dry-run"
	[ "$force" -eq 1 ] && remote_flags+=" --force"
	echo "== Streaming updates to $ssh_target"
	tar -C "$repo_dir" -czf - "${rel_paths[@]}" | \
		ssh -t "$ssh_target" "set -euo pipefail; tmp=\$(mktemp -d /tmp/gts9wifi-update.XXXXXX); trap 'rm -rf \"\$tmp\"' EXIT; tar -xzf - -C \"\$tmp\"; sudo bash \"\$tmp/scripts/apply-device-updates.sh\"$remote_flags"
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
	if [ -e "$full_dst" ]; then
		mkdir -p "$backup_dir$(dirname "$dst")"
		cp -a "$full_dst" "$backup_dir$dst"
	fi
	install -D -m "$mode" "$repo_dir/$src" "$full_dst"
	echo "  installed ($mode): $full_dst"
done

if [ "$dry_run" -eq 1 ]; then
	echo "== Dry run complete (no files changed)"
	exit 0
fi

if [ -d "$backup_dir" ]; then
	echo "== Previous files backed up under: $backup_dir"
fi

if [ "$target_root" = "/" ]; then
	if command -v glib-compile-schemas >/dev/null 2>&1; then
		glib-compile-schemas /usr/share/glib-2.0/schemas/
		echo "== Recompiled GLib schemas"
	fi
	if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet gts9wifi-power-profile.service 2>/dev/null; then
		systemctl restart gts9wifi-power-profile.service
		echo "== Restarted gts9wifi-power-profile.service"
	fi
	echo ""
	echo "Done! Log out and back in (or reboot) for GNOME Shell extension changes."
	echo "Run 'gts9wifi-doctor --report' to verify all hardware subsystems."
fi
