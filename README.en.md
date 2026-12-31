# AIC8800D80 (88M80) USB WiFi 6 + Bluetooth 5.x on Linux

[中文文档](README.md)

Patches and configuration to get full WiFi + Bluetooth working on cheap
AIC8800D80-based USB dongles (commonly sold as "88M80" or similar) on Linux.

Out of the box, these dongles present as a USB mass storage device containing
Windows drivers, and even after mode-switching, the upstream Linux driver only
enables WiFi -- Bluetooth is silently disabled by dead code paths in the
firmware loader.

## What this repository changes

### WiFi + Bluetooth coexistence (carried over from the upstream BT fix)

| Fix | Detail |
|---|---|
| USB mode switch | Moves the device from `1111:1111` storage mode to `a69c:8d80`; the script sends two SCSI vendor commands (`0xF3`, `0xF2`) and a udev rule triggers it on plug-in |
| Bluetooth firmware loading | Two `#if 0` blocks in `aic_compat_8800d80.c` changed to `#if 1`, restoring BT patch table allocation and BT firmware upload |
| Combo firmware | `IS_CHIP_ID_H()` fails on these dongles; the driver now always loads the H variant `fmacfw_8800d80_h_u02.bin` (WiFi+BT combo) |
| BT power-on delay | `mdelay(100)` after the BT patch table is written, so the BT subsystem can settle |
| btmode value | Kept at `AICBT_BTMODE_BT_ONLY_COANT` (5); `AICBT_BTMODE_BT_WIFI_COMBO` (1) leaves the BT radio completely silent |

### Debian 13 (trixie) support (added by this branch)

| Adaptation | Detail |
|---|---|
| Linux 6.12 build | `cfg80211_ops::set_monitor_channel` takes three arguments since 6.12, but the code used a 6.13 guard, which is a fatal `-Wincompatible-pointer-types` error on Debian 13; the guard now reads `6.12.0` |
| usb_modeswitch path | Debian installs it in `/usr/sbin`; the script resolves it via `PATH` and falls back to `/usr/sbin` |
| Install automation | Debian has no `aic8800-dkms` package; `install.sh` bootstraps `/usr/src/aic8800-1.0.0` from `dkms-source/` when it is missing |
| Kernel-upgrade rebuilds | `dkms.conf` passes `KVER=$kernelver` and `drivers/aic8800/Makefile` prefers it, so DKMS no longer stamps modules for a new kernel with the old kernel's vermagic while the old one is still booted |
| Chinese docs | The default README is Chinese (English in [README.en.md](README.en.md)), plus [docs/debian13.md](docs/debian13.md) and a troubleshooting entry for rebuilding DKMS after a kernel upgrade |
| DKMS .deb | `deb/build.sh` builds a DKMS source `.deb` (`aic8800-d80-dkms`); modules are compiled against the installed headers on install and rebuilt automatically on kernel upgrades, covering all 6.12.x point releases in Debian 13; also downloadable from GitHub Releases (built by GitHub Actions), see [docs/deb-package.md](docs/deb-package.md) |

See the sections below for implementation details.

## Sources and credits

