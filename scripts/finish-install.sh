#!/usr/bin/env bash
# Finish a recovery install when GTS9W_BOOT + GTS9W_ROOT (p2 + p3) on the
# microSD card have already been written and SHA-256 verified (e.g., when
# OrangeFox auto-mounted p1 rw at /external_sd right after unzstd, breaking
# only the whole-disk read-back check).
#
# Runs installer/install.sh with GTS9W_SKIP_SD_WRITE=1 via adb shell:
#   - backs up the tablet's Android boot images -> android-restore.zip
#   - builds ubuntu-boot.zip and writes both switch zips to GTS9W_BACK
#   - writes and SHA-256 verifies the four Ubuntu boot images
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
zip=${1:-}
if [ -z "$zip" ]; then
	shopt -s nullglob
	zips=(ubuntu-gts9wifi-*-installer.zip)
	shopt -u nullglob
	if [ "${#zips[@]}" -ne 1 ]; then
		echo "usage: $0 PATH/TO/ubuntu-gts9wifi-*-installer.zip" >&2
		exit 2
	fi
	zip=${zips[0]}
fi
[ -f "$zip" ] || { echo "missing zip: $zip" >&2; exit 2; }

state=$(adb get-state 2>/dev/null || true)
if [ "$state" != "recovery" ]; then
	echo "adb device must be in recovery mode (got: '${state:-none}')" >&2
	exit 1
fi

local_zip_sz=$(stat -c %s "$zip")
remote_zip_sz=$(adb shell 'stat -c %s /tmp/u.zip 2>/dev/null || echo 0' | tr -d '\r\n')
if [ "$remote_zip_sz" != "$local_zip_sz" ]; then
	echo "== pushing $(basename "$zip") -> /tmp/u.zip"
	adb push "$zip" /tmp/u.zip
else
	echo "== reusing /tmp/u.zip already on tablet ($remote_zip_sz bytes)"
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
unzip -p "$zip" META-INF/com/google/android/update-binary > "$tmp/ub"
local_ub_sz=$(stat -c %s "$tmp/ub")
remote_ub_sz=$(adb shell 'stat -c %s /tmp/ub 2>/dev/null || echo 0' | tr -d '\r\n')
if [ "$remote_ub_sz" != "$local_ub_sz" ]; then
	echo "== pushing update-binary -> /tmp/ub"
	adb push "$tmp/ub" /tmp/ub
fi

echo "== pushing installer/install.sh -> /tmp/gts9w-finish.sh"
adb push "$repo/installer/install.sh" /tmp/gts9w-finish.sh

echo "== running finish steps on tablet (press Volume Up when prompted)"
adb shell '
	set -u
	W=/tmp/gts9w-loader
	rm -rf "$W"
	mkdir -p "$W"
	total=$(stat -c %s /tmp/ub)
	off=$(tail -c 16 /tmp/ub | sed "s/^0*//")
	off=${off:-0}
	tail -c +$((off + 1)) /tmp/ub | head -c $((total - 16 - off)) > "$W/gts9w-tool"
	chmod 0755 "$W/gts9w-tool"
	"$W/gts9w-tool" >/dev/null 2>&1
	[ $? = 2 ] || { echo "ERROR: gts9w-tool failed to execute" >&2; exit 1; }
	SH=/sbin/sh
	[ -x "$SH" ] || SH=sh
	{ GTS9W_SKIP_SD_WRITE=1 GTS9W_TOOL="$W/gts9w-tool" GTS9W_LOADER=/tmp/ub \
		"$SH" /tmp/gts9w-finish.sh 3 3 /tmp/u.zip 3>&1; echo $? > "$W/rc"; } | cat
	rc=$(cat "$W/rc" 2>/dev/null || echo 1)
	rm -rf "$W" /tmp/gts9w-finish.sh
	exit "$rc"
'
