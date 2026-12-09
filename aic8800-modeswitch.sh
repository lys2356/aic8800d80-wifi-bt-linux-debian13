#!/bin/bash
# AIC8800 USB mode switch: storage (1111:1111) -> WiFi+BT (a69c:8d80 -> 8d81)
# Requires dual SCSI vendor commands: f3 first, then f2
#
# usb_modeswitch sometimes fails with "error -1" when usb-storage holds the
# device. The f3 command still reaches the device despite the error, but the
# device needs a USB rebind to complete the switch. This script handles both
# the normal and error cases.

set -euo pipefail

MSG1="555342438765432100000000000010fd0000000000000000000000000000f3"
MSG2="555342438765432100000000000010fd0000000000000000000000000000f2"

# usb_modeswitch lives in /usr/bin on Arch and /usr/sbin on Debian
USB_MODESWITCH="$(command -v usb_modeswitch || echo /usr/sbin/usb_modeswitch)"
if [ ! -x "$USB_MODESWITCH" ]; then
    echo "aic8800-modeswitch: usb_modeswitch not found" >&2
    exit 0
fi

# Find the sysfs device path for 1111:1111
find_device() {
    for dev in /sys/bus/usb/devices/[0-9]*-[0-9]*; do
        [ -f "$dev/idVendor" ] || continue
        vendor=$(cat "$dev/idVendor" 2>/dev/null) || continue
        product=$(cat "$dev/idProduct" 2>/dev/null) || continue
        if [ "$vendor" = "1111" ] && [ "$product" = "1111" ]; then
            echo "$dev"
            return 0
        fi
    done
    return 1
}

# Unbind any driver from the device's interface
unbind_interface() {
    local dev="$1"
    local devname=$(basename "$dev")
    local iface="${devname}:1.0"
    for drv in /sys/bus/usb/drivers/*/; do
        if [ -e "${drv}${iface}" ]; then
            echo "${iface}" > "${drv}unbind" 2>/dev/null || true
        fi
    done
}

devpath=$(find_device) || exit 0

# Unbind usb-storage/uas so usb_modeswitch can claim the interface
unbind_interface "$devpath"
sleep 0.2

# Send the dual SCSI vendor commands
"$USB_MODESWITCH" -v 1111 -p 1111 -M "$MSG1" -2 "$MSG2" 2>/dev/null || true

# Give the device time to process
sleep 1

# If device is still 1111:1111, force a USB rebind to complete the switch
if find_device >/dev/null 2>&1; then
    devpath=$(find_device)
    devname=$(basename "$devpath")
    echo "$devname" > /sys/bus/usb/drivers/usb/unbind 2>/dev/null || true
    sleep 0.5
    echo "$devname" > /sys/bus/usb/drivers/usb/bind 2>/dev/null || true
fi
