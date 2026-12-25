#!/bin/bash
# One-command assembly script for the Galaxy Tab S9 Wi-Fi (SM-X710 / gts9wifi)
# Ubuntu 26.04 LTS (resolute) flashable installer zip.
#
# Downloads the pre-built open-source ARM64 artifacts from a GitHub Release
# (default: Altered-Course/gts9wifi-ubuntu-port @ v26.04-pre1), verifies every
# SHA-256 checksum, stages them alongside your tablet's two proprietary
# firmware tarballs, and runs:
#   1. scripts/build-gts9wifi-rootfs.sh
#   2. scripts/build-gts9wifi-bundle.sh + verify-gts9wifi-bundle.py
#   3. scripts/build-gts9wifi-sd-image.sh
#   4. scripts/build-gts9wifi-installer-zip.sh
#
# No compilation happens on your PC. Runs on arm64 Linux or x86_64 Linux/WSL2
# (using qemu-user-static for arm64 chroot execution).
#
# Usage:
#   bash scripts/assemble-ubuntu-26.04.sh [OPTIONS]
#
# Options:
#   --tag TAG                 Release tag to download (default: v26.04-pre1)
#   --repo OWNER/REPO         GitHub repo hosting the release
#                             (default: Altered-Course/gts9wifi-ubuntu-port)
#   --firmware-tar PATH       Path to firmware-gts9wifi-from-fedora-sd.tar.gz
#   --sensor-tar PATH         Path to sensor-hexagonfs-gts9wifi.tar.gz
#   --firmware-from-zip PATH  Extract both firmware tarballs from a local
#                             ubuntu-gts9wifi-*-installer.zip
#   --fetch-firmware          Download upstream v0.5.2 installer zip (~1.8 GB,
#                             SHA-256 verified) and extract both firmware
#                             tarballs automatically (skips if already present)
#   --no-chiaki               Omit chiaki-ng Flatpak (saves ~150 MB)
#   --no-galaxydeck           Omit GalaxyDeck (Turnip, gamescope, gyropad, Steam)
#   --skip-deps               Skip apt-get/pacman install of host dependencies
#   --skip-bootstrap          Reuse existing rootfs install (SKIP_BOOTSTRAP=1)
#   -h, --help                Show this help
#
# Optional environment variables (passed through to build-gts9wifi-rootfs.sh):
#   GTS9WIFI_PW               Login password for Ubuntu user (prompted if unset)
#   GTS9WIFI_USER             Ubuntu username (default: ubuntu)
#   GTS9WIFI_TZ               Timezone (e.g. Europe/Istanbul; default: Etc/UTC)
#   GTS9WIFI_LOCALE           Locale (e.g. tr_TR.UTF-8; default: en_US.UTF-8)
#   GTS9WIFI_KEYMAP           Keyboard layout (e.g. tr; default: us)
#   GTS9WIFI_GALAXYDECK       Include GalaxyDeck/Turnip/gamescope/gyropad (default: 1)
#   GTS9WIFI_ROOT             Workspace parent dir (default: parent of this repo)
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
root=${GTS9WIFI_ROOT:-$(dirname "$repo_dir")}
gh_repo=${RELEASE_REPO:-Altered-Course/gts9wifi-ubuntu-port}
tag=${RELEASE_TAG:-v26.04-pre1}
fedora_repo="https://github.com/C-neon/gts9wifi-fedora-linux.git"
fedora_commit="ab123e7d1dbc0cbcd35661f9761197e977b15aa9"

upstream_fw_zip_url="https://github.com/ygecesefa/gts9wifi-ubuntu-port/releases/download/v0.5.2/ubuntu-gts9wifi-v0.5.2-installer.zip"
upstream_fw_zip_sha="d91c11dee5b5b99bf7bf9c73f43372e66a15480c9e55679fafb534c1c4598efc"

