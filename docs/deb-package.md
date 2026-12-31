# Debian 包（DKMS 源码 .deb）构建与安装

本方案已实施：构建脚本为 `deb/build.sh`，产物为 DKMS 源码包
`dist/aic8800-d80-dkms_<version>_all.deb`。旧版预编译单内核包
（`aic8800-d80-kmod-<KVER>`）已替换为当前方案，演进说明见
[dkms-deb-package.md](dkms-deb-package.md)。

## 目标

提供一个与内核小版本解耦的 `.deb`：安装时由 DKMS 针对已安装内核头文件
编译模块并注册，之后 Debian 13 升级 `6.12.x+deb13-amd64` 内核时自动为
新内核重建，覆盖整个 6.12 系列。安装时不再"免编译"，需要 `dkms`、
`build-essential` 与对应内核的 `linux-headers`。

```bash
./deb/build.sh [VERSION]                  # 默认版本 1.0.0（也可用 PKG_VERSION）
sudo apt install ./dist/aic8800-d80-dkms_*.deb
```

## 构建流程（`deb/build.sh`）

1. 版本：`VERSION` 参数或 `PKG_VERSION` 环境变量，默认 `1.0.0`；校验以数字
   开头（允许 Debian 版本字符 `A-Za-z0-9.+~-`）。
2. 复制 `dkms-source/drivers/aic8800` 到临时目录，应用 `patches/*.patch`
   （已应用则跳过，当前补丁 01 已内置、补丁 03 在构建时应用）。
3. 生成 `dkms.conf`：

   ```
   PACKAGE_NAME="aic8800-d80"
   PACKAGE_VERSION="<VERSION>"
   MAKE="make -C drivers/aic8800 KVER=$kernelver KDIR=/lib/modules/$kernelver/build"
   ```

4. 组装包文件并用 `dpkg-deb --root-owner-group` 生成
   `dist/aic8800-d80-dkms_<VERSION>_all.deb`，`umask 022`，`TMPDIR` 指向构建
   目录内临时目录，成功后清理 `deb/build/`。
5. 构建阶段**不需要**内核头文件或编译器（源码包与架构无关，
   `Architecture: all`）。

## 包内容

```
/usr/src/aic8800-d80-<VERSION>/dkms.conf
/usr/src/aic8800-d80-<VERSION>/drivers/aic8800/...   （已打补丁的完整源码）
/usr/lib/firmware/aic8800D80/*                       （2.1M，取自 dkms-source/fw）
/usr/bin/aic8800-modeswitch                          （取自仓库根 aic8800-modeswitch.sh）
/usr/lib/systemd/system/aic8800-modeswitch@.service  （ExecStart 指向 /usr/bin）
/usr/lib/udev/rules.d/40-aic8800-modeswitch.rules
DEBIAN/control, postinst, prerm, postrm
```

- DKMS 名 `aic8800-d80`，DKMS 版本与包版本相同；安装后模块由 DKMS 安装到
  `/usr/lib/modules/<KVER>/updates/dkms/aic8800_fdrv.ko.xz` 与
  `aic_load_fw.ko.xz`，不再需要 `/etc/depmod.d/aic8800.conf` override。
- 使用独立的 DKMS 名，不与手工安装的 `aic8800/1.0.0` 冲突。

### 控制信息（DEBIAN/control）

- 包名：`aic8800-d80-dkms`
- 版本：`<VERSION>`（默认 `1.0.0`；GitHub Actions 会由 Release Tag 传入，
  例如 `v0.1.0` → `0.1.0`）
- 架构：`all`
- 依赖：`dkms, build-essential, usb-modeswitch, kmod`
- 推荐：`linux-headers-amd64`
- 维护者：`ysliu <ysliu@loong.is>`

### 维护者脚本

- `postinst configure`：
  - `dkms add -m aic8800-d80 -v <VERSION> || true`
  - 对每个存在 `/lib/modules/<k>/build` 的内核执行
    `dkms --verbose install -m aic8800-d80 -v <VERSION> -k <k>`，编译过程与
    dkms 进度直接输出到控制台（不会在 apt 安装期间长时间静默）；失败时提示
    安装对应 `linux-headers-<k>` 并执行 `dkms autoinstall`
  - `systemctl daemon-reload`、`udevadm control --reload-rules`
  - `aic8800_fdrv` 未加载时 `modprobe -q aic_load_fw; modprobe -q aic8800_fdrv`
  - `systemctl try-restart wpa_supplicant`（仅运行中时重启）：接口在
    `wpa_supplicant` 已运行期间出现/重建时，`nl80211` 初始化会失败并回退到
    驱动不支持的 WEXT，导致连接时报 `ioctl[SIOCSIWESSID]: Operation not
    supported`、`Association request to the driver failed`；重启后重新走
    `nl80211` 即可正常关联
