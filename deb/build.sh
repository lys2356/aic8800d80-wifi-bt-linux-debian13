#!/bin/bash
#
# build.sh - Build a DKMS source .deb for the AIC8800D80 WiFi+BT driver
#
# Usage:
#   ./deb/build.sh [VERSION]
#
# VERSION defaults to $PKG_VERSION or 1.0.0. The package ships the patched
# driver source, dkms.conf, firmware and the mode-switch helper as
# Architecture: all. DKMS builds aic8800_fdrv and aic_load_fw against the
# installed kernel headers on install and rebuilds them on kernel updates,
# so the same .deb covers all 6.12.x kernels within Debian 13.
#
# Does not need root: dpkg-deb --root-owner-group sets root ownership.

set -euo pipefail
umask 022

PKG_VERSION="${1:-${PKG_VERSION:-1.0.0}}"
if [[ ! "$PKG_VERSION" =~ ^[0-9][A-Za-z0-9.+~-]*$ ]]; then
    echo "ERROR: invalid package version '$PKG_VERSION' (must start with a digit)" >&2
    exit 1
fi

PKG_NAME="aic8800-d80-dkms"
DKMS_NAME="aic8800-d80"
DKMS_VERSION="$PKG_VERSION"
DKMS_SRC_DIR="/usr/src/${DKMS_NAME}-${DKMS_VERSION}"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$REPO_DIR/deb/build"
DIST_DIR="$REPO_DIR/dist"

PKG_DIR="$BUILD_DIR/pkgroot"
SRC_DIR="$BUILD_DIR/src"
KEEP=0

# Keep temporary files (patch etc.) inside the build directory so the build
# also works where /tmp is not writable.
TMPDIR="$BUILD_DIR/tmp"
export TMPDIR

cleanup() {
    if [[ $KEEP -eq 0 ]]; then
        rm -rf "$BUILD_DIR"
    fi
}
trap cleanup EXIT

echo "=== Building $PKG_NAME $PKG_VERSION (all) ==="

# ---------------------------------------------------------------
# Step 1: Prepare a private copy of the driver source and apply patches,
# then generate dkms.conf for the package version
# ---------------------------------------------------------------
echo "[1/3] Preparing driver source ..."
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

sed "s/@DKMS_NAME@/$DKMS_NAME/g; s/@DKMS_VERSION@/$DKMS_VERSION/g" > "$SRC_DIR/dkms.conf" <<'EOF'
PACKAGE_NAME="@DKMS_NAME@"
PACKAGE_VERSION="@DKMS_VERSION@"
MAKE="make -C drivers/aic8800 KVER=$kernelver KDIR=/lib/modules/$kernelver/build"
CLEAN="make -C drivers/aic8800 clean"

# Main module (aic8800_fdrv)
BUILT_MODULE_NAME[0]="aic8800_fdrv"
BUILT_MODULE_LOCATION[0]="drivers/aic8800/aic8800_fdrv"
DEST_MODULE_LOCATION[0]="/updates/dkms"

# Firmware loading module (aic_load_fw)
BUILT_MODULE_NAME[1]="aic_load_fw"
BUILT_MODULE_LOCATION[1]="drivers/aic8800/aic_load_fw"
DEST_MODULE_LOCATION[1]="/updates/dkms"

AUTOINSTALL="yes"
EOF
chmod 644 "$SRC_DIR/dkms.conf"

# ---------------------------------------------------------------
# Step 2: Assemble package files
# ---------------------------------------------------------------
echo "[2/3] Assembling package files ..."

install -d \
    "$PKG_DIR$DKMS_SRC_DIR" \
    "$PKG_DIR/usr/lib/firmware/aic8800D80" \
    "$PKG_DIR/usr/bin" \
    "$PKG_DIR/usr/lib/systemd/system" \
    "$PKG_DIR/usr/lib/udev/rules.d"

cp -a "$SRC_DIR/." "$PKG_DIR$DKMS_SRC_DIR/"
chmod -R u=rwX,go=rX "$PKG_DIR$DKMS_SRC_DIR"

cp -a "$REPO_DIR/dkms-source/fw/aic8800D80/." "$PKG_DIR/usr/lib/firmware/aic8800D80/"
chmod -R u=rwX,go=rX "$PKG_DIR/usr/lib/firmware/aic8800D80"

install -m 755 "$REPO_DIR/aic8800-modeswitch.sh" \
    "$PKG_DIR/usr/bin/aic8800-modeswitch"
install -m 644 "$REPO_DIR/config/40-aic8800-modeswitch.rules" \
    "$PKG_DIR/usr/lib/udev/rules.d/40-aic8800-modeswitch.rules"
sed 's|/usr/local/bin/aic8800-modeswitch|/usr/bin/aic8800-modeswitch|' \
    "$REPO_DIR/config/aic8800-modeswitch@.service" \
    > "$PKG_DIR/usr/lib/systemd/system/aic8800-modeswitch@.service"
chmod 644 "$PKG_DIR/usr/lib/systemd/system/aic8800-modeswitch@.service"