fw_tar=${FIRMWARE_TARBALL:-$root/backups/firmware/firmware-gts9wifi-from-fedora-sd.tar.gz}
sensor_tar=${SENSOR_TREE_TARBALL:-$root/backups/firmware/sensor-hexagonfs-gts9wifi.tar.gz}
fw_from_zip=""
fetch_firmware=0
chiaki=${GTS9WIFI_CHIAKI:-1}
galaxydeck=${GTS9WIFI_GALAXYDECK:-1}
skip_deps=0
skip_bootstrap=${SKIP_BOOTSTRAP:-0}

usage() {
	sed -n '2,44p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
	case "$1" in
		--tag) tag=${2:?missing value for --tag}; shift 2 ;;
		--repo) gh_repo=${2:?missing value for --repo}; shift 2 ;;
		--firmware-tar) fw_tar=${2:?missing value for --firmware-tar}; shift 2 ;;
		--sensor-tar) sensor_tar=${2:?missing value for --sensor-tar}; shift 2 ;;
		--firmware-from-zip) fw_from_zip=${2:?missing value for --firmware-from-zip}; shift 2 ;;
		--fetch-firmware) fetch_firmware=1; shift ;;
		--no-chiaki) chiaki=0; shift ;;
		--no-galaxydeck) galaxydeck=0; shift ;;
		--skip-deps) skip_deps=1; shift ;;
		--skip-bootstrap) skip_bootstrap=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
	esac
done

run_root() {
	if [ "$(id -u)" -eq 0 ]; then
		"$@"
	else
		sudo "$@"
	fi
}

echo "== gts9wifi Ubuntu 26.04 LTS assembly ($gh_repo @ $tag)"
echo "   workspace: $root"

host_arch=$(uname -m)

pick_container_runtime() {
	if command -v docker >/dev/null 2>&1 && run_root docker info >/dev/null 2>&1; then
		echo docker
	elif command -v podman >/dev/null 2>&1; then
		echo podman
	else
		echo ""
	fi
}

# 1. Host dependencies
if [ "$skip_deps" -eq 0 ]; then
	echo "== 1/6 Installing host build tools"
	if command -v apt-get >/dev/null 2>&1; then
		pkgs=(
			git curl gnupg python3 cpio lz4 zstd unzip rsync ffmpeg
			mmdebstrap initramfs-tools-core e2fsprogs fdisk dosfstools ca-certificates
		)
		if [ "$host_arch" != "aarch64" ]; then
			echo "   host arch is $host_arch; adding qemu-user-static + binfmt-support + arch-test for arm64 chroot"
			pkgs+=(qemu-user-static binfmt-support arch-test)
		fi
		# Debian hosts need ubuntu-archive-keyring to verify Ubuntu 26.04 mirrors.
		if apt-cache show ubuntu-archive-keyring >/dev/null 2>&1; then
			pkgs+=(ubuntu-archive-keyring)
		fi
		run_root apt-get update -qq
		run_root apt-get install -y -qq --no-install-recommends "${pkgs[@]}"
		if [ "$host_arch" != "aarch64" ] && command -v update-binfmts >/dev/null 2>&1; then
			run_root update-binfmts --enable qemu-aarch64 >/dev/null 2>&1 || true
		fi
	elif command -v pacman >/dev/null 2>&1; then
		# Arch Linux: install official repo packages only (no AUR needed).
		# The mmdebstrap rootfs step runs inside an ephemeral ubuntu:26.04
		# container via podman (or docker if already running).
		pkgs=(
			git curl python cpio lz4 zstd unzip rsync
			e2fsprogs util-linux dosfstools ca-certificates
		)
		if [ "$host_arch" != "aarch64" ]; then
			echo "   host arch is $host_arch; adding qemu-user-static + qemu-user-static-binfmt"
			pkgs+=(qemu-user-static qemu-user-static-binfmt)
		fi
		if [ -z "$(pick_container_runtime)" ]; then
			echo "   adding podman (daemonless) to run Ubuntu 26.04 mmdebstrap cleanly on Arch"
			pkgs+=(podman)
		fi
		run_root pacman -S --needed --noconfirm "${pkgs[@]}"
		if [ "$host_arch" != "aarch64" ] && command -v systemctl >/dev/null 2>&1; then
			run_root systemctl restart systemd-binfmt >/dev/null 2>&1 || true
		fi
	else
		echo "Neither apt-get nor pacman found; install dependencies manually (plus podman/docker or mmdebstrap) and re-run with --skip-deps" >&2
		exit 1
	fi
