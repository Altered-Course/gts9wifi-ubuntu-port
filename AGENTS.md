# Agent instructions (`gts9wifi` — Ubuntu 26.04 LTS)

## Project scope

This repository builds **Ubuntu 26.04 LTS (`resolute`) arm64** with **GNOME 50 on Wayland** and **Linux 7.2.0** for the **Samsung Galaxy Tab S9 Wi-Fi (`SM-X710`, `gts9wifi`, Snapdragon 8 Gen 2 / `sm8550`)**, dual-booted alongside Android (One UI) with Ubuntu rootfs on either a **microSD card** or **USB drive**.

> **Note:** Legacy files referencing `SM-X910` / `gts9uwifi` / Ubuntu `24.04` (`noble`) remain in parts of `docs/`, `packaging/ubuntu-gts9u-*`, and `scripts/build-libfprint-el721.sh` as upstream reference provenance. Active development for the `SM-X710` Ubuntu 26.04 port happens on branch **`ubuntu-26.04`**.

### Repository layout

- `device/`: overlay files installed directly onto the tablet rootfs (systemd units/drop-ins, udev rules, sysctl/tmpfiles, GTK/Firefox/Chromium configs, `gts9wifi-doctor`, GNOME 50 extensions).
- `kernel/`: SM8550 / `gts9wifi` kernel config fragments, DTS, drivers, and patches.
- `dualboot/`: Android ↔ Ubuntu switchers (`ubuntu-to-android`, `gts9wifi-to-android`) and Magisk/recovery helpers.
- `fingerprint/`: active Ubuntu 26.04 (`resolute`) `libfprint-2-2` EL721 + QTEE/QCBOR build (`fingerprint/build-libfprint-el721.sh`).
- `packaging/`: standalone manual package build scripts & patches (`turnip`, `gamescope`, `chiaki-ng`, `qcom-va-driver`, `gyropad`, `sensors`, `cameras`, `steam`).
- `scripts/`: image builders, live updater (`scripts/apply-device-updates.sh`), optional extras (`scripts/install-tablet-extras.sh`, `scripts/install-tabula-osk.sh`), and drive flasher (`scripts/write-ubuntu-drive.sh`).
- `tests/`: Python `unittest` suites covering `gts9wifi-doctor`, `apply-device-updates.sh`, tablet services, panel cold-boot recovery, and USB/SD storage safety.
- `.github/workflows/`: fast `ci-checks.yml` plus manual/release ARM64 build workflows (`build-ubuntu-26.04.yml`, `turnip.yml`, `gamescope.yml`, `chiaki-ng.yml`, `orangefox.yml`, `publish-release.yml`).
- `work/` and `artifacts/`: generated/temporary build outputs, never source of truth.

## Git & security rules

- **Branch & remotes:**
  - Active branch: `ubuntu-26.04`.
  - Push **only** to `fork` (`Altered-Course/gts9wifi-ubuntu-port`). **Never push to upstream `origin` (`ygecesefa/gts9wifi-ubuntu-port`)** unless explicitly instructed.
- **No proprietary blobs:** Never commit or upload proprietary Samsung/Qualcomm firmware, TrustZone apps, modem/DSP binaries, or personal device calibration/biometric data.
- **No secrets or hardcoded hosts:** Never store passwords, SSH keys, static user IPs, account names, UIDs, or machine-specific paths in shipped code, docs, or logs.
- **Clean git hygiene:** Run `git status` before editing; preserve unrelated tracked/untracked work; never reset or discard user changes without asking.

## Engineering method

1. Check current code and recent commits first — newer evidence supersedes historical entries in `docs/porting-log.md`.
2. Distinguish **measured/observed facts**, **hypotheses**, **simulated/unit-test results**, **owner-confirmed tablet behavior**, and **pending physical checks**. Compilation or package installation is not physical hardware validation.
3. Keep fixes minimal, generic, and at the responsible layer. Do not bump foundational components (kernel series, Ubuntu release, ABI-sensitive libraries) incidentally while fixing an unrelated bug.
4. Every live-tablet fix must reach **both**:
   - **Clean image builds** (`device/` + `scripts/build-gts9wifi-rootfs.sh`), and
   - **Existing tablets** via `scripts/apply-device-updates.sh` (keep `FILES=()` and post-install hooks in sync, and add/update unit tests in `tests/test_apply_device_updates.py`).

## Hardware, storage & boot invariants

