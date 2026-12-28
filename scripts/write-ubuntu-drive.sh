#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Flash an Ubuntu 26.04 gts9wifi image onto a USB drive or microSD card from a
# Linux PC, apply the latest repo device updates directly to GTS9W_ROOT, and
# populate GTS9W_BACK with:
#   - ubuntu-boot.zip (using this repo's USB-aware installer/restore.sh)
#   - gts9wifi-switch-module.zip (lightweight Magisk/KSU/APatch module with
#     USB + microSD support, so switching works on a single-USB-C-port tablet
#     without re-flashing the 2 GB installer zip)
#   - fingerprint/ calibration (when --fingerprint DIR is passed)
#
# Usage:
#   sudo bash scripts/write-ubuntu-drive.sh [OPTIONS] SOURCE_ZIP_OR_IMG /dev/sdX
#
# Options:
#   --fingerprint DIR   Copy calib.dat, egoptbds.dat (and SHA256SUMS) to GTS9W_BACK/fingerprint/
#   --no-updates        Do not run scripts/apply-device-updates.sh against GTS9W_ROOT
#   --no-verify         Skip SHA-256 read-back verification after writing
#   --yes               Skip interactive confirmation prompt
#   --force-disk        Allow writing even if lsblk does not mark the disk removable
#   --dry-run           Validate inputs and print planned actions without writing
#   -h, --help          Show this help
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
fp_dir=""
apply_updates=1
verify=1
yes=0
force_disk=0
dry_run=0
pos=()

usage() {
	sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
	case "$1" in
		--fingerprint) fp_dir=${2:?missing DIR for --fingerprint}; shift 2 ;;
		--no-updates) apply_updates=0; shift ;;
		--no-verify) verify=0; shift ;;
		--yes) yes=1; shift ;;
		--force-disk) force_disk=1; shift ;;
		--dry-run) dry_run=1; shift ;;
		-h|--help) usage; exit 0 ;;
		-*) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
		*) pos+=("$1"); shift ;;
	esac
done

if [ "${#pos[@]}" -ne 2 ]; then
	usage >&2
	exit 2
fi

src=${pos[0]}
dev=${pos[1]}

[ -f "$src" ] || { echo "missing source file: $src" >&2; exit 1; }
if [ -n "$fp_dir" ]; then
	for f in calib.dat egoptbds.dat; do
		[ -f "$fp_dir/$f" ] || { echo "missing $fp_dir/$f" >&2; exit 1; }
	done
fi

case "$src" in
	*.zip) src_kind=zip ;;
	*.zst) src_kind=zst ;;
	*.img) src_kind=img ;;
	*) echo "unsupported source format (expected .zip, .img.zst, or .img): $src" >&2; exit 2 ;;
esac

if [ "$dry_run" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
	echo "Run as root (sudo bash $0 ...)." >&2
	exit 1
fi

[ -b "$dev" ] || { echo "not a block device: $dev" >&2; exit 1; }
for cmd in lsblk sha256sum python3; do
	command -v "$cmd" >/dev/null 2>&1 || { echo "missing required tool: $cmd" >&2; exit 1; }
done
if [ "$src_kind" = zip ] || [ "$src_kind" = zst ]; then
	command -v zstd >/dev/null 2>&1 || { echo "missing required tool: zstd" >&2; exit 1; }
fi
if [ "$src_kind" = zip ]; then
	command -v unzip >/dev/null 2>&1 || { echo "missing required tool: unzip" >&2; exit 1; }
fi
dev=$(readlink -f "$dev")
dtype=$(lsblk -dn -o TYPE "$dev" 2>/dev/null || true)
[ "$dtype" = disk ] || { echo "target must be a whole disk (not a partition), got TYPE=${dtype:-unknown}: $dev" >&2; exit 1; }

# Refuse to overwrite the host OS's root, boot, or home disks.
for mp in / /boot /boot/efi /home; do
	mdev=$(findmnt -no SOURCE "$mp" 2>/dev/null || true)
	mdev=${mdev%%[*}
	[ -b "$mdev" ] || continue
	mparent=$(lsblk -no PKNAME "$mdev" 2>/dev/null | head -1 || true)
	if [ -n "$mparent" ] && [ "/dev/$mparent" = "$dev" ]; then
		echo "REFUSING to write to $dev: it hosts host mountpoint $mp ($mdev)" >&2
		exit 1
	fi
done

rm_flag=$(lsblk -dn -o RM "$dev" 2>/dev/null | tr -d ' ' || echo 0)
tran=$(lsblk -dn -o TRAN "$dev" 2>/dev/null | tr -d ' ' || echo "")
model=$(lsblk -dn -o MODEL "$dev" 2>/dev/null | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || echo "unknown")
size_h=$(lsblk -dn -o SIZE "$dev" 2>/dev/null | tr -d ' ' || echo "?")
size_b=$(blockdev --getsize64 "$dev" 2>/dev/null || lsblk -bdn -o SIZE "$dev" 2>/dev/null || echo 0)

if [ "$force_disk" -eq 0 ]; then
	if [ "$rm_flag" != 1 ] && [ "$tran" != usb ] && [ "$tran" != mmc ]; then
		echo "REFUSING to write to non-removable disk $dev (RM=$rm_flag, TRAN=${tran:-none}, MODEL=$model)." >&2
		echo "Pass --force-disk only if you are 100% sure this is an external drive." >&2
		exit 1
	fi
fi

part_path() {
	case "$1" in
		*[0-9]) echo "${1}p${2}" ;;
		*)      echo "${1}${2}" ;;
	esac
}