# ---------------------------------------------------------------
# Step 3: Write control info and maintainer scripts, build the deb
# ---------------------------------------------------------------
echo "[3/3] Building package ..."

generate_maintainer_script() {
    local name="$1"
    sed "s/@DKMS_NAME@/$DKMS_NAME/g; s/@DKMS_VERSION@/$DKMS_VERSION/g" > "$PKG_DIR/DEBIAN/$name"
    chmod 755 "$PKG_DIR/DEBIAN/$name"
}

generate_maintainer_script postinst <<'EOF'
#!/bin/sh
set -e

NAME="@DKMS_NAME@"
VERSION="@DKMS_VERSION@"

case "$1" in
    configure)
        if command -v dkms >/dev/null 2>&1; then
            echo "aic8800-d80-dkms: registering DKMS source $NAME/$VERSION"
            dkms add -m "$NAME" -v "$VERSION" >/dev/null 2>&1 || true
            for build in /lib/modules/*/build; do
                [ -e "$build" ] || continue
                kver="$(basename "$(dirname "$build")")"
                echo "aic8800-d80-dkms: compiling kernel modules for $kver (may take a minute, log: /var/lib/dkms/$NAME/$VERSION/build/make.log)"
                if ! dkms --verbose install -m "$NAME" -v "$VERSION" -k "$kver"; then
                    echo "aic8800-d80-dkms: DKMS build failed for $kver (install linux-headers-$kver and run 'dkms autoinstall')" >&2
                fi
            done
        fi
        if [ -d /run/systemd/system ]; then
            systemctl daemon-reload || true
        fi
        if command -v udevadm >/dev/null 2>&1; then
            udevadm control --reload-rules || true
        fi
        if ! lsmod | grep -q '^aic8800_fdrv[[:space:]]'; then
            modprobe -q aic_load_fw || true
            modprobe -q aic8800_fdrv || true
        fi
        # When the interface appears while wpa_supplicant is already running,
        # nl80211 init fails and wpa_supplicant falls back to WEXT, which the
        # driver does not support (association then fails). Restart it so the
        # interface is (re)initialized through nl80211.
        if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
            echo "aic8800-d80-dkms: restarting wpa_supplicant if running (nl80211 re-init)"
            systemctl try-restart wpa_supplicant || true
        fi
        ;;
esac

exit 0
EOF

generate_maintainer_script prerm <<'EOF'
#!/bin/sh
set -e

NAME="@DKMS_NAME@"
VERSION="@DKMS_VERSION@"

case "$1" in
    remove)
        modprobe -r aic8800_fdrv 2>/dev/null || true
        modprobe -r aic_load_fw 2>/dev/null || true
        if command -v dkms >/dev/null 2>&1; then
            dkms remove -m "$NAME" -v "$VERSION" --all >/dev/null 2>&1 || true
        fi
        ;;
    upgrade)
        if command -v dkms >/dev/null 2>&1; then
            dkms remove -m "$NAME" -v "$VERSION" --all >/dev/null 2>&1 || true
        fi
        ;;
esac

exit 0
EOF

generate_maintainer_script postrm <<'EOF'
#!/bin/sh
set -e

NAME="@DKMS_NAME@"
VERSION="@DKMS_VERSION@"

case "$1" in
    remove|purge)
        if command -v dkms >/dev/null 2>&1; then
            dkms remove -m "$NAME" -v "$VERSION" --all >/dev/null 2>&1 || true
        fi
        depmod -a 2>/dev/null || true
        if [ -d /run/systemd/system ]; then
            systemctl daemon-reload || true
        fi
        if command -v udevadm >/dev/null 2>&1; then
            udevadm control --reload-rules || true
        fi
        ;;
esac

exit 0
EOF

INSTALLED_SIZE="$(du -sk --exclude=DEBIAN "$PKG_DIR" | cut -f1)"

cat > "$PKG_DIR/DEBIAN/control" <<EOF
Package: $PKG_NAME
Version: $PKG_VERSION
Section: kernel
Priority: optional
Architecture: all
Maintainer: ysliu <ysliu@loong.is>
Depends: dkms, build-essential, usb-modeswitch, kmod
Recommends: linux-headers-amd64
Installed-Size: $INSTALLED_SIZE
Description: AIC8800D80 (88M80) USB WiFi+BT driver (DKMS source)
 Ships the patched aic8800 driver source (aic8800_fdrv and aic_load_fw),
 the aic8800D80 firmware files and the USB mode-switch helper (script,
 udev rule, systemd service). DKMS builds the kernel modules against the
 installed kernel headers and rebuilds them automatically on kernel
 updates, covering all 6.12.x kernels within Debian 13.
EOF
chmod 644 "$PKG_DIR/DEBIAN/control"

mkdir -p "$DIST_DIR"
DEB="$DIST_DIR/${PKG_NAME}_${PKG_VERSION}_all.deb"
dpkg-deb --root-owner-group --build "$PKG_DIR" "$DEB"

echo ""
echo "Built: $DEB"
echo "Install with:"
echo "  sudo apt install \"$DEB\""
echo "  # or: sudo dpkg -i \"$DEB\""
echo "Note: requires dkms, build-essential and linux-headers for the running kernel."
