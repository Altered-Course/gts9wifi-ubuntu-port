# Building the gts9wifi images

Everything is built natively on an **arm64 Linux host** (developed on a
Raspberry Pi running Debian; no emulation). The steps below produce the
exact assets published in Releases.

## Host packages

```sh
sudo apt install git make clang lld llvm bc flex bison libssl-dev libelf-dev \
    python3 cpio lz4 zstd ffmpeg mmdebstrap initramfs-tools-core rsync \
    e2fsprogs fdisk dosfstools
```

*(On x86_64 Debian/Ubuntu hosts, also install `qemu-user-static binfmt-support arch-test`; on Arch Linux, `scripts/assemble-ubuntu-26.04.sh` installs the `pacman` equivalents and runs `mmdebstrap` in an ephemeral `ubuntu:26.04` container automatically.)*

## Sources

Place the inputs next to this repository (the scripts default to its parent
directory; override with `GTS9WIFI_ROOT`):

```sh
# nacht20-de/gts9wifi-fedora-linux is no longer online; use its last upstream
# commit (ab123e7d1d) preserved in the public fork:
git clone https://github.com/C-neon/gts9wifi-fedora-linux fedora-ref
git -C fedora-ref checkout ab123e7d1dbc0cbcd35661f9761197e977b15aa9
git clone --depth 1 --branch v7.2 \
    https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git build/linux-mainline
```

The kernel build checks that `v7.2` resolves to
`8d3ae59288f1e7d58d76558a6ee96d533bc5019f`.

## Device firmware

Proprietary firmware is not in Git. Stage it from your own tablet as
`backups/firmware/firmware-gts9wifi-from-fedora-sd.tar.gz` (a tarball rooted at
`/usr/lib/firmware`) containing:

```
qcom/sm8550/        ADSP, audio topology (Samsung-Galaxy-Tab-S9-tplg.bin), sensor JSON
qcom/vpu/           iris VPU firmware (vpu30_4v.mbn)
qcom/a740_sqe.fw  qcom/gmu_gen70200.bin  qcom/a740_zap.{mdt,b00,b01,b02}
ath11k/WCN6855/     IOE amss.bin / m3.bin and board-2.bin
qca/                Samsung WCN6855 Bluetooth NVM / rampatch
cirrus/  cs35l45-dsp1-spk-prot-calib.bin   CS35L45 speaker protection
regulatory.db  regulatory.db.p7s
```

alpha1 was built from tarball sha256
`05a60fa7d0686a6a982a5471765434468cd24f92cfcd00aafaaba2eaac86462d`.

The ADSP sensor tree (HexagonFS) is generated **on the tablet** from its own
`vendor` and `dsp` partitions, which Ubuntu mounts read-only:

```sh
sudo /usr/libexec/gts9wifi-sensor-hexagonfs /tmp/x/gts9wifi
cd /tmp/x && sudo tar --sort=name --mtime='UTC 1970-01-01' --owner=0 --group=0 \
    --numeric-owner -czf sensor-hexagonfs-gts9wifi.tar.gz gts9wifi
```

Store it as `backups/firmware/sensor-hexagonfs-gts9wifi.tar.gz`
(v0.2.0-pre2: sha256 `6b0e51d9640ce92da30540ad0ac3ac5269c7bbe16551632fa7245c16033dcf91`).

*(Optional for personal images)*: you can also set `ANDROID_BACKUP_DIR` to embed
your own Android boot-set backup; by default the installer zip backs up the
tablet's Android boot partitions automatically on the device into
`GTS9W_BACK/android-restore.zip` (see [DUALBOOT.md](DUALBOOT.md)).

## Quick assembly (from pre-built GitHub Release artifacts)

If you do not want to compile the kernel and packages locally, download and
stage the pre-built open-source ARM64 artifacts from the `v26.04-pre1` release
automatically (supports **Debian/Ubuntu**, **Arch Linux** via `pacman` +
`podman`/`docker`, and **WSL2**; uses `qemu-user-static` on x86_64):