fi

# 2. Fedora reference (mkbootimg, avbtool, bdftool, base overlay)
echo "== 2/6 Checking fedora-ref ($fedora_commit)"
fedora_dir=$root/fedora-ref
if [ ! -f "$fedora_dir/tools/mkbootimg.py" ] || [ ! -d "$fedora_dir/rootfs/overlay" ]; then
	rm -rf "$fedora_dir"
	git clone --quiet --filter=blob:none --no-checkout "$fedora_repo" "$fedora_dir"
	git -C "$fedora_dir" checkout --quiet "$fedora_commit"
fi

# 3. Download and verify pre-built release artifacts
echo "== 3/6 Downloading and verifying pre-built ARM64 artifacts ($tag)"
rel_dir=$root/release-$tag
mkdir -p "$rel_dir"
base_url="https://github.com/$gh_repo/releases/download/$tag"

curl -fL --retry 5 -sS -o "$rel_dir/SHA256SUMS" "$base_url/SHA256SUMS"

while read -r expected fname; do
	[ -n "${fname:-}" ] || continue
	# Skip optional payloads when disabled.
	if [ "$chiaki" != "1" ] && [ "$fname" = "chiaki-ng-gts9wifi.flatpak" ]; then
		continue
	fi
	if [ "$galaxydeck" != "1" ]; then
		case "$fname" in
			gts9wifi-turnip-*.tar.zst|gts9wifi-gamescope-*.tar.zst|gts9wifi-gyropad-*.tar.zst)
				continue ;;
		esac
	fi
	target="$rel_dir/$fname"
	if [ -f "$target" ] && [ "$(sha256sum "$target" | cut -d' ' -f1)" = "$expected" ]; then
		echo "   cached: $fname"
	else
		echo "   fetching: $fname"
		curl -fL --retry 5 -# -o "$target" "$base_url/$fname"
		actual=$(sha256sum "$target" | cut -d' ' -f1)
		if [ "$actual" != "$expected" ]; then
			echo "SHA-256 mismatch for $fname (expected $expected, got $actual)" >&2
			rm -f "$target"
			exit 1
		fi
	fi
done < "$rel_dir/SHA256SUMS"

# 4. Stage artifacts into the exact build/ paths expected by the scripts
echo "== 4/6 Staging artifacts under $root/build/"
mkdir -p \
	"$root/build/gts9wifi-kernel/out" \
	"$root/build/gts9wifi-ultra/out/packages" \
	"$root/build/gts9wifi-ultra/out/fingerprint" \
	"$root/build/gts9wifi-installer" \
	"$root/build/chiaki-ng" \
	"$root/build/turnip/art/release" \
	"$root/build/gamescope/out" \
	"$root/build/gyropad/out" \
	"$root/backups/firmware"