tmp=$(mktemp -d /tmp/gts9w-write.XXXXXX)
mnt_root="$tmp/root"
mnt_back="$tmp/back"
cleanup() {
	mountpoint -q "$mnt_root" 2>/dev/null && umount "$mnt_root" || true
	mountpoint -q "$mnt_back" 2>/dev/null && umount "$mnt_back" || true
	rm -rf "$tmp"
}
trap cleanup EXIT

raw_size=""
raw_sha=""
version="custom"
if [ "$src_kind" = zip ]; then
	unzip -p "$src" gts9wifi/SHA256SUMS > "$tmp/SHA256SUMS" || {
		echo "source zip does not contain gts9wifi/SHA256SUMS" >&2; exit 1; }
	version=$(unzip -p "$src" gts9wifi/version.txt 2>/dev/null | head -1 || echo "custom")
	raw_size=$(awk '$1 == "raw_size" { print $2 }' "$tmp/SHA256SUMS")
	raw_sha=$(awk '$2 == "sd.img" { print $1 }' "$tmp/SHA256SUMS")
	if [ -n "$raw_size" ] && [ "$size_b" -gt 0 ] && [ "$size_b" -lt "$raw_size" ]; then
		echo "target $dev ($size_b bytes) is smaller than image ($raw_size bytes)" >&2
		exit 1
	fi
fi

echo "== Target drive: $dev ($size_h, tran=${tran:-unknown}, rm=$rm_flag, model=${model:-unknown})"
echo "== Source:       $(basename "$src") ($src_kind, $version)"
echo "== Post-write:   apply-device-updates=$([ "$apply_updates" -eq 1 ] && echo yes || echo no), verify=$([ "$verify" -eq 1 ] && echo yes || echo no), fingerprint=${fp_dir:-none}"

if [ "$dry_run" -eq 1 ]; then
	echo "== Dry run complete (no data written)."
	exit 0
fi

if [ "$yes" -eq 0 ]; then
	echo ""
	echo "WARNING: ALL DATA ON $dev ($size_h, $model) WILL BE ERASED!"
	printf "Type ERASE to continue: "
	read -r ans
	[ "$ans" = ERASE ] || { echo "Cancelled."; exit 1; }
fi

echo "== Unmounting any mounted partitions on $dev"
while read -r p mp; do
	[ -n "${mp:-}" ] || continue
	umount "$p" || { echo "failed to unmount $p ($mp)" >&2; exit 1; }
done < <(lsblk -nr -o PATH,MOUNTPOINT "$dev")

echo "== Writing Ubuntu image to $dev"
case "$src_kind" in
	zip) unzip -p "$src" gts9wifi/sd.img.zst | zstd -dc | dd of="$dev" bs=4M iflag=fullblock conv=fsync status=progress ;;
	zst) zstd -dc "$src" | dd of="$dev" bs=4M iflag=fullblock conv=fsync status=progress ;;
	img) dd if="$src" of="$dev" bs=4M iflag=fullblock conv=fsync status=progress ;;
esac
sync

if [ "$verify" -eq 1 ] && [ -n "$raw_size" ] && [ -n "$raw_sha" ]; then
	echo "== Verifying written image SHA-256 ($raw_size bytes)..."
	got_sha=$(head -c "$raw_size" "$dev" | sha256sum | cut -d' ' -f1)
	if [ "$got_sha" != "$raw_sha" ]; then
		echo "ERROR: read-back SHA-256 mismatch! got=$got_sha want=$raw_sha" >&2
		exit 1
	fi
	echo "   SHA-256 verified OK."
fi

echo "== Refreshing partition table"
partprobe "$dev" 2>/dev/null || blockdev --rereadpt "$dev" 2>/dev/null || true
udevadm settle --timeout=15 2>/dev/null || sleep 2

