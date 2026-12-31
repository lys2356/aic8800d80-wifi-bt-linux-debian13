# AGENTS.md

This file provides guidance to AI coding agents when working with code in this repository.

## What this is

Patches and configuration to enable WiFi+Bluetooth on AIC8800D80 (88M80) USB dongles on Linux. Out of the box these dongles present as USB mass storage and the upstream Linux driver only enables WiFi — Bluetooth is disabled by dead code (`#if 0`) in the firmware loader.

This is NOT a standalone driver. It produces patches applied against the `aic8800-dkms` package (installed at `/usr/src/aic8800-1.0.0/`). The `dkms-source/` directory contains a full copy of the upstream driver source for reference/development.

`README.md` is the Chinese default (the project's primary language); `README.en.md` is the English translation. Keep the two in sync when user-facing behaviour changes.

## Build and install

```bash
# Full automated install (must be root, requires aic8800-dkms + usb_modeswitch already installed)
sudo ./install.sh

# Manual: apply patches to system DKMS source
sudo patch -p1 -d /usr/src/aic8800-1.0.0 < patches/01-enable-bt-patch-table-and-firmware.patch
sudo patch -p1 -d /usr/src/aic8800-1.0.0 < patches/03-add-bt-poweron-delay.patch

# Rebuild DKMS module
sudo dkms remove aic8800/1.0.0 -k "$(uname -r)" 2>/dev/null || true
sudo dkms build aic8800/1.0.0 -k "$(uname -r)"
sudo dkms install aic8800/1.0.0 -k "$(uname -r)"

# Build the bundled driver source directly (for development)
cd dkms-source/drivers/aic8800 && make

# Build a DKMS source .deb (modules are compiled by DKMS at install time)
./deb/build.sh
```

### Debian 13 (trixie)

Debian 13 has no `aic8800-dkms` package, so `dkms-source/` is the install path.
The Debian adaptations are already part of this tree, no manual edits needed:

- `rwnx_main.c`: the three `set_monitor_channel` guards use `6, 12, 0`; Debian's 6.12 headers already take the `net_device` argument and `-Wincompatible-pointer-types` is fatal there.
- `aic_load_fw/aicbluetooth.c`: `AICBT_BTMODE_DEFAULT_8800d80` is `BT_ONLY_COANT` (5); `BT_WIFI_COMBO` leaves the BT radio silent.
- `install.sh`: bootstraps `/usr/src/aic8800-1.0.0` from `dkms-source/install.sh` when the directory is missing.
- `aic8800-modeswitch.sh`: resolves `usb_modeswitch` via `command -v`, falling back to `/usr/sbin` (Debian path).

```bash
sudo apt install dkms build-essential linux-headers-$(uname -r) patch usb-modeswitch
cd dkms-source && sudo ./install.sh
cd .. && sudo ./install.sh    # patch 01 is reported as already applied; patch 03 is applied
```

Verified to build cleanly against `6.12.118+deb13-amd64`.

Full walkthrough (verification, troubleshooting, rollback):
[`docs/debian13.md`](docs/debian13.md).

### Debian package

`./deb/build.sh [VERSION]` builds
`dist/aic8800-d80-dkms_<VERSION>_all.deb` (default `1.0.0`). It ships the
patched driver source and `dkms.conf` under `/usr/src/aic8800-d80-<VERSION>`,
the firmware and the mode-switch helper. No kernel headers or compiler are
needed at package-build time; installing requires `dkms`, `build-essential`
and kernel headers — postinst runs `dkms add` / `dkms install` for every
kernel with headers installed, and DKMS rebuilds the modules on kernel
upgrades, so the same package covers all 6.12.x kernels in Debian 13. Remove
an older prebuilt `aic8800-d80-kmod-<KVER>` package first. See
[`docs/deb-package.md`](docs/deb-package.md) and
[`docs/dkms-deb-package.md`](docs/dkms-deb-package.md).

`.github/workflows/build-deb.yml` builds the same `.deb` on GitHub Actions
with `ubuntu-latest` (no Debian container/headers needed for a source
package): pushes to `debian13` / PRs build and upload the artifact; tag
pushes `v*` (tag without leading `v` becomes the package version) or a manual
dispatch with `release_tag` also publish the `.deb` and `SHA256SUMS` to a
GitHub Release. Manual dispatch accepts optional `version` and `release_tag`.
See [`docs/github-actions.md`](docs/github-actions.md). Validate workflow
changes with `bash -n` on the embedded `run` scripts; a real run requires
pushing to GitHub.

## Architecture

### Three-layer fix

1. **USB mode switch** (`aic8800-modeswitch.sh`, `config/`): Sends dual SCSI vendor commands (0xF3 then 0xF2) to switch the dongle from storage mode (`1111:1111`) to WiFi mode (`a69c:8d80`). A udev rule triggers a systemd oneshot service on plug-in.

2. **Driver patches** (`patches/`): Applied to the DKMS source at `/usr/src/aic8800-1.0.0/`.
   - `01-enable-bt-patch-table-and-firmware.patch`: Three hunks in `aic_compat_8800d80.c` — enables BT patch table allocation (`#if 0` → `#if 1`), enables BT firmware upload (`#if 0` → `#if 1`), and forces H-variant combo firmware (`IS_CHIP_ID_H()` → `1`).
   - `03-add-bt-poweron-delay.patch`: One hunk in `aic_compat_8800d80.c` — adds `mdelay(100)` after `aicbt_patch_table_load()` to let BT firmware settle before starting the combo firmware (matches x2 variant behavior).
   - **Note**: The upstream default btmode `AICBT_BTMODE_BT_ONLY_COANT` (5) is correct and must NOT be changed. `BT_WIFI_COMBO` (1) breaks BT radio completely.

3. **Device lifecycle**: `1111:1111` (storage) → `a69c:8d80` (WiFi) → `a69c:8d81` (WiFi+BT).

### Key source files in dkms-source

The upstream driver has two kernel modules (`dkms.conf`):
- `aic_load_fw` — firmware loading, chip init, BT setup. Patch targets: `aic_load_fw/aic_compat_8800d80.c`, `aic_load_fw/aicbluetooth.c`.
- `aic8800_fdrv` — main WiFi (FMAC) driver, cfg80211 interface, USB transport.

Firmware binaries live in `dkms-source/fw/aic8800D80/`. The combo WiFi+BT firmware is `fmacfw_8800d80_h_u02.bin` (the "H" variant).

## Verification after install

```bash
lsusb | grep -i a69c                    # should show a69c:8d81
bluetoothctl list                        # should show AIC controller (68:8F:C9:46:D0:47)
sudo dmesg | grep btmode                 # should show btmode[4]:5 (COANT mode)
```

## Bluetooth scanning

```bash
# List available controllers
bluetoothctl list

# LE scan (10 seconds) on the AIC8800 controller (hci1)
sudo btmgmt --index 1 find -l

# Classic BR/EDR inquiry on the AIC8800 controller
sudo btmgmt --index 1 find -b

# Interactive scan with bluetoothctl
bluetoothctl
  select 68:8F:C9:46:D0:47
  scan on
```

## Manual USB mode switch

If automatic mode switching fails (device stays at `1111:1111`), power-cycle via sysfs:

```bash
# Find the USB device (look for 1111:1111 or a69c:8d80)
lsusb

# De-authorize and re-authorize (replace 3-2 with actual bus-port)
echo 0 | sudo tee /sys/bus/usb/devices/3-2/authorized
sleep 2
echo 1 | sudo tee /sys/bus/usb/devices/3-2/authorized
```
