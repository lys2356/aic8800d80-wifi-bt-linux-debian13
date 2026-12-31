#!/bin/bash
#
# build.sh - Build a prebuilt .deb for the AIC8800D80 WiFi+BT driver
#
# Usage:
#   ./deb/build.sh [KVER]
#
# KVER defaults to `uname -r` (or $KVER if set). Kernel headers for KVER
# must be installed at /lib/modules/<KVER>/build. The resulting package is
# written to dist/aic8800-d80-kmod-<KVER>_<version>_<arch>.deb and installs
# without DKMS, compiler or kernel headers.
#
# Does not need root: dpkg-deb --root-owner-group sets root ownership.

set -euo pipefail
umask 022

PKG_VERSION="1.0.0"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$REPO_DIR/deb/build"
DIST_DIR="$REPO_DIR/dist"

KVER="${1:-${KVER:-$(uname -r)}}"
KARCH="$(dpkg --print-architecture)"
KDIR="/lib/modules/$KVER/build"

if [[ ! -d "$KDIR" ]]; then
    echo "ERROR: kernel headers not found: $KDIR" >&2
    echo "       install linux-headers-$KVER or pass the target KVER" >&2
    exit 1
fi

PKG_NAME="aic8800-d80-kmod-$KVER"
PKG_DIR="$BUILD_DIR/pkgroot"
SRC_DIR="$BUILD_DIR/src"
LOG="$BUILD_DIR/make.log"
KEEP=0

# Keep temporary files (patch, gcc, kbuild) inside the build directory so
# the build also works where /tmp is not writable.
TMPDIR="$BUILD_DIR/tmp"
export TMPDIR

cleanup() {
    if [[ $KEEP -eq 0 ]]; then
        rm -rf "$BUILD_DIR"
    fi
}
trap cleanup EXIT

MODINFO="$(command -v modinfo || echo /usr/sbin/modinfo)"

echo "=== Building $PKG_NAME $PKG_VERSION ($KARCH) ==="

# ---------------------------------------------------------------
# Step 1: Prepare a private copy of the driver source and apply patches
# ---------------------------------------------------------------
echo "[1/4] Preparing driver source ..."
rm -rf "$BUILD_DIR"
mkdir -p "$SRC_DIR/drivers" "$PKG_DIR/DEBIAN" "$TMPDIR"
cp -a "$REPO_DIR/dkms-source/drivers/aic8800" "$SRC_DIR/drivers/aic8800"