p1=$(part_path "$dev" 1)
p3=$(part_path "$dev" 3)
for _ in 1 2 3 4 5 6 7 8 9 10; do
	[ -b "$p1" ] && [ -b "$p3" ] && break
	sleep 0.5
done
[ -b "$p1" ] && [ -b "$p3" ] || { echo "partitions $p1 / $p3 did not appear" >&2; exit 1; }

if [ "$apply_updates" -eq 1 ]; then
	echo "== Applying latest repo device & USB-boot updates to GTS9W_ROOT ($p3)"
	mkdir -p "$mnt_root"
	mount "$p3" "$mnt_root"
	bash "$repo/scripts/apply-device-updates.sh" --root "$mnt_root"
	if command -v glib-compile-schemas >/dev/null 2>&1 && [ -d "$mnt_root/usr/share/glib-2.0/schemas" ]; then
		glib-compile-schemas "$mnt_root/usr/share/glib-2.0/schemas"
		echo "   Recompiled GLib schemas in rootfs."
	fi
	sync
	umount "$mnt_root"
fi

echo "== Populating GTS9W_BACK ($p1)"
mkdir -p "$mnt_back"
mount "$p1" "$mnt_back"

if [ -n "$fp_dir" ]; then
	mkdir -p "$mnt_back/fingerprint"
	cp "$fp_dir/calib.dat" "$fp_dir/egoptbds.dat" "$mnt_back/fingerprint/"
	(cd "$mnt_back/fingerprint" && sha256sum calib.dat egoptbds.dat > SHA256SUMS)
	echo "   Copied fingerprint calibration to GTS9W_BACK/fingerprint/"
fi

if [ "$src_kind" = zip ]; then
	echo "== Building USB-aware ubuntu-boot.zip and gts9wifi-switch-module.zip on GTS9W_BACK"
	mkdir -p "$tmp/uboot" "$tmp/mod"
	unzip -p "$src" META-INF/com/google/android/update-binary > "$tmp/update-binary"
	for name in boot init_boot vendor_boot dtbo; do
		unzip -p "$src" "gts9wifi/$name.img.zst" | zstd -dc > "$tmp/uboot/$name.img"
		want=$(awk -v f="$name.img" '$2 == f { print $1 }' "$tmp/SHA256SUMS")
		got=$(sha256sum "$tmp/uboot/$name.img" | cut -d' ' -f1)
		[ "$got" = "$want" ] || { echo "boot image SHA-256 mismatch: $name.img" >&2; exit 1; }
	done
	grep -E ' (boot|init_boot|vendor_boot|dtbo)\.img$' "$tmp/SHA256SUMS" > "$tmp/uboot/SHA256SUMS"
	{
		echo "Ubuntu boot images, gts9wifi port $version."
		echo "They boot the Ubuntu microSD / USB drive this zip was made with (root=LABEL=GTS9W_ROOT)."
	} > "$tmp/uboot/info.txt"

	# Build ubuntu-boot.zip with stored entries (required by gts9w-tool).
	python3 - "$mnt_back/ubuntu-boot.zip" "$tmp/update-binary" "$repo/installer/restore.sh" "$tmp/uboot" <<'PY'
import pathlib, sys, zipfile

out_zip = pathlib.Path(sys.argv[1])
ub = pathlib.Path(sys.argv[2])
restore_sh = pathlib.Path(sys.argv[3])
uboot = pathlib.Path(sys.argv[4])

with zipfile.ZipFile(out_zip, 'w', compression=zipfile.ZIP_STORED) as z:
    z.write(ub, 'META-INF/com/google/android/update-binary')
    z.writestr('META-INF/com/google/android/updater-script',
               '# gts9wifi ubuntu boot set: see ubuntu/restore.sh (run by update-binary)\n')
    z.write(restore_sh, 'ubuntu/restore.sh')
    for name in ('boot.img', 'init_boot.img', 'vendor_boot.img', 'dtbo.img', 'SHA256SUMS', 'info.txt'):
        z.write(uboot / name, f'ubuntu/{name}')
PY
	echo "   Wrote GTS9W_BACK/ubuntu-boot.zip"

	# Build lightweight Magisk/KSU/APatch switch module zip (no 2 GB image)
	# so the user can install/update the USB-aware switcher directly from the
	# drive on Android without touching the drive's Ubuntu partitions.
	ver_short=$(printf '%s' "$version" | awk '{print $1}')
	ver_code=$(git -C "$repo" rev-list --count HEAD 2>/dev/null || echo 1)
	sed -e "s|@VERSION@|$ver_short|" -e "s|@VERSIONCODE@|$ver_code|" \
		"$repo/installer/magisk/module.prop.in" > "$tmp/mod/module.prop"
	printf '%s\n' "$version" > "$tmp/mod/version.txt"
	cat > "$tmp/mod/customize.sh" <<'CUST'