- `prerm`：
  - `remove`：卸载已加载的 `aic8800_fdrv`/`aic_load_fw`，再
    `dkms remove -m aic8800-d80 -v <VERSION> --all || true`
  - `upgrade`：只 `dkms remove` 旧版本注册，不卸载运行中的模块（避免 apt
    升级时断网；已加载的旧模块在重启或重新加载后生效为新版本）
- `postrm remove|purge`：`dkms remove ... --all || true`、`depmod -a || true`、
  重载 systemd/udev 配置

## 内核升级行为

- 安装新内核或 `linux-headers-<新内核>` 时，`dkms` 包提供的
  `/etc/kernel/postinst.d/dkms` 与 `/etc/kernel/header_postinst.d/dkms` 钩子
  会调用 `dkms autoinstall` 自动为新内核重建并安装模块。
- 前提是对应内核的 headers 已安装（`linux-headers-amd64` 指向 Debian 13
  当前稳定内核）；若升级后缺少对应模块，先安装 headers，再执行
  `sudo dkms autoinstall` 或重装本包。

## 从旧预编译包 / 手工安装迁移

- 旧预编译包 `aic8800-d80-kmod-<KVER>` 的模块目录与 depmod override 会与
  新包冲突，安装前先卸载：

  ```bash
  sudo apt remove aic8800-d80-kmod-6.12.123+deb13-amd64
  ```

- 若曾用仓库 `install.sh` 或 `dkms-source/install.sh` 手工安装，建议清理
  `aic8800/1.0.0` DKMS 注册与 `/etc` 下的手工文件，避免重复提供模块：

  ```bash
  sudo dkms remove aic8800/1.0.0 --all
  sudo rm -f /usr/local/bin/aic8800-modeswitch \
             /etc/systemd/system/aic8800-modeswitch@.service \
             /etc/udev/rules.d/40-aic8800-modeswitch.rules
  sudo rm -rf /usr/src/aic8800-1.0.0
  ```

## GitHub Actions 构建与发布

仓库提供 `.github/workflows/build-deb.yml`，在 GitHub 上构建本 `.deb` 并发布：

- push `debian13` / PR：仅构建验证并上传 artifact（不发布）
- push Tag `v*`（如 `v0.1.0`）：构建并创建/更新 GitHub Release，附 `.deb`
  与 `SHA256SUMS`，包版本取自 Tag（去掉前缀 `v`）
- `workflow_dispatch`：手动触发，可选输入 `version`（包版本）、
  `release_tag`（填写则发布）

详见 [github-actions.md](github-actions.md)。

## 已确认的选项

1. 包名/DKMS 名：`aic8800-d80-dkms` / `aic8800-d80`。
2. 默认版本 `1.0.0`，Release Tag（如 `v0.1.0`）覆盖为 `0.1.0`。
3. `postinst` 为所有已装 headers 的内核编译。

## 验证结果（2026-12-31）

- `./deb/build.sh` 成功生成 `dist/aic8800-d80-dkms_1.0.0_all.deb`（约 913K）；
- 补丁处理：patch 01 跳过（已应用），patch 03 应用（源码含 `mdelay(100)`）；
- `dpkg-deb -I`：Package/Version/Architecture `all`/Depends/Recommends 与
  维护者脚本齐全；3 个维护者脚本通过 `sh -n`；
- 包内 `dkms.conf` 的 `PACKAGE_NAME`/`PACKAGE_VERSION`/`MAKE` 正确；
- 解包后直接执行 `make -C ... KVER=6.12.123+deb13-amd64
  KDIR=/lib/modules/6.12.123+deb13-amd64/build` 成功，两个模块 vermagic 均为
  `6.12.123+deb13-amd64 SMP preempt mod_unload modversions`；
- `./deb/build.sh 0.1.0` 生成 `Version: 0.1.0`、源码目录
  `/usr/src/aic8800-d80-0.1.0`、`dkms.conf` 版本 `0.1.0`；
- 非法版本 `v0.1.0` 报错退出（rc=1）；构建后 `deb/build/` 无残留；
- 本地 `dpkg -i` 安装与 DKMS 注册尚未执行（需要 root；此前系统装的是旧
  预编译包，需先卸载后测试）。