for patch in "$REPO_DIR"/patches/*.patch; do
    [[ -e "$patch" ]] || continue
    patchname="$(basename "$patch")"
    if patch_out="$(patch -p1 -d "$SRC_DIR" --forward --batch --no-backup-if-mismatch < "$patch" 2>&1)"; then
        echo "  applying $patchname"
    elif grep -q 'previously applied' <<<"$patch_out"; then
        echo "  skipping $patchname (already applied)"
    else
        KEEP=1
        echo "ERROR: failed to apply $patchname:" >&2
        echo "$patch_out" >&2
        exit 1
    fi
done

# ---------------------------------------------------------------
# Step 2: Build the kernel modules against the target kernel
# ---------------------------------------------------------------
echo "[2/4] Building kernel modules for $KVER ..."
if ! make -C "$SRC_DIR/drivers/aic8800" KVER="$KVER" KDIR="$KDIR" > "$LOG" 2>&1; then
    KEEP=1
    echo "ERROR: kernel module build failed. Last lines of $LOG:" >&2
    tail -n 60 "$LOG" >&2
    exit 1
fi

MODULES=(
    "$SRC_DIR/drivers/aic8800/aic8800_fdrv/aic8800_fdrv.ko"
    "$SRC_DIR/drivers/aic8800/aic_load_fw/aic_load_fw.ko"
)

for mod in "${MODULES[@]}"; do
    if [[ ! -f "$mod" ]]; then
        KEEP=1
        echo "ERROR: expected module not found: $mod" >&2
        exit 1
    fi
    if [[ -x "$MODINFO" ]]; then
        vermagic="$("$MODINFO" -F vermagic "$mod" 2>/dev/null || true)"
        if [[ "$vermagic" != "$KVER"* ]]; then
            KEEP=1
            echo "ERROR: vermagic mismatch for $(basename "$mod"):" >&2
            echo "       got '$vermagic', expected '$KVER ...'" >&2
            exit 1
        fi
    fi
done

# ---------------------------------------------------------------
# Step 3: Assemble package files
# ---------------------------------------------------------------
echo "[3/4] Assembling package files ..."

MOD_DEST="$PKG_DIR/usr/lib/modules/$KVER/updates/aic8800"
FW_DEST="$PKG_DIR/usr/lib/firmware/aic8800D80"
install -d "$MOD_DEST" "$FW_DEST" \
    "$PKG_DIR/usr/bin" \
    "$PKG_DIR/usr/lib/systemd/system" \
    "$PKG_DIR/usr/lib/udev/rules.d" \
    "$PKG_DIR/etc/depmod.d"

for mod in "${MODULES[@]}"; do
    # Match DKMS output: drop debug info (the kernel headers enable it).
    if command -v strip >/dev/null 2>&1; then
        strip --strip-debug "$mod"
    fi
    xz -9 -c --check=crc32 "$mod" > "$MOD_DEST/$(basename "$mod").xz"
done
chmod 644 "$MOD_DEST"/*.ko.xz

cp -a "$REPO_DIR/dkms-source/fw/aic8800D80/." "$FW_DEST/"
chmod -R u=rwX,go=rX "$FW_DEST"

install -m 755 "$REPO_DIR/aic8800-modeswitch.sh" \
    "$PKG_DIR/usr/bin/aic8800-modeswitch"
install -m 644 "$REPO_DIR/config/40-aic8800-modeswitch.rules" \
    "$PKG_DIR/usr/lib/udev/rules.d/40-aic8800-modeswitch.rules"
sed 's|/usr/local/bin/aic8800-modeswitch|/usr/bin/aic8800-modeswitch|' \
    "$REPO_DIR/config/aic8800-modeswitch@.service" \
    > "$PKG_DIR/usr/lib/systemd/system/aic8800-modeswitch@.service"
chmod 644 "$PKG_DIR/usr/lib/systemd/system/aic8800-modeswitch@.service"

# Ensure depmod picks the packaged modules over any DKMS-built copy for
# this kernel version only; other kernels are unaffected.
sed "s/@KVER@/$KVER/g" > "$PKG_DIR/etc/depmod.d/aic8800.conf" <<'EOF'
# aic8800 modules shipped by aic8800-d80-kmod-@KVER@ take precedence
# over a DKMS-built copy for this kernel.
override aic8800_fdrv @KVER@ updates/aic8800
override aic_load_fw @KVER@ updates/aic8800
EOF
chmod 644 "$PKG_DIR/etc/depmod.d/aic8800.conf"

# ---------------------------------------------------------------
# Step 4: Write control info and maintainer scripts, build the deb
# ---------------------------------------------------------------
echo "[4/4] Building package ..."

generate_maintainer_script() {
    local name="$1"
    sed "s/@KVER@/$KVER/g" > "$PKG_DIR/DEBIAN/$name"
    chmod 755 "$PKG_DIR/DEBIAN/$name"
}

generate_maintainer_script postinst <<'EOF'
#!/bin/sh
set -e

KVER="@KVER@"

case "$1" in
    configure)
        if [ -d "/usr/lib/modules/$KVER" ]; then
            depmod "$KVER" || true
        fi
        if [ -d /run/systemd/system ]; then
            systemctl daemon-reload || true
        fi
        if command -v udevadm >/dev/null 2>&1; then
            udevadm control --reload-rules || true
        fi
        if [ "$(uname -r)" = "$KVER" ] && ! lsmod | grep -q '^aic8800_fdrv[[:space:]]'; then
            modprobe -q aic_load_fw || true
            modprobe -q aic8800_fdrv || true
        fi
        ;;
esac

exit 0
EOF

generate_maintainer_script prerm <<'EOF'
#!/bin/sh
set -e

KVER="@KVER@"

case "$1" in
    remove|upgrade)
        if [ "$(uname -r)" = "$KVER" ]; then
            modprobe -r aic8800_fdrv 2>/dev/null || true
            modprobe -r aic_load_fw 2>/dev/null || true
        fi
        ;;
esac

exit 0
EOF

generate_maintainer_script postrm <<'EOF'
#!/bin/sh
set -e

KVER="@KVER@"

case "$1" in
    remove|purge|upgrade)
        if [ -d "/usr/lib/modules/$KVER" ]; then
            depmod "$KVER" || true
        fi
        ;;
esac

exit 0
EOF

INSTALLED_SIZE="$(du -sk --exclude=DEBIAN "$PKG_DIR" | cut -f1)"

cat > "$PKG_DIR/DEBIAN/control" <<EOF
Package: $PKG_NAME
Version: $PKG_VERSION
Section: misc
Priority: optional
Architecture: $KARCH
Maintainer: ysliu <ysliu@loong.is>
Depends: usb-modeswitch, kmod
Installed-Size: $INSTALLED_SIZE
Description: AIC8800D80 (88M80) USB WiFi+BT driver for Linux $KVER
 Prebuilt aic8800_fdrv and aic_load_fw kernel modules for $KVER, the
 aic8800D80 firmware files and the USB mode-switch helper (script, udev
 rule, systemd service). No DKMS or compiler is needed to install;
 rebuild this package for each new kernel version.
EOF
chmod 644 "$PKG_DIR/DEBIAN/control"

mkdir -p "$DIST_DIR"
DEB="$DIST_DIR/${PKG_NAME}_${PKG_VERSION}_${KARCH}.deb"
dpkg-deb --root-owner-group --build "$PKG_DIR" "$DEB"

echo ""
echo "Built: $DEB"
echo "Install with:"
echo "  sudo dpkg -i \"$DEB\""
echo "  # or: sudo apt install \"$DEB\""
