#!/bin/bash
# Build radxa-pkg/qcom-va-driver (qcom_drv_video.so + msm_drv_video.so) for
# Ubuntu 26.04 (resolute) arm64 as a .deb package, or install directly on an
# arm64 tablet with --install.
#
#   sudo packaging/qcom-va-driver/build-qcom-va-driver.sh
#     -> $UBUNTU_WORKDIR/out/packages/qcom-va-driver_<ver>_arm64.deb
#
#   bash packaging/qcom-va-driver/build-qcom-va-driver.sh --install
#     -> builds and installs directly on the running arm64 tablet
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
base=${UBUNTU_WORKDIR:-$(dirname "$repo")/build/gts9wifi-ultra}
buildroot=${BUILDROOT_DIR:-$base/buildroot}
out=${DEB_OUT_DIR:-$base/out/packages}
suite=${UBUNTU_SUITE:-resolute}
mirror=${UBUNTU_MIRROR:-http://ports.ubuntu.com/ubuntu-ports}

repo_url=${QCOM_VA_DRIVER_REPO:-https://github.com/radxa-pkg/qcom-va-driver.git}
commit=${QCOM_VA_DRIVER_COMMIT:-f71edf3e38431fc23644f52c6f9db9772535cbe6}
pkg_version=${QCOM_VA_DRIVER_VERSION:-1.2.0+git20261211-gts9wifi1}

if [ "${1:-}" = --install ]; then
	workdir=${QCOM_VA_DRIVER_WORKDIR:-/tmp/qcom-va-driver-build}
	sudo apt-get update -qq
	sudo apt-get install -y --no-install-recommends \
		git meson ninja-build g++ pkg-config \
		libva-dev libdrm-dev libegl-dev libgles-dev libgbm-dev vainfo
	rm -rf "$workdir"
	git clone --quiet "$repo_url" "$workdir"
	git -C "$workdir" checkout --quiet "$commit"
	cd "$workdir"
	meson setup build --buildtype=release --prefix=/usr --libdir=lib/aarch64-linux-gnu \
		-Dgpu_copy=enabled -Dcdsp_vpp=disabled -Dvulkan_vpp=disabled
	ninja -C build -j"$(nproc)"
	sudo ninja -C build install
	rm -rf "$workdir"
	vainfo --display drm --device /dev/dri/renderD128
	exit 0
fi

[ "$(id -u)" = 0 ] || { echo 'run as root (or pass --install on a tablet)' >&2; exit 1; }
command -v mmdebstrap >/dev/null || {
	echo 'mmdebstrap is missing; run scripts/install-build-deps.sh' >&2
	exit 1
}
mkdir -p "$out"

mounted=0
mount_pseudo() {
	[ "$mounted" = 1 ] && return
	mount --bind /dev "$buildroot/dev"
	mkdir -p "$buildroot/dev/pts"
	mount -t devpts devpts "$buildroot/dev/pts" 2>/dev/null || true
	mount -t proc proc "$buildroot/proc"
	mount -t sysfs sys "$buildroot/sys"
	mounted=1
}
umount_pseudo() {
	[ "$mounted" = 0 ] && return
	umount -l "$buildroot/sys" 2>/dev/null || true
	umount -l "$buildroot/proc" 2>/dev/null || true
	umount -l "$buildroot/dev/pts" 2>/dev/null || true
	umount -l "$buildroot/dev" 2>/dev/null || true
	mounted=0
}
trap umount_pseudo EXIT

run() { mount_pseudo; chroot "$buildroot" /bin/bash -euo pipefail -c "$1"; }
step() { printf '\n########## %s\n' "$1"; }

build_deps='build-essential meson ninja-build pkg-config git ca-certificates
libva-dev libdrm-dev libegl-dev libgles-dev libgbm-dev'

step 'throwaway arm64 build chroot'
if [ ! -d "$buildroot/usr/bin" ]; then
	mmdebstrap \
		--architecture=arm64 \
		--variant=important \
		--components='main,restricted,universe,multiverse' \
		--include="$(printf '%s' "$build_deps" | tr -s ' \n' ',,' | sed 's/^,//;s/,$//')" \
		"$suite" "$buildroot" \
		"deb $mirror $suite main restricted universe multiverse" \
		"deb $mirror $suite-updates main restricted universe multiverse"
else
	echo 'reusing the existing build chroot'
fi
rm -f "$buildroot/etc/resolv.conf"
cp /etc/resolv.conf "$buildroot/etc/resolv.conf"

run "export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends $(printf '%s' "$build_deps" | tr '\n' ' ') >/dev/null
echo 'qcom-va-driver build dependencies present'"

step "qcom-va-driver $pkg_version"
run "cd /build 2>/dev/null || mkdir -p /build && cd /build
rm -rf qcom-va-driver stage-qcom-va-driver
git clone --quiet '$repo_url' qcom-va-driver
cd qcom-va-driver
git checkout --quiet '$commit'
meson setup build --buildtype=release --prefix=/usr --libdir=lib/aarch64-linux-gnu \
	-Dgpu_copy=enabled -Dcdsp_vpp=disabled -Dvulkan_vpp=disabled
meson compile -C build
DESTDIR=/build/stage-qcom-va-driver meson install --no-rebuild -C build
strip --strip-unneeded /build/stage-qcom-va-driver/usr/lib/aarch64-linux-gnu/dri/qcom_drv_video.so
echo 'qcom-va-driver built'"

pkgdir=$base/build/deb/qcom-va-driver
rm -rf -- "$pkgdir"
mkdir -p "$pkgdir/DEBIAN"
cp -a "$buildroot/build/stage-qcom-va-driver/." "$pkgdir/"
cat > "$pkgdir/DEBIAN/control" <<EOF
Package: qcom-va-driver
Version: $pkg_version
Section: video
Priority: optional
Architecture: arm64
Maintainer: Ubuntu gts9wifi port contributors <noreply@example.invalid>
Depends: libc6, libstdc++6, libva2, libva-drm2, libdrm2, libegl1, libgles2, libgbm1
Description: VA-API driver for Qualcomm Iris VPU (SM8550)
 Builds radxa-pkg/qcom-va-driver providing qcom_drv_video.so and the
 msm_drv_video.so symlink for hardware H.264, HEVC, VP9, and AV1 decode
 (and H.264/HEVC encode) on the Galaxy Tab S9 Wi-Fi (SM-X710).
EOF
chown -R root:root "$pkgdir"
find "$pkgdir" -type d -exec chmod 0755 {} +
find "$pkgdir" -type f -exec chmod 0644 {} +
find "$pkgdir" -name '*.so*' -type f -exec chmod 0755 {} + 2>/dev/null || true
find "$pkgdir" -exec touch -h -d '@0' {} +

deb=$out/qcom-va-driver_${pkg_version}_arm64.deb
dpkg-deb --root-owner-group --build "$pkgdir" "$deb" >/dev/null
echo "built $(basename "$deb")"
dpkg-deb --info "$deb"
sha256sum "$deb"
