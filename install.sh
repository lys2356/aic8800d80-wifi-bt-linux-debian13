#!/bin/bash
#
# install.sh - AIC8800D80 (88M80) WiFi+BT dongle fix for Linux
#
# Applies driver patches, rebuilds the DKMS module, installs the mode
# switch script, systemd service, and udev rule.
#
# Must be run as root.

set -euo pipefail

DKMS_SRC="/usr/src/aic8800-1.0.0"
DKMS_NAME="aic8800"
DKMS_VER="1.0.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: This script must be run as root (sudo)."
    exit 1
fi

if [[ ! -d "$DKMS_SRC" ]]; then
    echo "[pre] $DKMS_SRC not found, bootstrapping from dkms-source/ ..."
    bash "$SCRIPT_DIR/dkms-source/install.sh"
fi

[[ -d "$DKMS_SRC" ]] || { echo "ERROR: DKMS source missing at $DKMS_SRC"; exit 1; }

echo "=== AIC8800D80 WiFi+BT Fix Installer ==="
echo ""

# ---------------------------------------------------------------
# Step 1: Apply driver patches
# ---------------------------------------------------------------
echo "[1/5] Applying driver patches to $DKMS_SRC ..."

for patch in "$SCRIPT_DIR"/patches/*.patch; do
    patchname="$(basename "$patch")"
    echo "  Applying $patchname ..."
    if ! patch -p1 -d "$DKMS_SRC" --forward --dry-run < "$patch" > /dev/null 2>&1; then
        echo "  -> Already applied or conflict, skipping $patchname"
    else
        patch -p1 -d "$DKMS_SRC" --forward < "$patch"
    fi
done

echo "  Patches applied."
echo ""

# ---------------------------------------------------------------
# Step 2: Rebuild DKMS module
# ---------------------------------------------------------------
echo "[2/5] Rebuilding DKMS module ..."

KERNEL_VER="$(uname -r)"

# Remove old build if present
dkms remove "$DKMS_NAME/$DKMS_VER" -k "$KERNEL_VER" 2>/dev/null || true

dkms build "$DKMS_NAME/$DKMS_VER" -k "$KERNEL_VER"
dkms install "$DKMS_NAME/$DKMS_VER" -k "$KERNEL_VER"

echo "  DKMS module rebuilt and installed."
echo ""

# ---------------------------------------------------------------
# Step 3: Install mode switch script
# ---------------------------------------------------------------
echo "[3/5] Installing mode switch script ..."

install -m 755 "$SCRIPT_DIR/aic8800-modeswitch.sh" \
    "/usr/local/bin/aic8800-modeswitch"

echo "  Installed /usr/local/bin/aic8800-modeswitch"
echo ""

# ---------------------------------------------------------------
# Step 4: Install systemd service
# ---------------------------------------------------------------
echo "[4/5] Installing systemd service ..."

install -m 644 "$SCRIPT_DIR/config/aic8800-modeswitch@.service" \
    "/etc/systemd/system/aic8800-modeswitch@.service"

systemctl daemon-reload

echo "  Installed /etc/systemd/system/aic8800-modeswitch@.service"
echo ""

# ---------------------------------------------------------------
# Step 5: Install udev rule and reload
# ---------------------------------------------------------------
echo "[5/5] Installing udev rule ..."

install -m 644 "$SCRIPT_DIR/config/40-aic8800-modeswitch.rules" \
    "/etc/udev/rules.d/40-aic8800-modeswitch.rules"

udevadm control --reload-rules

echo "  Installed /etc/udev/rules.d/40-aic8800-modeswitch.rules"
echo "  Udev rules reloaded."
echo ""

# ---------------------------------------------------------------
# Done
# ---------------------------------------------------------------
echo "=== Installation complete ==="
echo ""
echo "Unplug and re-plug the dongle. It should now:"
echo "  1. Auto-switch from 1111:1111 to a69c:8d80 (then a69c:8d81)"
echo "  2. Load WiFi firmware (fmacfw_8800d80_h_u02.bin - combo variant)"
echo "  3. Load BT firmware and register an HCI device"
echo ""
echo "Verify with:"
echo "  lsusb | grep -i a69c"
echo "  ip link          (look for wlan interface)"
echo "  hciconfig -a     (look for hci device)"
echo "  dmesg | tail -40 (check for errors)"
