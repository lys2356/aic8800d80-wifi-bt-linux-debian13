# Debian 13 (trixie) installation notes

Step-by-step guide for Debian 13. Commands are run from the repository root
unless stated otherwise.

## Verified environment

| Item | Value |
|---|---|
| Distribution | Debian GNU/Linux 13 (trixie) |
| Kernel / headers | `6.12.118+deb13-amd64`, `/lib/modules/$(uname -r)/build` present |
| Compiler | gcc 14 (Debian default) |
| Result | `aic8800_fdrv.ko` and `aic_load_fw.ko` build with zero errors |

## What was adapted for Debian

These changes are already part of this tree; nothing has to be edited by hand.

1. **Kernel 6.12 `cfg80211_ops` signatures** —
   `dkms-source/.../aic8800_fdrv/rwnx_main.c` guards the three-argument
   `set_monitor_channel` callbacks with `KERNEL_VERSION(6, 12, 0)` instead of
   `6, 13, 0`. Debian's 6.12 headers already pass `struct net_device *dev`, and
   `-Wincompatible-pointer-types` is fatal there:

   ```
   rwnx_main.c:6228:28: error: initialization of
     'int (*)(struct wiphy *, struct net_device *, struct cfg80211_chan_def *)'
     from incompatible pointer type
     'int (*)(struct wiphy *, struct cfg80211_chan_def *)'
     [-Wincompatible-pointer-types]
   ```

   Three guards are affected: the function definition, the
   `rwnx_cfg80211_set_monitor_channel_` wrapper, and the internal call that
   retrieves the channel from firmware.

2. **BT mode** — `AICBT_BTMODE_DEFAULT_8800d80` in
   `aic_load_fw/aicbluetooth.c` is `AICBT_BTMODE_BT_ONLY_COANT` (5).
   `AICBT_BTMODE_BT_WIFI_COMBO` (1) makes the BT radio silent: HCI commands
   succeed but nothing is transmitted, because USB dongles have no external RF
   switch.

3. **DKMS bootstrap** — `install.sh` calls `dkms-source/install.sh` when
   `/usr/src/aic8800-1.0.0` is missing, so a single command works on a machine
   that never had the Arch package.

4. **usb_modeswitch path** — `aic8800-modeswitch.sh` resolves the binary with
   `command -v` and falls back to `/usr/sbin/usb_modeswitch` (Debian) instead of
   hardcoding `/usr/bin/usb_modeswitch` (Arch).

## Install

```bash
sudo apt install dkms build-essential linux-headers-$(uname -r) patch usb-modeswitch

cd dkms-source
sudo ./install.sh    # copies the tree to /usr/src/aic8800-1.0.0, dkms add/build/install

cd ..
sudo ./install.sh    # patches, DKMS rebuild, udev rule, systemd service
```

Notes:

- `dkms-source/install.sh` installs dependencies through the detected package
  manager, copies `fw/aic8800D80` to `/lib/firmware/aic8800D80`, and **removes**
  any pre-existing `/lib/firmware/aic8800*` directory. Do not keep custom
  firmware there.
- The root `install.sh` performs the bootstrap itself when
  `/usr/src/aic8800-1.0.0` is missing, so `sudo ./install.sh` alone is also
  sufficient.
- `install.sh` reports patch 01 as "Already applied or conflict, skipping". That
  is expected: the bundled `dkms-source/` tree already contains those hunks.
  Patch 03 (the 100 ms power-on delay) is applied normally.

## Verification

```bash
lsusb | grep -i a69c                    # should show a69c:8d81
ip link show                            # should list a wlan interface
ls /sys/class/bluetooth/                # should list an hci device
sudo dmesg | grep -E "btmode|fmacfw_8800d80_h"
```

Expected `dmesg` lines:

```
### Upload fmacfw_8800d80_h_u02.bin firmware ...
aicbt_patch_table_load bt btmode[4]:5
```

`btmode[4]:5` confirms `AICBT_BTMODE_BT_ONLY_COANT`.

## Troubleshooting

- **`dkms build` fails** — read `/var/lib/dkms/aic8800/1.0.0/build/make.log`;
  the first `error:` line is usually a kernel API mismatch.