### Android boot v4 layout (`SM-X710`)
- `boot`: Linux kernel (`Image.gz` + appended DTB when `APPEND_DTB_TO_KERNEL=1`).
- `init_boot`: legacy-LZ4 initramfs (must stay within the `init_boot` partition size budget).
- `vendor_boot`: DTB, kernel cmdline, and vendor ramdisk (`DISABLE_RUNTIME_DTBO=1`).
- Kernel image and signed out-of-tree/in-tree modules must come from the exact same build (matching vermagic, config, signing key, and symbol CRCs).
- DTS changes require updating `vendor_boot`, not only the appended DTB.
- **Never touch** `vbmeta`, `super`, `efs`, `persist`, `modem`, PIT, or calibration partitions during ordinary fixes.

### USB & microSD rootfs safety
- The tablet may boot Ubuntu from either microSD (`mmcblk*`) or a USB drive (`sd*`).
- Always match internal Android UFS partitions via `/dev/disk/by-partlabel/` or the UFS host controller (`ufshc`), **never** by hardcoded `/dev/sda` / `/dev/sdb` names.
- When booted from USB, `gts9wifi-usb-gadget` must skip peripheral gadget binding and USB storage autosuspend (`71-gts9wifi-mmc-readahead.rules` + `90-gts9wifi-hide-android.rules` enforce this).
- Avoid unnecessary disk writes (USB/SD flash wear & stall sensitivity): prefer `/tmp` RAM caches (`90-gts9wifi` Chromium policy, Firefox policy), `noatime,lazytime`, and `Nice=19` / `IOSchedulingClass=idle` for indexers (`localsearch-3`).

### Graphics & Wayland (`Adreno 740` / Turnip / GNOME 50)
- System Mesa handles desktop, GTK, camera soft-ISP, and video; newer Turnip (`packaging/turnip/build-turnip.sh`) installs side-by-side under `/usr/lib/gts9wifi-turnip` for Steam/Proton without replacing system Mesa.
- `device/etc/environment.d/61-gts9wifi-gsk.conf` sets `TU_DEBUG=flushall` for GTK4 Vulkan stability, while `device/etc/chromium.d/90-gts9wifi` unsets `TU_DEBUG` for Chromium so browser GPU rendering runs at full speed.
- GTK3 CSD shadows (`device/etc/skel/.config/gtk-3.0/gtk.css`) are replaced with a 1 px border to avoid software-blurred resize lag.

## Manually-built package policy

Before updating any pinned upstream package in `packaging/`, `scripts/build-*-packages.sh`, or `fingerprint/`:

1. Verify upstream checksums/commits and test-apply **every** local patch cleanly against the target version (compile-check patched files when feasible).
2. Keep Ubuntu 26.04 (`resolute`) ABI-coupled packages aligned with the archive:
   - **`PipeWire SPA`** (`scripts/build-camera-packages.sh`): must match Ubuntu 26.04's `libpipewire-0.3` (`1.6.2`).
   - **`libcamera`** (`scripts/build-camera-packages.sh`): do not jump SONAMEs (e.g., `0.7` → `0.8`) without rebuilding PipeWire and re-verifying all SM8550/HI1337/softisp patches.
   - **`libfprint-2-2`** (`fingerprint/build-libfprint-el721.sh`): must match Ubuntu 26.04 `fprintd` ABI and the EL721 platform driver.
3. Custom `.deb` versions must always sort strictly newer than the Ubuntu archive version they override (and be pinned in `/etc/apt/preferences.d/` where appropriate).
4. Remember that editing a build script updates the recipe only; actual arm64 binaries (`.deb`, `.tar.zst`, `.flatpak`) are built via the corresponding GitHub Actions `workflow_dispatch` workflow on `ubuntu-26.04-arm` runners or natively on the tablet.

## Required checks before pushing

Run all relevant checks locally (mirrors `.github/workflows/ci-checks.yml`):

```sh
git diff --check
bash -n <changed-shell-scripts>
python3 -B -m py_compile <changed-python-files>
node --check device/usr/share/gnome-shell/extensions/*/*.js   # if extensions changed
python3 -B -m unittest discover -s tests -v
```

For fingerprint extension JS changes, also run:

```sh
node --test scripts/test-fingerprint-*.mjs
```

After pushing to `fork ubuntu-26.04`, verify the `CI checks` workflow run for the exact pushed 40-char commit SHA completes with `success`.

## Safe live-tablet deployment

Obtain explicit user approval before writing partitions, restarting GDM/closing a graphical session, or rebooting a live tablet. When deploying to a tablet over SSH:

- Verify device model, hostname, and SSH host key (DHCP IPs change across reboots).
- For partition writes, take a hash-verified backup first, write synchronously, read back and compare hashes, update Ubuntu's saved dual-boot image if boot changed, and leave Android's saved boot backup untouched.
- After applying device updates on the tablet, run `gts9wifi-doctor` to verify system health.