# Lightweight Magisk / KernelSU / APatch installer for the gts9wifi Ubuntu
# switch module (microSD + USB drive).  Installs only the switcher and
# refreshes android-restore.zip + fingerprint calibration on GTS9W_BACK.
SKIPUNZIP=1
gts9w_w=$TMPDIR/gts9w-switch
rm -rf $gts9w_w
mkdir -p $gts9w_w $MODPATH/bin
unzip -o "$ZIPFILE" module.prop META-INF/com/google/android/update-binary \
	gts9wifi/restore.sh gts9wifi/version.txt 'module/*' -d $gts9w_w >&2 ||
	abort "! Could not unpack switch module"
gts9w_ub=$gts9w_w/META-INF/com/google/android/update-binary
gts9w_total=$(stat -c %s $gts9w_ub)
gts9w_off=$(tail -c 16 $gts9w_ub | sed 's/^0*//')
tail -c +$((${gts9w_off:-0} + 1)) $gts9w_ub | head -c $((gts9w_total - 16 - ${gts9w_off:-0})) > $MODPATH/bin/gts9w-tool
chmod 0755 $MODPATH/bin/gts9w-tool
$MODPATH/bin/gts9w-tool >/dev/null 2>&1
[ $? = 2 ] || abort "! gts9w-tool does not run here"
cp $gts9w_ub $MODPATH/update-binary
cp $gts9w_w/gts9wifi/restore.sh $gts9w_w/gts9wifi/version.txt $gts9w_w/module.prop $MODPATH/
cp -r $gts9w_w/module/. $MODPATH/
rm -rf $gts9w_w
set_perm_recursive $MODPATH 0 0 0755 0644
for gts9w_f in bin/gts9w-tool gts9w.sh to-ubuntu.sh service.sh action.sh; do
	set_perm $MODPATH/$gts9w_f 0 0 0755
done
ui_print "- Refreshing Android backup and fingerprint calibration on GTS9W_BACK..."
sh $MODPATH/gts9w.sh backup || ui_print "! Backup skipped (plug in your Ubuntu microSD/USB drive and run again)"
sh $MODPATH/gts9w.sh fingerprint || true
ui_print "- Module installed: Ubuntu switch (microSD / USB)."
ui_print "- Reboot once, then press RUN in Magisk (or WebUI) to boot Ubuntu."
CUST

	python3 - "$mnt_back/gts9wifi-switch-module.zip" "$tmp/update-binary" "$tmp/mod" "$repo" <<'PY'
import pathlib, sys, zipfile

out_zip = pathlib.Path(sys.argv[1])
ub = pathlib.Path(sys.argv[2])
mod_tmp = pathlib.Path(sys.argv[3])
repo = pathlib.Path(sys.argv[4])
mod_src = repo / 'installer' / 'magisk' / 'module'

with zipfile.ZipFile(out_zip, 'w', compression=zipfile.ZIP_STORED) as z:
    z.write(ub, 'META-INF/com/google/android/update-binary')
    z.writestr('META-INF/com/google/android/updater-script', '#MAGISK\n')
    z.write(mod_tmp / 'module.prop', 'module.prop')
    z.write(mod_tmp / 'customize.sh', 'customize.sh')
    z.write(repo / 'installer' / 'restore.sh', 'gts9wifi/restore.sh')
    z.write(mod_tmp / 'version.txt', 'gts9wifi/version.txt')
    for rel in ('gts9w.sh', 'service.sh', 'action.sh', 'webroot/index.html'):
        z.write(mod_src / rel, f'module/{rel}')
    z.write(repo / 'dualboot' / 'to-ubuntu.sh', 'module/to-ubuntu.sh')
PY
	echo "   Wrote GTS9W_BACK/gts9wifi-switch-module.zip"
fi

sync
umount "$mnt_back"

echo ""
echo "=============================================="
echo " DONE! Your Ubuntu drive ($dev) is ready."
echo ""
echo " Next steps on the tablet (in Android with Magisk):"
echo "   1. Plug this drive into the tablet."
echo "   2. Magisk -> Modules -> Install from storage ->"
echo "      select GTS9W_BACK/gts9wifi-switch-module.zip."
echo "      (This backs up your current Android boot images to"
echo "       GTS9W_BACK/android-restore.zip and installs the switcher.)"
echo "   3. Reboot once into Android, then press RUN on the Ubuntu"
echo "      module in Magisk (keep the drive plugged in!)."
echo "   4. In Ubuntu, use 'Switch to Android' in the dock to return."
echo "=============================================="