- Driver source: [shenmintao/aic8800d80](https://github.com/shenmintao/aic8800d80), whose upstream is the GPL kernel module source published by AIC Semiconductors.
- Packaging reference: the `aic8800-dkms` package in the Arch Linux AUR; the patches target `/usr/src/aic8800-1.0.0/`.
- Mode switching relies on the [usb_modeswitch](https://www.draisberghof.de/usb_modeswitch/) project.
- Thanks to [Alexandre DeMasi](https://github.com/ademasi) for the original BT fix ([aic8800d80-wifi-bt-linux](https://github.com/ademasi/aic8800d80-wifi-bt-linux)); this branch adds Debian 13 support and Chinese documentation on top of it.
- Debian 13 branch: [lys2356/aic8800d80-wifi-bt-linux-debian13](https://github.com/lys2356/aic8800d80-wifi-bt-linux-debian13).

## The hardware

The AIC8800D80 is a single-chip WiFi 6 (802.11ax) + Bluetooth 5.x solution
by AIC Semiconductors, found in many inexpensive USB dongles. The variant
covered here uses a USB interface and is sometimes labeled 88M80 or
AIC8800M80 (the "M" indicating the MCU-equipped variant).

Key identifiers:

| State | USB VID:PID |
|---|---|
| Storage mode (initial) | `1111:1111` |
| WiFi mode (after first switch) | `a69c:8d80` |
| WiFi+BT mode (after driver init) | `a69c:8d81` |

## The problem

When you plug one of these dongles into a Linux machine, two things go wrong:

1. **The device presents as USB mass storage** with VID:PID `1111:1111`.
   It contains a virtual CD-ROM with Windows drivers. Linux does not know to
   mode-switch it because `1111:1111` is not in the usb_modeswitch database.

2. **The Linux driver (aic8800) does not enable Bluetooth**. The upstream
   driver source has the BT firmware loading code disabled behind `#if 0`
   preprocessor guards, so no BT firmware is ever uploaded to the chip.

The result: even if you manually insmod the driver, you get WiFi but no
Bluetooth HCI device.

## The solution

Three categories of fixes, applied in order:

### 1. USB mode switch (storage to WiFi)

The dongle needs two SCSI vendor-specific commands sent to its mass storage
interface to switch it into WiFi mode:

- Command byte `0xF3` (first) -- prepares the device for mode switch
- Command byte `0xF2` (second) -- executes the switch

These are standard 31-byte USB Bulk-Only Transport (BOT) command block
wrappers (CBW). The relevant bytes are at offset 15 (the actual vendor
command) inside the CBW structure.

The usb_modeswitch configuration encodes these as `MessageContent` and
`MessageContent2`:

```
MessageContent="555342438765432100000000000010fd0000000000000000000000000000f3"
MessageContent2="555342438765432100000000000010fd0000000000000000000000000000f2"
```

After the switch, the device re-enumerates as `a69c:8d80` and the aic8800
kernel module binds to it.

### 2. Enable BT patch table allocation and firmware upload

In `aic_compat_8800d80.c`, the function `aicfw_download_fw_8800d80()` has
two code blocks disabled with `#if 0`:

**Block 1 (around line 389):** Allocates the BT patch table, reads chip
revision info, and sets up base addresses for BT firmware (ADID and patch
data). Without this, the driver has no BT patch table and skips all BT
initialization.

**Block 2 (around line 421):** Uploads the BT ADID file, BT patch binary,
extended patch data, and loads the patch table into the device. This is the
actual BT firmware transfer. Without this, no BT firmware reaches the chip.

Both `#if 0` guards are changed to `#if 1`.

### 3. Force H-variant FMAC firmware

In the same function, the WiFi firmware selection uses `IS_CHIP_ID_H()` to
decide between two firmware files:

- `fmacfw_8800d80_h_u02.bin` -- the "H" variant, which is the **combo**
  WiFi+BT firmware
- `fmacfw_8800d80_u02.bin` -- the standard variant, which is **WiFi-only**

The `IS_CHIP_ID_H()` check fails on these dongles despite them needing the
combo firmware. The fix replaces the conditional with `if (1)` to always
load the H-variant combo firmware.

### 4. Add BT power-on delay

After uploading BT firmware and loading the patch table, the driver
immediately proceeds to start the combo WiFi firmware. On some chips,
the BT subsystem needs time to settle. The fix adds `mdelay(100)` after
`aicbt_patch_table_load()`, matching the behavior of the x2 variant
driver.

**Note:** The upstream default BT mode `AICBT_BTMODE_BT_ONLY_COANT`
(value 5) is correct and must not be changed. Despite the name, this
mode works correctly for WiFi+BT coexistence on USB dongles with a
shared antenna. Changing it to `AICBT_BTMODE_BT_WIFI_COMBO` (value 1)
causes the BT radio to be completely non-functional.

## USB device lifecycle

When everything is working, the device transitions through three states:

```
1111:1111  (USB mass storage - virtual CD-ROM with Windows drivers)
    |
    | <-- usb_modeswitch sends 0xF3 then 0xF2 via SCSI vendor commands
    v
a69c:8d80  (WiFi device - aic8800 driver binds, uploads firmware)
    |
    | <-- Driver uploads BT firmware, device re-enumerates
    v
a69c:8d81  (WiFi+BT device - wlan and hci interfaces both available)
```

## Repository structure

```
patches/
    01-enable-bt-patch-table-and-firmware.patch
        Three hunks in aic_compat_8800d80.c:
        - #if 0 -> #if 1  (BT patch table allocation)
        - #if 0 -> #if 1  (BT firmware upload)
        - IS_CHIP_ID_H() -> 1  (force combo firmware)
    03-add-bt-poweron-delay.patch
        One hunk in aic_compat_8800d80.c:
        - Adds mdelay(100) after aicbt_patch_table_load()
config/
    40-aic8800-modeswitch.rules
        udev rule that triggers the systemd service on plug-in
    aic8800-modeswitch@.service
        systemd template service for mode switching
aic8800-modeswitch.sh
    Mode switch script (unbinds usb-storage, sends dual SCSI commands,
    falls back to USB rebind if needed; resolves usb_modeswitch via PATH)
install.sh
    Automated installer (bootstrap DKMS source if missing, apply patches,
    rebuild DKMS, install configs)
.github/
    workflows/build-deb.yml - GitHub Actions: build and publish the .deb
deb/
    build.sh - build a DKMS source .deb (aic8800-d80-dkms, kernel-agnostic)
dkms-source/
    Full upstream driver source, used as-is on distributions without an
    aic8800 package and carrying the Debian 13 adaptations
docs/
    debian13.md - Debian 13 installation, verification and rollback notes
    deb-package.md - .deb packaging notes and usage
    dkms-deb-package.md - DKMS package design rationale and verification
    github-actions.md - GitHub Actions build and release notes
```

## Installation

### Prerequisites

- The `aic8800` DKMS driver package must be installed. On Arch Linux, this
  is typically the `aic8800-dkms` AUR package, which places the source at
  `/usr/src/aic8800-1.0.0/`.
- `usb_modeswitch` must be installed.
- `dkms` and kernel headers for your running kernel must be installed.

### Automated install

```bash
git clone https://github.com/ademasi/aic8800d80-wifi-bt-linux.git
cd aic8800d80-wifi-bt-linux
sudo ./install.sh
```

Then unplug and re-plug the dongle.

### Debian package (DKMS source package)

You can also download the package directly from GitHub Releases (built by
GitHub Actions, independent of the kernel point release; DKMS compiles the
modules against the local kernel headers on install and rebuilds them when
Debian 13 upgrades the 6.12.x kernel):

```bash
# Release assets: aic8800-d80-dkms_<version>_all.deb and SHA256SUMS
sha256sum -c SHA256SUMS
sudo apt install ./aic8800-d80-dkms_*.deb
```

Or build the `.deb` locally and install it:

```bash
./deb/build.sh              # default version 1.0.0; pass one e.g. ./deb/build.sh 0.1.0
sudo apt install ./dist/aic8800-d80-dkms_*.deb
```

The package ships the patched driver source and `dkms.conf`
(`/usr/src/aic8800-d80-<version>`), the `aic8800D80` firmware, the mode
switch script, udev rule and systemd service; it depends on `dkms`,
`build-essential`, `usb-modeswitch` and `kmod`, and recommends
`linux-headers-amd64`. On install DKMS builds the modules for every kernel
that has headers installed into `/usr/lib/modules/<KVER>/updates/dkms/`, and
rebuilds them automatically when a new kernel or its headers are installed.

- Remove: `sudo apt remove aic8800-d80-dkms`
- If an older prebuilt package is installed, remove
  `aic8800-d80-kmod-<KVER>` first
- If the manual installer left an `aic8800/1.0.0` DKMS entry or files in
  `/usr/local/bin` etc., clean them up first to avoid duplicate providers

See [docs/deb-package.md](docs/deb-package.md) for details.

GitHub Actions (`.github/workflows/build-deb.yml`): pushes to `debian13` / PRs
only build and upload the artifact; pushing a tag `v*` (e.g. `v0.1.0`)
creates/updates a GitHub Release with the `.deb` and `SHA256SUMS` (the package
version is derived from the tag without the leading `v`); the workflow can
also be dispatched manually (optional `version` and `release_tag`).
See [docs/github-actions.md](docs/github-actions.md).

### Manual install

1. Apply the patches:

```bash
sudo patch -p1 -d /usr/src/aic8800-1.0.0 < patches/01-enable-bt-patch-table-and-firmware.patch
sudo patch -p1 -d /usr/src/aic8800-1.0.0 < patches/03-add-bt-poweron-delay.patch
```

2. Rebuild the DKMS module:

```bash
sudo dkms remove aic8800/1.0.0 -k "$(uname -r)" 2>/dev/null || true
sudo dkms build aic8800/1.0.0 -k "$(uname -r)"
sudo dkms install aic8800/1.0.0 -k "$(uname -r)"
```

3. Install the mode switch script:

```bash
sudo install -m 755 aic8800-modeswitch.sh /usr/local/bin/aic8800-modeswitch
```

4. Install the systemd service and udev rule:

```bash
sudo cp config/aic8800-modeswitch@.service /etc/systemd/system/
sudo cp config/40-aic8800-modeswitch.rules /etc/udev/rules.d/
sudo systemctl daemon-reload
sudo udevadm control --reload-rules
```

5. Unplug and re-plug the dongle.

## Debian 13 (trixie)

Debian 13 ships no `aic8800-dkms` package, so `dkms-source/` is the install path
there. The bundled tree already carries the kernel 6.12 compatibility fix and
the `AICBT_BTMODE_BT_ONLY_COANT` setting, and both `install.sh` and the mode
switch script adapt to Debian's paths:

```bash
sudo apt install dkms build-essential linux-headers-$(uname -r) patch usb-modeswitch
cd dkms-source && sudo ./install.sh    # bootstraps /usr/src/aic8800-1.0.0
cd .. && sudo ./install.sh             # patches, DKMS rebuild, udev/systemd
```

See [docs/debian13.md](docs/debian13.md) for verification, troubleshooting and
rollback.

## Verification

After plugging in the dongle, check that everything is working:

```bash
# The device should show as a69c:8d81 (not 1111:1111 or a69c:8d80)
lsusb | grep -i a69c

# A wireless interface should appear
ip link show

# A Bluetooth HCI device should appear
hciconfig -a

# Check kernel log for firmware loading messages
dmesg | tail -50
```

Expected `dmesg` output includes lines like:

```
### Upload fw_patch_table_8800d80_u02.bin ...
### Upload fmacfw_8800d80_h_u02.bin firmware ...
aicbt_patch_table_load bt btmode[4]:5
```

The `btmode[4]:5` confirms the driver is using `AICBT_BTMODE_BT_ONLY_COANT`
(value 5) for chip index 4 (AIC8800D80).

## Troubleshooting

### WiFi (or Bluetooth) disappears after a kernel upgrade

Symptom: everything worked before the reboot, but after a kernel upgrade `lsusb`
reports the device stuck at `a69c:8d80`, `ip link` shows no `wlan`, and
`lsmod | grep aic` is empty.

Two possible causes:

1. **DKMS built nothing for the new kernel** -- `/usr/sbin/dkms status | grep aic8800`
   has no entry for the running kernel.
2. **The build used the wrong kernel headers** (older installs) -- `dkms status`
   shows the module as installed, but its vermagic is the previous kernel: DKMS
   builds for the new kernel while the old one is still booted, and the original
   driver Makefile picked headers with `uname -r`. This repository fixes it
   (`dkms.conf` passes `KVER=$kernelver`, and the Makefile prefers it).

```bash
# 1. Check the build record (should have an installed entry for the running kernel)
/usr/sbin/dkms status | grep aic8800

# 2. Check that the module vermagic matches the running kernel
/usr/sbin/modinfo -F vermagic "/lib/modules/$(uname -r)/updates/dkms/aic_load_fw.ko.xz"
```

If the vermagic differs, or the DKMS entry is missing, rebuild:

```bash
# Older installs: sync the build fix from this repository first
sudo cp dkms-source/dkms.conf /usr/src/aic8800-1.0.0/dkms.conf
sudo cp dkms-source/drivers/aic8800/Makefile /usr/src/aic8800-1.0.0/drivers/aic8800/Makefile

sudo /usr/sbin/dkms build aic8800/1.0.0 -k "$(uname -r)" --force
sudo /usr/sbin/dkms install aic8800/1.0.0 -k "$(uname -r)" --force

# Replug the dongle, or load the modules manually
sudo modprobe aic_load_fw aic8800_fdrv
```

If the build fails, inspect the log:

```bash
sudo grep -E 'error:' /var/lib/dkms/aic8800/1.0.0/build/make.log
```

Re-check after every kernel upgrade and fill the gap with
`sudo /usr/sbin/dkms autoinstall -k "$(uname -r)"` when the entry is missing.

### WiFi scans but cannot connect (NetworkManager stuck at "connecting, requires authentication")

If the `wpa_supplicant` log shows `ioctl[SIOCSIWESSID]: Operation not supported`
and `Association request to the driver failed`, `wpa_supplicant` has fallen back
to the WEXT driver (which this driver does not support) after the interface
appeared or was recreated while it was already running; it should use
`nl80211`. Restart `wpa_supplicant`:

```bash
sudo systemctl restart wpa_supplicant
```

The `.deb` `postinst` does this automatically (when the service is running).
Run it manually if the same issue appears after a manual `rmmod`/`modprobe`.

### Device stays as 1111:1111

- Verify usb_modeswitch is installed: `which usb_modeswitch`
- Check the udev rule: `cat /etc/udev/rules.d/40-aic8800-modeswitch.rules`
- Check the systemd service: `systemctl status 'aic8800-modeswitch@*'`
- Try manual mode switch: `sudo /usr/local/bin/aic8800-modeswitch`
- Check `dmesg` and `journalctl -u 'aic8800-modeswitch@*'` for errors

### WiFi works but no Bluetooth

- Verify the patches were applied: look for `#if 1` at the locations
  described above in the DKMS source
- Check `dmesg` for BT-related messages. You should see patch table and
  ADID/patch firmware uploads
- Verify btmode: look for `btmode[4]:5` in dmesg (not `btmode[4]:1`)
- Make sure the device reaches `a69c:8d81` (not stuck at `a69c:8d80`)

### Module fails to build

- Ensure kernel headers are installed for your running kernel
- Check `dkms status` for build errors
- Review the build log: `sudo dkms build aic8800/1.0.0 -k "$(uname -r)" 2>&1`

### Device works but disconnects randomly

- This is typically a USB power management issue. Disable autosuspend:
  ```bash
  echo -1 | sudo tee /sys/module/usbcore/parameters/autosuspend
  ```
- Or add a udev rule to disable autosuspend for this device specifically.

## License

The driver patches modify GPL-licensed kernel module source code from AIC
Semiconductors. The configuration files and install script in this repository
are provided under the same license as the upstream driver.
