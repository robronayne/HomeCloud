#!/bin/sh
# Builds Falco's kernel module for the kernel that this Pi is running, and loads it.
# It uses the compiler of the Pi, because a module has to be built with the same
# compiler as its kernel. A build takes about a minute and is kept until the kernel changes.
set -eu

DRIVER="$1"                      # For example 11.0.1+driver
KERNEL="$(uname -r)"
DIR=/var/lib/homecloud-falco     # On the Pi
MODULE="$DIR/falco-$DRIVER-$KERNEL.ko"
BUILD=/dev/shm/homecloud-falco   # In memory, to spare the microSD card
host() { chroot /host "$@"; }
say() { echo "{\"level\":\"$1\",\"message\":\"$2\"}"; }

loaded="$(cat /host/sys/module/falco/version 2>/dev/null || true)"
if [ "$loaded" = "$DRIVER" ]; then
  say info "Driver $DRIVER is already loaded"
  exit 0
fi

mkdir -p "/host$DIR"

# If a Pi restarted 3 times within an hour after loading the module, the module may be
# what crashes it. Leave it out, so that the Pi stays up. This tries again an hour later.
BOOT="$(cat /proc/sys/kernel/random/boot_id)"
NOW="$(date +%s)"
LOADS="/host$DIR/loads"
touch "$LOADS"
awk -v now="$NOW" 'now - $1 < 3600' "$LOADS" > "$LOADS.new" && mv "$LOADS.new" "$LOADS"
if [ "$(awk -v boot="$BOOT" '$2 != boot { print $2 }' "$LOADS" | sort -u | wc -l)" -ge 3 ]; then
  say error "This Pi restarted 3 times in the last hour after loading the driver. Not loading it"
  exit 1
fi

if [ ! -s "/host$MODULE" ]; then
  if [ ! -e "/host/lib/modules/$KERNEL/build/Makefile" ]; then
    say error "The headers of kernel $KERNEL are missing. Run: sudo apt install linux-headers-rpi-v8"
    exit 1
  fi
  # For example gcc-14
  CC="$(sed -n 's/^CONFIG_CC_VERSION_TEXT="\([^ ]*\) .*/\1/p' "/host/lib/modules/$KERNEL/build/.config" | sed 's/^aarch64-linux-gnu-//')"
  say info "Building driver $DRIVER for kernel $KERNEL with $CC"
  rm -rf "/host$BUILD"
  mkdir -p "/host$BUILD"
  trap 'rm -rf "/host$BUILD"' EXIT
  tar xzf /driver/driver.tgz -C "/host$BUILD"
  if ! host nice -n 15 make -s -j2 -C "$BUILD/falco-$DRIVER" "CC=$CC" "KERNELDIR=/lib/modules/$KERNEL/build" > "/host$BUILD/log" 2>&1; then
    tail -n 20 "/host$BUILD/log"
    say error "The driver could not be built"
    exit 1
  fi
  # Builds for older kernels and drivers are no longer needed
  rm -f "/host$DIR"/*.ko
  cp "/host$BUILD/falco-$DRIVER/falco.ko" "/host$MODULE.new"
  sync
  mv "/host$MODULE.new" "/host$MODULE"
fi

if [ -n "$loaded" ]; then
  say info "Removing driver $loaded"
  host rmmod falco
fi
echo "$NOW $BOOT" >> "$LOADS"
sync
host insmod "$MODULE"
say info "Loaded driver $DRIVER for kernel $KERNEL"