- **Dongle stays at `1111:1111`** — check `systemctl status 'aic8800-modeswitch@*'`
  and `journalctl -u 'aic8800-modeswitch@*'`. The script exits quietly with
  `aic8800-modeswitch: usb_modeswitch not found` when the binary is missing.
- **Dongle reaches `a69c:8d80` but no wlan interface appears** — verify
  `ls /lib/firmware/aic8800D80/` contains `fmacfw_8800d80_h_u02.bin`,
  `fw_patch_8800d80_u02.bin`, `fw_adid_8800d80_u02.bin`,
  `fw_patch_table_8800d80_u02.bin` and `fw_patch_8800d80_u02_ext0.bin`, then
  `sudo modprobe aic8800_fdrv` and check `dmesg`.
- **HCI device exists but BT does not transmit** — check that the built module
  uses `BT_ONLY_COANT`:
  `grep -n 'define AICBT_BTMODE_DEFAULT_8800d80 ' /usr/src/aic8800-1.0.0/drivers/aic8800/aic_load_fw/aicbluetooth.c`
- **`aic8800-dkms` reinstall or a re-run of `dkms-source/install.sh`** overwrites
  `/usr/src/aic8800-1.0.0` (the version stays `1.0.0`). Rebuild from this tree
  again afterwards.

## Optional extras

- `dkms-source/aic.rules` (the `sd*` eject rules for Tenda and other VID:PID
  variants) is installed by no script. Copy it manually if the dongle still
  enumerates as a CD-ROM after switching:

  ```bash
  sudo cp dkms-source/aic.rules /etc/udev/rules.d/
  sudo udevadm control --reload-rules
  ```

- Secure Boot is off by default on Debian. If you enabled it, the module must be
  signed (`/usr/src/linux-headers-*/scripts/sign-file` with your own MOK) before
  it will load.

## Rollback

```bash
sudo dkms remove aic8800/1.0.0 --all
sudo rm -rf /lib/firmware/aic8800D80
sudo rm -f /usr/local/bin/aic8800-modeswitch \
           /etc/systemd/system/aic8800-modeswitch@.service \
           /etc/udev/rules.d/40-aic8800-modeswitch.rules
sudo systemctl daemon-reload
sudo udevadm control --reload-rules
```

## Appendix: manual adaptation of older checkouts

Older revisions of this repository do not contain the adaptations above. Apply
them to the installed copy at `/usr/src/aic8800-1.0.0`:

```bash
SRC=/usr/src/aic8800-1.0.0/drivers/aic8800/aic8800_fdrv/rwnx_main.c
sudo sed -i 's/^#if (LINUX_VERSION_CODE >= KERNEL_VERSION(6, 13, 0))$/#if (LINUX_VERSION_CODE >= KERNEL_VERSION(6, 12, 0))/' "$SRC"
grep -c 'KERNEL_VERSION(6, 12, 0)' "$SRC"    # expect 3

BT=/usr/src/aic8800-1.0.0/drivers/aic8800/aic_load_fw/aicbluetooth.c
sudo sed -i 's/AICBT_BTMODE_DEFAULT_8800d80\( *\)AICBT_BTMODE_BT_WIFI_COMBO/AICBT_BTMODE_DEFAULT_8800d80\1AICBT_BTMODE_BT_ONLY_COANT/' "$BT"
grep -n 'define AICBT_BTMODE_DEFAULT_8800d80 ' "$BT"    # should say BT_ONLY_COANT

sudo sed -i 's|^/usr/bin/usb_modeswitch |/usr/sbin/usb_modeswitch |' /usr/local/bin/aic8800-modeswitch
sudo dkms remove aic8800/1.0.0 -k "$(uname -r)" 2>/dev/null || true
sudo dkms build  aic8800/1.0.0 -k "$(uname -r)"
sudo dkms install aic8800/1.0.0 -k "$(uname -r)"
```

If your kernel still uses the two-argument `set_monitor_channel` signature
(the build then fails the other way round), keep `6, 13, 0` in `rwnx_main.c`.
