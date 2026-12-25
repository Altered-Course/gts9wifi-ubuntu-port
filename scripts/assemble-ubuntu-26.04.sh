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
#   --tag TAG              Release tag to download (default: v26.04-pre1)
#   --repo OWNER/REPO      GitHub repo hosting the release
#                          (default: Altered-Course/gts9wifi-ubuntu-port)
#   --firmware-tar PATH    Path to firmware-gts9wifi-from-fedora-sd.tar.gz
#   --sensor-tar PATH      Path to sensor-hexagonfs-gts9wifi.tar.gz
#   --no-chiaki            Omit chiaki-ng Flatpak (saves ~150 MB & build time)
#   --skip-deps            Skip apt-get install of host dependencies
#   --skip-bootstrap       Reuse existing rootfs package install (SKIP_BOOTSTRAP=1)
#   -h, --help             Show this help
#
# Optional environment variables (passed through to build-gts9wifi-rootfs.sh):
#   GTS9WIFI_PW            Login password for the Ubuntu user (prompted if unset)
#   GTS9WIFI_USER          Ubuntu username (default: ubuntu)
#   GTS9WIFI_TZ            Timezone (e.g. Europe/Istanbul; default: Etc/UTC)
#   GTS9WIFI_LOCALE        Locale (e.g. tr_TR.UTF-8; default: en_US.UTF-8)
#   GTS9WIFI_KEYMAP        Keyboard layout (e.g. tr; default: us)
#   GTS9WIFI_ROOT          Workspace parent dir (default: parent of this repo)
set -euo pipefail

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
root=${GTS9WIFI_ROOT:-$(dirname "$repo_dir")}
gh_repo=${RELEASE_REPO:-Altered-Course/gts9wifi-ubuntu-port}
tag=${RELEASE_TAG:-v26.04-pre1}
fedora_repo="https://github.com/C-neon/gts9wifi-fedora-linux.git"
fedora_commit="ab123e7d1dbc0cbcd35661f9761197e977b15aa9"

fw_tar=${FIRMWARE_TARBALL:-$root/backups/firmware/firmware-gts9wifi-from-fedora-sd.tar.gz}
sensor_tar=${SENSOR_TREE_TARBALL:-$root/backups/firmware/sensor-hexagonfs-gts9wifi.tar.gz}
chiaki=${GTS9WIFI_CHIAKI:-1}
skip_deps=0
skip_bootstrap=${SKIP_BOOTSTRAP:-0}

usage() {
	sed -n '2,37p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
	case "$1" in
		--tag) tag=${2:?missing value for --tag}; shift 2 ;;
		--repo) gh_repo=${2:?missing value for --repo}; shift 2 ;;
		--firmware-tar) fw_tar=${2:?missing value for --firmware-tar}; shift 2 ;;
		--sensor-tar) sensor_tar=${2:?missing value for --sensor-tar}; shift 2 ;;
		--no-chiaki) chiaki=0; shift ;;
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

# 1. Host dependencies
if [ "$skip_deps" -eq 0 ]; then
	if ! command -v apt-get >/dev/null 2>&1; then
		echo "apt-get not found; install dependencies manually and re-run with --skip-deps" >&2
		exit 1
	fi
	echo "== 1/6 Installing host build tools"
	pkgs=(
		git curl python3 cpio lz4 zstd unzip rsync
		mmdebstrap e2fsprogs fdisk dosfstools ca-certificates
	)
	arch=$(dpkg --print-architecture)
	if [ "$arch" != "arm64" ]; then
		echo "   host arch is $arch; adding qemu-user-static + binfmt-support for arm64 chroot"
		pkgs+=(qemu-user-static binfmt-support)
	fi
	# Debian hosts need ubuntu-archive-keyring to verify Ubuntu 26.04 mirrors.
	if apt-cache show ubuntu-archive-keyring >/dev/null 2>&1; then
		pkgs+=(ubuntu-archive-keyring)
	fi
	run_root apt-get update -qq
	run_root apt-get install -y -qq --no-install-recommends "${pkgs[@]}"
	if [ "$arch" != "arm64" ] && command -v update-binfmts >/dev/null 2>&1; then
		run_root update-binfmts --enable qemu-aarch64 >/dev/null 2>&1 || true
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
	# Skip chiaki-ng (~126 MB) if the user passed --no-chiaki.
	if [ "$chiaki" != "1" ] && [ "$fname" = "chiaki-ng-gts9wifi.flatpak" ]; then
		continue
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
	"$root/backups/firmware"

tar --zstd -xf "$rel_dir/gts9wifi-kernel-out.tar.zst" -C "$root/build/gts9wifi-kernel/out"
cp -f "$rel_dir"/*.deb "$root/build/gts9wifi-ultra/out/packages/"
tar --zstd -xf "$rel_dir/gts9wifi-fingerprint-out.tar.zst" -C "$root/build/gts9wifi-ultra/out/fingerprint"
tar --zstd -xf "$rel_dir/gts9wifi-recovery-loader.tar.zst" -C "$root/build/gts9wifi-installer"
if [ "$chiaki" = "1" ]; then
	cp -f "$rel_dir/chiaki-ng-gts9wifi.flatpak" "$root/build/chiaki-ng/chiaki-ng-gts9wifi.flatpak"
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

# 5. Check proprietary firmware tarballs + Ubuntu login password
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

Before the rootfs can be assembled, place your tablet's two proprietary
firmware tarballs at:
  1. $fw_tar
  2. $sensor_tar
(Or pass --firmware-tar PATH and --sensor-tar PATH.)

See docs/gts9wifi/BUILDING.md for details, then re-run this script —
already-downloaded release files will be reused automatically.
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
run_root env \
	GTS9WIFI_ROOT="$root" \
	FIRMWARE_TARBALL="$fw_tar" \
	SENSOR_TREE_TARBALL="$sensor_tar" \
	GTS9WIFI_CHIAKI="$chiaki" \
	GTS9WIFI_PW="$GTS9WIFI_PW" \
	GTS9WIFI_USER="${GTS9WIFI_USER:-ubuntu}" \
	GTS9WIFI_LOCALE="${GTS9WIFI_LOCALE:-en_US.UTF-8}" \
	GTS9WIFI_KEYMAP="${GTS9WIFI_KEYMAP:-us}" \
	GTS9WIFI_TZ="${GTS9WIFI_TZ:-Etc/UTC}" \
	SKIP_BOOTSTRAP="$skip_bootstrap" \
	bash "$repo_dir/scripts/build-gts9wifi-rootfs.sh"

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
GTS9WIFI_ROOT="$root" bash "$repo_dir/scripts/build-gts9wifi-installer-zip.sh" "$tag"

final_zip="$root/build/gts9wifi-installer/ubuntu-gts9wifi-$tag-installer.zip"
echo ""
echo "=================================================================="
echo "Done! Flashable installer zip ready:"
echo "  $final_zip"
echo "  $final_zip.sha256"
echo ""
echo "Optional gaming/GalaxyDeck extras (unpack inside Ubuntu with"
echo "'sudo tar --zstd -xf <file> -C /' after booting):"
echo "  $rel_dir/gts9wifi-turnip-*.tar.zst"
echo "  $rel_dir/gts9wifi-gamescope-*.tar.zst"
echo "  $rel_dir/gts9wifi-gyropad-*.tar.zst"
echo "=================================================================="
