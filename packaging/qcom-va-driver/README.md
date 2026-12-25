# qcom-va-driver (VA-API bridge for Qualcomm Iris VPU)

Provides `/usr/lib/aarch64-linux-gnu/dri/qcom_drv_video.so` and the
auto-discovered `msm_drv_video.so` symlink from
[radxa-pkg/qcom-va-driver](https://github.com/radxa-pkg/qcom-va-driver) (MIT).

Combined with `kernel/patches-gts9wifi/0022-media-iris-vaapi-decode-order-and-buffers.patch`,
this exposes Qualcomm `qcom-iris` (`/dev/video17`) over standard VA-API on
Ubuntu 26.04 (`resolute`) without needing a patched system FFmpeg:

- **Firefox** (`.deb`, default RDD sandbox): H.264, HEVC, VP9, and **AV1** hardware decode
  (`media.ffmpeg.vaapi.enabled=true`).
- **Chromium** (native `.deb`, not confined Snap): zero-copy
  VA-API hardware decode via `device/etc/chromium.d/90-gts9wifi`.
- **GStreamer** (Showtime, WebKitGTK, etc.): `vaav1dec`, `vavp9dec`, `vah264dec`, `vah265dec`
  automatically enabled by `GST_VA_ALL_DRIVERS=1` (`device/etc/environment.d/60-gts9wifi-vaapi.conf`).

> Note: SM8550 (`VPU30`) silicon supports hardware AV1 **decode** only; hardware encoding
> is H.264 and HEVC only.

## Build `.deb` for the image (arm64 host)

```sh
sudo UBUNTU_WORKDIR=$PWD/../build/gts9wifi-ultra \
    bash packaging/qcom-va-driver/build-qcom-va-driver.sh
# -> ../build/gts9wifi-ultra/out/packages/qcom-va-driver_*_arm64.deb
```

## Build and install directly on a running tablet

```sh
bash packaging/qcom-va-driver/build-qcom-va-driver.sh --install
vainfo --display drm --device /dev/dri/renderD128
```
