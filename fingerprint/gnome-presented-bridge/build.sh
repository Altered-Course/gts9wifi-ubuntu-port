#!/bin/sh
# Build inside the pinned Ubuntu Resolute (26.04) arm64 buildroot, never on the tablet.
set -eu
cd "$(dirname "$0")"

cc -std=c11 -fPIC -shared -Wall -Wextra -Werror \
  -Wl,-rpath,/usr/lib/aarch64-linux-gnu/mutter-18 \
  -o libgts9wifi-presented.so gts9wifi-presented-watcher.c \
  $(pkg-config --cflags --libs mutter-clutter-18)

GI_TYPELIB_PATH=/usr/lib/aarch64-linux-gnu/mutter-18 \
LD_LIBRARY_PATH=".:/usr/lib/aarch64-linux-gnu/mutter-18" \
g-ir-scanner --quiet --warn-all --namespace=Gts9wifiPresented --nsversion=1.0 \
  --identifier-prefix=Gts9wifi --symbol-prefix=gts9wifi \
  --library=gts9wifi-presented --library-path=. \
  --add-include-path=/usr/lib/aarch64-linux-gnu/mutter-18 \
  --include=Clutter-18 --pkg=mutter-clutter-18 --pkg=gobject-2.0 \
  --output=Gts9wifiPresented-1.0.gir \
  gts9wifi-presented-watcher.h gts9wifi-presented-watcher.c

g-ir-compiler --includedir=/usr/lib/aarch64-linux-gnu/mutter-18 \
  Gts9wifiPresented-1.0.gir -o Gts9wifiPresented-1.0.typelib
