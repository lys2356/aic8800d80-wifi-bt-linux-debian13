# AIC8800D80（88M80）USB WiFi 6 + 蓝牙 5.x Linux 驱动修复

[English](README.en.md)

本仓库提供补丁与配置，用于让基于 AIC8800D80 的廉价 USB 网卡（常见标注
88M80、AIC8800M80）在 Linux 上同时启用 WiFi 与蓝牙。

这类网卡出厂时以 USB 大容量存储设备出现（内部是一个装着 Windows 驱动的
虚拟光驱）；完成模式切换后，上游 Linux 驱动也只启用 WiFi —— 蓝牙相关代码
在固件加载器里被 `#if 0` 死代码关闭了。

## 本仓库的主要修改

### WiFi + 蓝牙共存（沿用上游的 BT 修复工作）

| 修复 | 内容 |
|---|---|
| USB 模式切换 | 把设备从 `1111:1111` 存储模式切到 `a69c:8d80`；脚本发送两条 SCSI vendor 命令（`0xF3`、`0xF2`），udev 规则在插入时自动触发 |
| 启用蓝牙固件加载 | `aic_compat_8800d80.c` 中两处 `#if 0` 改为 `#if 1`，恢复 BT patch table 分配与 BT 固件上传 |
| 强制 combo 固件 | `IS_CHIP_ID_H()` 在这些网卡上判断失败，改为始终加载 H 变体 `fmacfw_8800d80_h_u02.bin`（WiFi+BT combo） |
| BT 上电延时 | BT patch table 加载后加入 `mdelay(100)`，等待 BT 子系统就绪 |
| btmode 取值 | 默认保持 `AICBT_BTMODE_BT_ONLY_COANT`(5)；`AICBT_BTMODE_BT_WIFI_COMBO`(1) 会让 BT 射频完全无输出 |

### Debian 13 (trixie) 适配（本分支新增）

| 适配 | 内容 |
|---|---|
| Linux 6.12 编译 | `cfg80211_ops::set_monitor_channel` 自 6.12 起为三参数签名，原代码按 6.13 判断，在 Debian 13 上触发 `-Wincompatible-pointer-types` 致命错误；判断已改为 `6.12.0` |
| usb_modeswitch 路径 | Debian 将其装在 `/usr/sbin`，脚本改为先按 `PATH` 解析、再回退 `/usr/sbin` |
| 安装自动化 | Debian 没有 `aic8800-dkms` 包；`install.sh` 在 `/usr/src/aic8800-1.0.0` 缺失时自动调用 `dkms-source/install.sh` 引导 |
| 内核升级重建 | `dkms.conf` 传入 `KVER=$kernelver`、`drivers/aic8800/Makefile` 优先使用该值，避免 DKMS 在系统仍运行旧内核时为升级后的内核构建出旧 vermagic 的模块 |
| 中文文档 | 默认 README 为中文（英文见 [README.en.md](README.en.md)）；另有 [docs/debian13.md](docs/debian13.md)（安装、验证、回滚）与「内核升级后 DKMS 重建」排错条目 |
| DKMS deb 包 | `deb/build.sh` 生成 DKMS 源码 `.deb`（`aic8800-d80-dkms`），安装时按当前内核 headers 编译并在内核升级时自动重建，覆盖 Debian 13 全部 6.12.x 小版本；也可从 GitHub Release 直接下载（GitHub Actions 自动构建）；详见 [docs/deb-package.md](docs/deb-package.md) |

完整实现细节见下方各章节。

## 来源与致谢