tar --zstd -xf "$rel_dir/gts9wifi-kernel-out.tar.zst" -C "$root/build/gts9wifi-kernel/out"
cp -f "$rel_dir"/*.deb "$root/build/gts9wifi-ultra/out/packages/"
tar --zstd -xf "$rel_dir/gts9wifi-fingerprint-out.tar.zst" -C "$root/build/gts9wifi-ultra/out/fingerprint"
tar --zstd -xf "$rel_dir/gts9wifi-recovery-loader.tar.zst" -C "$root/build/gts9wifi-installer"
if [ "$chiaki" = "1" ]; then
	cp -f "$rel_dir/chiaki-ng-gts9wifi.flatpak" "$root/build/chiaki-ng/chiaki-ng-gts9wifi.flatpak"
fi
if [ "$galaxydeck" = "1" ]; then
	rm -f "$root/build/turnip/art/release"/gts9wifi-turnip-*.tar.zst \
		"$root/build/gamescope/out"/gts9wifi-gamescope-*.tar.zst \
		"$root/build/gyropad/out"/gts9wifi-gyropad-*.tar.zst
	cp -f "$rel_dir"/gts9wifi-turnip-*.tar.zst "$root/build/turnip/art/release/"
	(cd "$root/build/turnip/art/release" && sha256sum gts9wifi-turnip-*.tar.zst > SHA256SUMS)
	cp -f "$rel_dir"/gts9wifi-gamescope-*.tar.zst "$root/build/gamescope/out/"
	(cd "$root/build/gamescope/out" && sha256sum gts9wifi-gamescope-*.tar.zst > SHA256SUMS)
	cp -f "$rel_dir"/gts9wifi-gyropad-*.tar.zst "$root/build/gyropad/out/"
	(cd "$root/build/gyropad/out" && sha256sum gts9wifi-gyropad-*.tar.zst > SHA256SUMS)
fi

# Verify static arm64 gts9w-tool can run on this host (tests binfmt/qemu on x86_64)
if ! "$root/build/gts9wifi-installer/gts9w-tool" >/dev/null 2>&1; then
	# gts9w-tool prints usage and exits non-zero when called with no args; check it isn't "Exec format error"
	rc=0
	out=$("$root/build/gts9wifi-installer/gts9w-tool" 2>&1) || rc=$?
	if [ "$rc" -eq 126 ] || echo "$out" | grep -qi "Exec format error"; then
		echo "Cannot execute arm64 binaries on this host (qemu-aarch64 binfmt not active)." >&2
		echo "Try: sudo systemctl restart systemd-binfmt   (or run on a Linux host with binfmt_misc)" >&2
		exit 1
	fi
fi

# 5. Extract proprietary firmware tarballs if requested, then verify they exist
extract_firmware_from_zip() {
	local src_zip=$1
	[ -f "$src_zip" ] || { echo "installer zip not found: $src_zip" >&2; exit 1; }
	if ! run_root losetup -f >/dev/null 2>&1; then
		echo "losetup -f failed: loop devices (/dev/loop*) are required to extract firmware from $src_zip." >&2
		exit 1
	fi

	local fw_items=() p z req
	mkdir -p "$root/build"
	_fw_tmp=$(mktemp -d "$root/build/.fw-extract.XXXXXX")
	_fw_loop=""
	_fw_mnt="$_fw_tmp/mnt"
	mkdir -p "$_fw_mnt"

	cleanup_fw_extract() {
		[ -n "${_fw_mnt:-}" ] && run_root umount "$_fw_mnt" 2>/dev/null || true
		[ -n "${_fw_loop:-}" ] && run_root losetup -d "$_fw_loop" 2>/dev/null || true
		[ -n "${_fw_tmp:-}" ] && rm -rf "$_fw_tmp"
		_fw_mnt="" _fw_loop="" _fw_tmp=""
	}
	trap cleanup_fw_extract EXIT

	echo "== Extracting sd.img from $(basename "$src_zip") (temporary)"
	unzip -p "$src_zip" gts9wifi/sd.img.zst | zstd -dc > "$_fw_tmp/sd.img"

	_fw_loop=$(run_root losetup --show -f -P -r "$_fw_tmp/sd.img")
	for _ in 1 2 3 4 5; do
		[ -b "${_fw_loop}p3" ] && break
		run_root partx -u "$_fw_loop" 2>/dev/null || true
		sleep 1
	done
	[ -b "${_fw_loop}p3" ] || { echo "partition ${_fw_loop}p3 did not appear for $src_zip" >&2; exit 1; }

	run_root mount -o ro,noload "${_fw_loop}p3" "$_fw_mnt"

	for req in \
		"$_fw_mnt/usr/lib/firmware/qcom/a740_sqe.fw" \
		"$_fw_mnt/usr/lib/firmware/qcom/gmu_gen70200.bin" \
		"$_fw_mnt/usr/lib/firmware/qcom/a740_zap.mdt" \
		"$_fw_mnt/usr/lib/firmware/ath11k/WCN6855/hw2.1/board-2.bin" \
		"$_fw_mnt/usr/share/qcom/sm8550/Samsung/gts9wifi"; do
		[ -e "$req" ] || { echo "expected firmware path missing inside $src_zip: $req" >&2; exit 1; }
	done

	for p in \
		qcom/sm8550 qcom/vpu qcom/a740_sqe.fw qcom/gmu_gen70200.bin \
		ath11k/WCN6855 qca cirrus regulatory.db regulatory.db.p7s; do
		[ -e "$_fw_mnt/usr/lib/firmware/$p" ] && fw_items+=("$p")
	done
	for z in "$_fw_mnt"/usr/lib/firmware/qcom/a740_zap.*; do
		[ -e "$z" ] && fw_items+=("qcom/$(basename "$z")")
	done

	mkdir -p "$(dirname "$fw_tar")" "$(dirname "$sensor_tar")"
	echo "== Packing $(basename "$fw_tar")"
	run_root tar -C "$_fw_mnt/usr/lib/firmware" --numeric-owner -czf "$fw_tar.tmp" "${fw_items[@]}"
	if [ "$(id -u)" -ne 0 ]; then
		run_root chown "$(id -u):$(id -g)" "$fw_tar.tmp"
	fi
	mv -f "$fw_tar.tmp" "$fw_tar"

	echo "== Packing $(basename "$sensor_tar")"
	run_root tar -C "$_fw_mnt/usr/share/qcom/sm8550/Samsung" --numeric-owner -czf "$sensor_tar.tmp" gts9wifi
	if [ "$(id -u)" -ne 0 ]; then
		run_root chown "$(id -u):$(id -g)" "$sensor_tar.tmp"
	fi
	mv -f "$sensor_tar.tmp" "$sensor_tar"

	cleanup_fw_extract
	trap - EXIT
}

if [ ! -f "$fw_tar" ] || [ ! -f "$sensor_tar" ]; then
	if [ -n "$fw_from_zip" ]; then
		extract_firmware_from_zip "$fw_from_zip"
	elif [ "$fetch_firmware" -eq 1 ]; then
		cached_zip="$root/backups/firmware/ubuntu-gts9wifi-v0.5.2-installer.zip"
		if [ -f "$cached_zip" ] && [ "$(sha256sum "$cached_zip" | cut -d' ' -f1)" = "$upstream_fw_zip_sha" ]; then
			echo "== Using cached $(basename "$cached_zip")"
		else
			echo "== Fetching upstream v0.5.2 installer zip (~1.8 GB) for firmware extraction"
			curl -fL --retry 5 -# -o "$cached_zip" "$upstream_fw_zip_url"
			actual_zip_sha=$(sha256sum "$cached_zip" | cut -d' ' -f1)
			if [ "$actual_zip_sha" != "$upstream_fw_zip_sha" ]; then
				echo "SHA-256 mismatch for $cached_zip (expected $upstream_fw_zip_sha, got $actual_zip_sha)" >&2
				rm -f "$cached_zip"
				exit 1
			fi
		fi
		extract_firmware_from_zip "$cached_zip"
	fi
fi

missing_fw=0
for f in "$fw_tar" "$sensor_tar"; do
	if [ ! -f "$f" ]; then
		echo "Missing proprietary firmware tarball: $f" >&2
		missing_fw=1
	fi
done
if [ "$missing_fw" -ne 0 ]; then
	cat >&2 <<EOF

All open-source artifacts from $tag are downloaded and staged in:
  $root/build/

Before the rootfs can be assembled, supply your tablet's two proprietary
firmware tarballs in one of these ways:
  - Pass --fetch-firmware (downloads upstream v0.5.2 installer zip and
    extracts both tarballs automatically on your PC), OR
  - Pass --firmware-from-zip /path/to/ubuntu-gts9wifi-v0.5.2-installer.zip, OR
  - Place both files manually at:
      1. $fw_tar
      2. $sensor_tar

Already-downloaded release files are cached and will be reused on re-run.
EOF
	exit 1
fi

if [ -z "${GTS9WIFI_PW:-}" ]; then
	read -r -s -p "Set login password for Ubuntu user '${GTS9WIFI_USER:-ubuntu}': " pw1
	echo
	read -r -s -p "Confirm password: " pw2
	echo
	if [ -z "$pw1" ] || [ "$pw1" != "$pw2" ]; then
		echo "Passwords did not match or were empty." >&2
		exit 1
	fi
	GTS9WIFI_PW=$pw1
fi

# 6. Build rootfs -> boot bundle -> SD image -> flashable installer zip
echo "== 5/6 Building Ubuntu 26.04 rootfs, boot bundle, and microSD image"
fw_tar_abs=$(readlink -f "$fw_tar")
sensor_tar_abs=$(readlink -f "$sensor_tar")

if command -v apt-get >/dev/null 2>&1 && command -v mmdebstrap >/dev/null 2>&1; then
	run_root env \
		GTS9WIFI_ROOT="$root" \
		FIRMWARE_TARBALL="$fw_tar_abs" \
		SENSOR_TREE_TARBALL="$sensor_tar_abs" \
		GTS9WIFI_CHIAKI="$chiaki" \
		GTS9WIFI_GALAXYDECK="$galaxydeck" \
		GTS9WIFI_PW="$GTS9WIFI_PW" \
		GTS9WIFI_USER="${GTS9WIFI_USER:-ubuntu}" \
		GTS9WIFI_LOCALE="${GTS9WIFI_LOCALE:-en_US.UTF-8}" \
		GTS9WIFI_KEYMAP="${GTS9WIFI_KEYMAP:-us}" \
		GTS9WIFI_TZ="${GTS9WIFI_TZ:-Etc/UTC}" \
		SKIP_BOOTSTRAP="$skip_bootstrap" \
		bash "$repo_dir/scripts/build-gts9wifi-rootfs.sh"
else
	ctr=$(pick_container_runtime)
	if [ -z "$ctr" ]; then
		echo "mmdebstrap is not available natively and neither podman nor a running docker daemon was found." >&2
		echo "On Arch Linux: sudo pacman -S --needed podman qemu-user-static qemu-user-static-binfmt" >&2
		exit 1
	fi
	echo "   running build-gts9wifi-rootfs.sh inside ubuntu:26.04 via $ctr"
	vol_args=(-v "$root:$root")
	case "$repo_dir" in
		"$root"/*|"$root") ;;
		*) vol_args+=(-v "$repo_dir:$repo_dir") ;;
	esac
	case "$fw_tar_abs" in
		"$root"/*) ;;
		*) vol_args+=(-v "$fw_tar_abs:$fw_tar_abs:ro") ;;
	esac
	case "$sensor_tar_abs" in
		"$root"/*) ;;
		*) vol_args+=(-v "$sensor_tar_abs:$sensor_tar_abs:ro") ;;
	esac
	if [ -x /usr/bin/qemu-aarch64-static ]; then
		vol_args+=(-v /usr/bin/qemu-aarch64-static:/usr/bin/qemu-aarch64-static:ro)
	fi
	# Restore resolv.conf if a previous interrupted run left its backup behind.
	if [ -e "$root/build/gts9wifi-rootfs/etc/resolv.conf.gts9wifi-build" ]; then
		run_root mv -f "$root/build/gts9wifi-rootfs/etc/resolv.conf.gts9wifi-build" \
			"$root/build/gts9wifi-rootfs/etc/resolv.conf"
	fi
	# Cap RLIMIT_NOFILE to 4096: Arch Linux + Docker inherits huge nofile limits
	# (up to 1B), causing apt-get's close()-loop under qemu-aarch64-static to
	# spin for hours on every apt method fork.
	run_root "$ctr" run --rm --privileged --network=host \
		--ulimit nofile=4096:4096 \
		"${vol_args[@]}" \
		-e GTS9WIFI_ROOT="$root" \
		-e FIRMWARE_TARBALL="$fw_tar_abs" \
		-e SENSOR_TREE_TARBALL="$sensor_tar_abs" \
		-e GTS9WIFI_CHIAKI="$chiaki" \
		-e GTS9WIFI_GALAXYDECK="$galaxydeck" \
		-e GTS9WIFI_PW="$GTS9WIFI_PW" \
		-e GTS9WIFI_USER="${GTS9WIFI_USER:-ubuntu}" \
		-e GTS9WIFI_LOCALE="${GTS9WIFI_LOCALE:-en_US.UTF-8}" \
		-e GTS9WIFI_KEYMAP="${GTS9WIFI_KEYMAP:-us}" \
		-e GTS9WIFI_TZ="${GTS9WIFI_TZ:-Etc/UTC}" \
		-e SKIP_BOOTSTRAP="$skip_bootstrap" \
		docker.io/library/ubuntu:26.04 \
		bash -lc "set -euo pipefail; ulimit -n 4096 || true; export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq --no-install-recommends mmdebstrap arch-test curl gnupg ca-certificates python3 cpio lz4 zstd xz-utils rsync ffmpeg initramfs-tools-core >/dev/null; bash '$repo_dir/scripts/build-gts9wifi-rootfs.sh'"
fi

# Ensure initrd.img-* is readable by the unprivileged bundle step below.
run_root chmod a+r "$root/build/gts9wifi-rootfs"/boot/initrd.img-* 2>/dev/null || true

GTS9WIFI_ROOT="$root" bash "$repo_dir/scripts/build-gts9wifi-bundle.sh"
python3 "$repo_dir/scripts/verify-gts9wifi-bundle.py" \
	"$root/build/gts9wifi-bundle" "$root/build/gts9wifi-kernel/out"

if ! run_root losetup -f >/dev/null 2>&1; then
	echo "losetup -f failed: this environment has no loop devices (/dev/loop*)." >&2
	echo "Run on a standard Linux host or WSL2 VM with loop device support." >&2
	exit 1
fi

run_root env GTS9WIFI_ROOT="$root" bash "$repo_dir/scripts/build-gts9wifi-sd-image.sh"

echo "== 6/6 Packing flashable TWRP / OrangeFox / Magisk installer zip"
PATH="$PATH:/usr/sbin:/sbin" GTS9WIFI_ROOT="$root" bash "$repo_dir/scripts/build-gts9wifi-installer-zip.sh" "$tag"

final_zip="$root/build/gts9wifi-installer/ubuntu-gts9wifi-$tag-installer.zip"
echo ""
echo "=================================================================="
echo "Done! Flashable installer zip ready:"
echo "  $final_zip"
echo "  $final_zip.sha256"
if [ "$galaxydeck" = "1" ]; then
	echo ""
	echo "GalaxyDeck (Turnip, gamescope, gyropad, Steam launcher, Game Manager)"
	echo "is already baked into the image."
fi
echo ""
echo "Tip: once you copy the zip, you can reclaim ~10+ GB by removing"
echo "  $root/build/gts9wifi-sd.img"
echo "=================================================================="