```sh
# Automatic (also downloads upstream v0.5.2 installer zip locally to extract
# the device firmware & sensor tarballs — no root or 24.04 install required):
bash scripts/assemble-ubuntu-26.04.sh --fetch-firmware

# Or with your own already-extracted firmware tarballs:
bash scripts/assemble-ubuntu-26.04.sh \
    --firmware-tar /path/to/firmware-gts9wifi-from-fedora-sd.tar.gz \
    --sensor-tar   /path/to/sensor-hexagonfs-gts9wifi.tar.gz
```

See `bash scripts/assemble-ubuntu-26.04.sh --help` for `--firmware-from-zip`,
timezone/locale, `--no-chiaki`, `--no-galaxydeck`, and `--tag` options.

## Build (from source)

```sh
# 1. kernel: v7.2 + Fedora gts9wifi recipe + Ubuntu fragment + patches 0001-0022
bash scripts/build-gts9wifi-kernel.sh

# 2. local Ubuntu 26.04 (resolute) arm64 packages:
#    sensors (libssc, hexagonrpcd, iio-sensor-proxy),
#    cameras (libcamera-gts9u, libspa-0.2-libcamera-gts9u for PipeWire 1.6),
#    fingerprint (EL721 libfprint, shims, Mutter 18 presented bridge),
#    VA-API (qcom-va-driver for Qualcomm Iris H.264/HEVC/VP9/AV1 decode)
sudo UBUNTU_WORKDIR=$PWD/../build/gts9wifi-ultra bash scripts/build-sensor-packages.sh
sudo UBUNTU_WORKDIR=$PWD/../build/gts9wifi-ultra bash scripts/build-camera-packages.sh
sudo UBUNTU_WORKDIR=$PWD/../build/gts9wifi-ultra bash fingerprint/build-fingerprint-userspace.sh
sudo UBUNTU_WORKDIR=$PWD/../build/gts9wifi-ultra bash packaging/qcom-va-driver/build-qcom-va-driver.sh

# 3. Ubuntu 26.04 GNOME 50 rootfs, modules, firmware, local packages, device services, initramfs
#    (SKIP_BOOTSTRAP=1 reuses a finished package installation)
sudo GTS9WIFI_PW='<test password>' bash scripts/build-gts9wifi-rootfs.sh

# 4. Android boot header v4 images: boot, init_boot, vendor_boot, dtbo
bash scripts/build-gts9wifi-bundle.sh
python3 scripts/verify-gts9wifi-bundle.py ../build/gts9wifi-bundle ../build/gts9wifi-kernel/out

# 5. microSD image (+ .zst and SHA256SUMS)
sudo bash scripts/build-gts9wifi-sd-image.sh

# 6. installer zip (recovery zip + Magisk module): loader, then the zip
bash scripts/build-gts9wifi-recovery-loader.sh
bash scripts/build-gts9wifi-installer-zip.sh v26.04-pre1
```

Outputs:

| Step | Output |
|---|---|
| kernel | `build/gts9wifi-kernel/out/{Image.gz,sm8550-samsung-gts9wifi.dtb,config,kernel.release,modules-root/}` |
| rootfs | `build/gts9wifi-rootfs/` |
| local packages | `build/gts9wifi-ultra/out/packages/{libssc,hexagonrpcd,iio-sensor-proxy,libcamera-gts9u,libspa-0.2-libcamera-gts9u,libfprint-2-2,qcom-va-driver}_*.deb` |
| fingerprint userspace | `build/gts9wifi-ultra/out/fingerprint/{gts9wifi-fingerprint-secure-owner,gts9wifi-binder-ctxmgr,liblog_capture.so,libvmmem_shim.so,libwakelock_shim.so,libgts9wifi-presented.so,Gts9wifiPresented-1.0.typelib}` |
| bundle | `build/gts9wifi-bundle/{boot,init_boot,vendor_boot,dtbo}.img`, `SHA256SUMS` |
| SD image | `build/gts9wifi-sd.img`, `.zst`, `.SHA256SUMS` |
| installer | `build/gts9wifi-installer/ubuntu-gts9wifi-<version>-installer.zip`, `.sha256` (test it without a tablet: [installer/README.md](../../installer/README.md)) |