- 驱动源码来自 [shenmintao/aic8800d80](https://github.com/shenmintao/aic8800d80)，其上游为 AIC 半导体发布的 GPL 内核模块源码。
- Arch Linux 打包参考 AUR 的 `aic8800-dkms`，本仓库补丁以 `/usr/src/aic8800-1.0.0/` 为目标路径。
- 模式切换依赖 [usb_modeswitch](https://www.draisberghof.de/usb_modeswitch/) 项目。
- 感谢 [Alexandre DeMasi](https://github.com/ademasi) 完成最初的 BT 修复工作（[aic8800d80-wifi-bt-linux](https://github.com/ademasi/aic8800d80-wifi-bt-linux)），本仓库在其基础上增加 Debian 13 支持与中文文档。
- 本 Debian 13 分支仓库：[lys2356/aic8800d80-wifi-bt-linux-debian13](https://github.com/lys2356/aic8800d80-wifi-bt-linux-debian13)。

## 硬件

AIC8800D80 是 AIC 半导体的单芯片 WiFi 6（802.11ax）+ 蓝牙 5.x 方案，大量
用于廉价 USB 网卡。本仓库覆盖的是 USB 接口版本，常见别名为 88M80 或
AIC8800M80（"M" 表示带 MCU 的变体）。

关键标识：

| 状态 | USB VID:PID |
|---|---|
| 存储模式（初始） | `1111:1111` |
| WiFi 模式（首次切换后） | `a69c:8d80` |
| WiFi+BT 模式（驱动初始化后） | `a69c:8d81` |

## 问题

1. **设备枚举为 USB 大容量存储**，VID:PID 为 `1111:1111`。内部虚拟光驱存放
   Windows 驱动，而 `1111:1111` 不在 usb_modeswitch 数据库中，Linux 不会
   自动切换。
2. **驱动不启用蓝牙**。上游源码把蓝牙固件加载包在 `#if 0` 里，芯片永远收不到
   BT 固件。结果是手动 insmod 驱动后只有 WiFi，没有 HCI 设备。

## 解决方案

### 1. USB 模式切换（存储模式 → WiFi 模式）

需要向设备的 mass storage 接口发送两条 SCSI vendor 命令：

- 命令字节 `0xF3`（第一条）：让设备准备切换
- 命令字节 `0xF2`（第二条）：执行切换

两者都是标准 31 字节 USB Bulk-Only Transport（BOT）命令块封装（CBW），实际
vendor 命令位于 CBW 内的偏移 15 处。usb_modeswitch 配置中编码为
`MessageContent` / `MessageContent2`：

```
MessageContent="555342438765432100000000000010fd0000000000000000000000000000f3"
MessageContent2="555342438765432100000000000010fd0000000000000000000000000000f2"
```

切换后设备以 `a69c:8d80` 重新枚举，aic8800 内核模块随后绑定。

### 2. 启用 BT patch table 分配与固件上传

在 `aic_compat_8800d80.c` 的 `aicfw_download_fw_8800d80()` 中，有两段被
`#if 0` 关闭的代码：

- **第 1 段（约第 389 行）**：分配 BT patch table、读取芯片版本信息、设置 BT
  固件（ADID 与 patch 数据）的基地址。缺少这段，驱动拿不到 patch table，会
  跳过全部 BT 初始化。
- **第 2 段（约第 421 行）**：上传 BT ADID 文件、BT patch 二进制、扩展 patch
  数据，并把 patch table 写入设备。这是真正的 BT 固件传输。

两处 `#if 0` 均改为 `#if 1`。

### 3. 强制使用 H 变体 FMAC 固件

同一函数中，WiFi 固件由 `IS_CHIP_ID_H()` 在两个文件间选择：

- `fmacfw_8800d80_h_u02.bin`：H 变体，是 **WiFi+BT combo** 固件
- `fmacfw_8800d80_u02.bin`：标准变体，**仅 WiFi**

这些网卡上 `IS_CHIP_ID_H()` 判断失败，但它们需要 combo 固件。修复方式是把
条件改为 `if (1)`，始终加载 H 变体。

### 4. 增加 BT 上电延时

上传 BT 固件并写入 patch table 后，驱动会立即启动 combo WiFi 固件。部分芯片
上 BT 子系统需要时间稳定，因此在 `aicbt_patch_table_load()` 之后加入
`mdelay(100)`，与 x2 变体驱动的行为一致。

**重要提示：** 蓝牙模式必须保持 `AICBT_BTMODE_BT_ONLY_COANT`（值 5）。尽管
名字带 "ONLY"，该模式在共用天线的 USB 网卡上才是 WiFi+BT 共存正确的取值。
改成 `AICBT_BTMODE_BT_WIFI_COMBO`（值 1）会导致蓝牙射频完全无输出 —— HCI
命令能成功，但没有任何射频活动。本仓库内置的 `dkms-source` 已默认为 COANT。

## USB 设备生命周期

一切正常时，设备依次经历三种状态：

```
1111:1111  （USB 大容量存储 - 内含 Windows 驱动的虚拟光驱）
    |
    | <-- usb_modeswitch 通过 SCSI vendor 命令依次发送 0xF3、0xF2
    v
a69c:8d80  （WiFi 设备 - aic8800 驱动绑定并上传固件）
    |
    | <-- 驱动上传 BT 固件，设备重新枚举
    v
a69c:8d81  （WiFi+BT 设备 - wlan 与 hci 接口同时可用）
```

## 仓库结构

```
patches/
    01-enable-bt-patch-table-and-firmware.patch
        aic_compat_8800d80.c 中的三个 hunk：
        - #if 0 -> #if 1  （BT patch table 分配）
        - #if 0 -> #if 1  （BT 固件上传）
        - IS_CHIP_ID_H() -> 1  （强制 combo 固件）
    03-add-bt-poweron-delay.patch
        aic_compat_8800d80.c 中的一个 hunk：
        - 在 aicbt_patch_table_load() 后加入 mdelay(100)
config/
    40-aic8800-modeswitch.rules
        插入设备时触发 systemd 服务的 udev 规则
    aic8800-modeswitch@.service
        用于模式切换的 systemd 模板服务
aic8800-modeswitch.sh
    模式切换脚本（解绑 usb-storage、发送两条 SCSI 命令，
    必要时回退到 USB 重新绑定；通过 PATH 解析 usb_modeswitch）
install.sh
    自动安装器（缺少 DKMS 源码时自动引导、打补丁、重建 DKMS、安装配置）
.github/
    workflows/build-deb.yml - GitHub Actions 构建并在 Release 发布 .deb
deb/
    build.sh - 构建 DKMS 源码 .deb（aic8800-d80-dkms，跨内核小版本）
dkms-source/
    完整上游驱动源码，供没有 aic8800 包的发行版直接使用，
    并已包含 Debian 13 适配
docs/
    debian13.md - Debian 13 安装、验证与回滚说明
    deb-package.md - .deb 打包方案与使用说明
    dkms-deb-package.md - DKMS 源码包方案演进与验证说明
    github-actions.md - GitHub Actions 构建与发布 .deb 说明
```

## 安装

### 前置条件

- **Arch Linux**：通常安装 `aic8800-dkms`（AUR），源码位于
  `/usr/src/aic8800-1.0.0/`
- **Debian 13 (trixie)**：仓库中没有对应包，需用 `dkms-source/` 自建，
  详见 [docs/debian13.md](docs/debian13.md)
- 已安装 `usb_modeswitch`、`dkms` 以及当前内核的内核头文件

### 自动安装

```bash
git clone https://github.com/ademasi/aic8800d80-wifi-bt-linux.git
cd aic8800d80-wifi-bt-linux
sudo ./install.sh
```

若 `/usr/src/aic8800-1.0.0` 不存在，`install.sh` 会先调用
`dkms-source/install.sh` 自动建立 DKMS 源码树。

完成后拔插网卡。

### Debian 包（DKMS 源码包）

也可以直接从 GitHub Release 下载（GitHub Actions 自动构建，与内核小版本
解耦；安装时由 DKMS 针对本机内核头文件编译，Debian 13 升级 6.12.x 内核后
自动重建）：

```bash
# Release 资产：aic8800-d80-dkms_<version>_all.deb 与 SHA256SUMS
sha256sum -c SHA256SUMS
sudo apt install ./aic8800-d80-dkms_*.deb
```

或本地构建 `.deb` 后安装：

```bash
./deb/build.sh              # 默认版本 1.0.0；可传版本号，如 ./deb/build.sh 0.1.0
sudo apt install ./dist/aic8800-d80-dkms_*.deb
```

包内包含已打补丁的驱动源码与 `dkms.conf`（`/usr/src/aic8800-d80-<version>`）、
`aic8800D80` 固件、模式切换脚本、udev 规则与 systemd 服务；依赖
`dkms`、`build-essential`、`usb-modeswitch`、`kmod`，推荐
`linux-headers-amd64`。安装时由 DKMS 为所有已装 headers 的内核编译模块到
`/usr/lib/modules/<KVER>/updates/dkms/`，之后升级内核/安装新 headers 时
自动重建。

- 卸载：`sudo apt remove aic8800-d80-dkms`
- 若曾安装旧版预编译包，先执行
  `sudo apt remove aic8800-d80-kmod-<KVER>` 再装新包
- 若此前用手工安装脚本装过 `aic8800/1.0.0` DKMS 或 `/usr/local/bin` 等
  文件，建议先清理，避免重复提供模块

设计细节见 [docs/deb-package.md](docs/deb-package.md)。

GitHub Actions（`.github/workflows/build-deb.yml`）：push `debian13` / PR
仅构建验证并上传 artifact；推送 Tag `v*`（如 `v0.1.0`）自动创建/更新
GitHub Release 并附 `.deb` 与 `SHA256SUMS`，包版本取自 Tag（去掉 `v`）；
也可在 Actions 页面手动触发（可选指定 `version` 与 `release_tag`）。详见
[docs/github-actions.md](docs/github-actions.md)。

### 手动安装

1. 应用补丁：

```bash
sudo patch -p1 -d /usr/src/aic8800-1.0.0 < patches/01-enable-bt-patch-table-and-firmware.patch
sudo patch -p1 -d /usr/src/aic8800-1.0.0 < patches/03-add-bt-poweron-delay.patch
```

2. 重建 DKMS 模块：

```bash
sudo dkms remove aic8800/1.0.0 -k "$(uname -r)" 2>/dev/null || true
sudo dkms build aic8800/1.0.0 -k "$(uname -r)"
sudo dkms install aic8800/1.0.0 -k "$(uname -r)"
```

3. 安装模式切换脚本：

```bash
sudo install -m 755 aic8800-modeswitch.sh /usr/local/bin/aic8800-modeswitch
```

4. 安装 systemd 服务与 udev 规则：

```bash
sudo cp config/aic8800-modeswitch@.service /etc/systemd/system/
sudo cp config/40-aic8800-modeswitch.rules /etc/udev/rules.d/
sudo systemctl daemon-reload
sudo udevadm control --reload-rules
```

5. 拔插网卡。

## Debian 13 (trixie)

Debian 13 没有 `aic8800-dkms` 包，`dkms-source/` 就是该发行版的安装路径。
仓库已内置内核 6.12 兼容修复与 `AICBT_BTMODE_BT_ONLY_COANT` 设置，
`install.sh` 与模式切换脚本也会自动适配 Debian 的路径：

```bash
sudo apt install dkms build-essential linux-headers-$(uname -r) patch usb-modeswitch
cd dkms-source && sudo ./install.sh    # 建立 /usr/src/aic8800-1.0.0
cd .. && sudo ./install.sh             # 打补丁、重建 DKMS、安装 udev/systemd
```

验证、排错与回滚命令见 [docs/debian13.md](docs/debian13.md)。

## 验证

插入网卡后检查：

```bash
# 应显示 a69c:8d81（而不是 1111:1111 或 a69c:8d80）
lsusb | grep -i a69c

# 应出现无线网卡接口
ip link show

# 应出现蓝牙 HCI 设备
ls /sys/class/bluetooth/

# 查看内核日志中的固件加载信息
sudo dmesg | tail -50
```

期望在 `dmesg` 中看到类似输出：

```
### Upload fw_patch_table_8800d80_u02.bin ...
### Upload fmacfw_8800d80_h_u02.bin firmware ...
aicbt_patch_table_load bt btmode[4]:5
```

`btmode[4]:5` 说明驱动对芯片索引 4（AIC8800D80）使用了
`AICBT_BTMODE_BT_ONLY_COANT`（值 5）。

## 蓝牙扫描

```bash
# 列出可用控制器
bluetoothctl list

# 在 AIC8800 控制器（hci1）上做 10 秒 LE 扫描
sudo btmgmt --index 1 find -l

# 在 AIC8800 控制器上做经典 BR/EDR 搜索
sudo btmgmt --index 1 find -b

# 使用 bluetoothctl 交互扫描
bluetoothctl
  select 68:8F:C9:46:D0:47
  scan on
```

## 排错

### 内核升级后 WiFi（或蓝牙）消失

症状：重启前一切正常，升级内核并重启后 `lsusb` 显示设备停在 `a69c:8d80`，
`ip link` 里没有 `wlan`，`lsmod | grep aic` 为空。

两种原因：

1. **DKMS 没有为新内核构建模块** —— `/usr/sbin/dkms status | grep aic8800`
   里没有当前内核那一行。
2. **构建用错了内核头文件**（旧版本安装）—— `dkms status` 显示已安装，但模块
   的 vermagic 是旧内核：DKMS 在安装新内核时、系统仍运行旧内核就触发构建，
   而原驱动 Makefile 用 `uname -r` 决定头文件。本仓库已修复（`dkms.conf`
   传入 `KVER=$kernelver`，`Makefile` 优先使用它）。

```bash
# 1. 查构建记录（应有当前内核的 installed 行）
/usr/sbin/dkms status | grep aic8800

# 2. 查模块 vermagic 是否与当前内核一致
/usr/sbin/modinfo -F vermagic "/lib/modules/$(uname -r)/updates/dkms/aic_load_fw.ko.xz"
```

vermagic 不一致，或 dkms 里缺少当前内核时，重建：

```bash
# 旧安装先同步本仓库的构建修复
sudo cp dkms-source/dkms.conf /usr/src/aic8800-1.0.0/dkms.conf
sudo cp dkms-source/drivers/aic8800/Makefile /usr/src/aic8800-1.0.0/drivers/aic8800/Makefile

sudo /usr/sbin/dkms build aic8800/1.0.0 -k "$(uname -r)" --force
sudo /usr/sbin/dkms install aic8800/1.0.0 -k "$(uname -r)" --force

# 拔插网卡，或手动加载模块
sudo modprobe aic_load_fw aic8800_fdrv
```

构建若失败，查看日志：

```bash
sudo grep -E 'error:' /var/lib/dkms/aic8800/1.0.0/build/make.log
```

每次内核升级后都建议自检一次，记录缺失时用
`sudo /usr/sbin/dkms autoinstall -k "$(uname -r)"` 补齐。

### WiFi 能扫描但连不上（NetworkManager 显示“连接中（需要验证）”）

`wpa_supplicant` 日志出现 `ioctl[SIOCSIWESSID]: Operation not supported`、
`Association request to the driver failed` 时，说明它在接口热出现/重建后回退
到了驱动不支持的 WEXT（正常应使用 `nl80211`）。重启 `wpa_supplicant` 即可：

```bash
sudo systemctl restart wpa_supplicant
```

`.deb` 的 `postinst` 会自动执行该操作（服务运行中时）；手动 `rmmod`/`modprobe`
或拔插模块后遇到同样问题时手动执行一次即可。

### 设备一直是 1111:1111

- 确认已安装 usb_modeswitch：`command -v usb_modeswitch`（Debian 位于 `/usr/sbin`）
- 检查 udev 规则：`cat /etc/udev/rules.d/40-aic8800-modeswitch.rules`
- 检查服务状态：`systemctl status 'aic8800-modeswitch@*'`
- 手动执行：`sudo /usr/local/bin/aic8800-modeswitch`
- 查看日志：`journalctl -u 'aic8800-modeswitch@*'`

### WiFi 可用但没有蓝牙

- 确认补丁已生效：在 DKMS 源码中对应位置应是 `#if 1`
- 查看 `dmesg` 中是否有 patch table、ADID 与 patch 固件上传记录
- 确认 btmode 为 5：`dmesg | grep btmode` 应出现 `btmode[4]:5`，而不是 `btmode[4]:1`
- 确认设备已到达 `a69c:8d81`（未停在 `a69c:8d80`）

### 模块编译失败

- 确认已安装当前内核的内核头文件
- 查看 `dkms status` 的构建结果
- 阅读构建日志：`sudo dkms build aic8800/1.0.0 -k "$(uname -r)" 2>&1`
- Debian 13 内核 6.12 的已知兼容问题见 [docs/debian13.md](docs/debian13.md)

### 能用但会随机断开

通常是 USB 电源管理问题，关闭 autosuspend：

```bash
echo -1 | sudo tee /sys/module/usbcore/parameters/autosuspend
```

也可为这块设备单独添加禁用 autosuspend 的 udev 规则。

### 手动 USB 电源循环

若自动切换失败（设备停在 `1111:1111`），可通过 sysfs 重新上下电：

```bash
# 找到 USB 设备（留意 1111:1111 或 a69c:8d80）
lsusb

# 取消授权再重新授权（把 3-2 换成实际的 bus-port）
echo 0 | sudo tee /sys/bus/usb/devices/3-2/authorized
sleep 2
echo 1 | sudo tee /sys/bus/usb/devices/3-2/authorized
```

## 许可

驱动补丁修改的是 AIC 半导体提供的 GPL 内核模块源码。本仓库中的配置文件与
安装脚本沿用上游驱动的同一许可证。