None of these scripts write to a tablet or to any real block device.

## Changing the kernel

The kernel is built with `CONFIG_DEBUG_INFO_BTF_MODULES=y` and without
`CONFIG_MODULE_ALLOW_BTF_MISMATCH`, so a module is refused unless it was built
against the exact `vmlinux` that is running. **Never ship a new `Image.gz`
without the modules from the same build** (rebuilding only `Image.gz` once
left the tablet without Wi-Fi, because `ath11k` would no longer load).

To iterate on the existing tree (new patch in `kernel/patches-gts9wifi/`
applied by hand, driver edit, config change):

```sh
# kernel + every module in one make; --rootfs also refreshes the build rootfs
# and its initramfs, so the next bundle's vendor_boot matches
bash scripts/rebuild-gts9wifi-kernel-incremental.sh --rootfs
bash scripts/build-gts9wifi-bundle.sh
python3 -I scripts/verify-gts9wifi-bundle.py ../build/gts9wifi-bundle ../build/gts9wifi-kernel/out

# on a tablet that already runs Ubuntu: install the matching modules, then
# write boot.img (and vendor_boot.img) as described in INSTALL.md
bash scripts/install-gts9wifi-modules-live.sh \
    ../build/gts9wifi-kernel/out/modules-7.2.0-gts9wifi.tar.gz gts9wifi
```

The live install keeps the previous module tree as
`/usr/lib/modules/<release>.bak-<date>` and touches nothing else.

## What each step does

**Kernel.** Exports a pristine tree from the `v7.2` tag, runs the Fedora
port's `kernel/prepare.sh` (its 19 patches, the out-of-tree X710 drivers —
ANA38407 panel, FTS1BA90A touch, WEZ01 S Pen, SM5714/SM5440 charging, PS5169,
HI1337/DW9808 camera, EL721, K250A, SPU — and the board DTS), merges
`kernel/config/config-gts9wifi-ubuntu.fragment` (AppArmor, squashfs/snap,
overlayfs, netfilter), applies `kernel/patches-gts9wifi/0001`–`0022`, builds,
and refuses to finish if any X710 driver is missing from the result.

**Rootfs.** `mmdebstrap` of `resolute` (Ubuntu 26.04 LTS, GNOME 50 on Wayland,
`initramfs-tools` kept explicitly for Samsung ABL's legacy-LZ4 ramdisk) with
English, US keyboard and UTC by default (`GTS9WIFI_LOCALE`, `GTS9WIFI_KEYMAP`
and `GTS9WIFI_TZ` change them), then: local packages (sensors, cameras,
EL721 fingerprint, `qcom-va-driver` VA-API), kernel modules, device firmware,
an initramfs-tools hook that puts the GPU firmware into the initramfs, the
Fedora port's X710 services plus this port's device overlay (including
WirePlumber 0.5 camera rules and GNOME 50 extensions), Mozilla Firefox `.deb`,
Waydroid (`resolute`), GalaxyDeck, the Ubuntu → Android switch, and a test user.

**Bundle.** The layout the Fedora port validated: kernel with appended DTB in
`boot`, empty `init_boot`, full LZ4-legacy initramfs + DTB + cmdline in
`vendor_boot`, zero-page `dtbo`. `vbmeta` is not produced.

**SD image.** MBR, 512-byte sectors, `GTS9W_BOOT` (512 MiB ext4) and
`GTS9W_ROOT` (ext4, sized to the content + 3 GiB; grown on first boot).
