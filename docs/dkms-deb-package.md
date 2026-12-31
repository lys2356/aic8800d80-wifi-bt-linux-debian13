# 基于 DKMS 的跨内核小版本 .deb 包方案

状态：本方案已实施（`deb/build.sh` 与 `.github/workflows/build-deb.yml` 已更新）。使用说明见 [deb-package.md](deb-package.md)，CI 说明见 [github-actions.md](github-actions.md)。

## 背景与目标

现有 `aic8800-d80-kmod-<KVER>` 预编译包只适用于精确的内核版本
（vermagic 与符号 CRC 均与 KVER 绑定）。Debian 13 生命周期内内核保持在
6.12 系列，但每次安全更新都会产生新的 `6.12.x+deb13-amd64` 小版本，
预编译模块无法跨小版本通用。

改造目标是提供 **DKMS 源码 .deb**：安装时按当前内核头文件编译并注册到
DKMS；之后 Debian 13 升级 `6.12.x+deb13-amd64` 内核时由 DKMS 自动为新
内核重建，从而覆盖整个 6.12.x 系列（安装时需 `dkms`、`build-essential`
与对应内核 headers，不再是"免编译"安装）。

## 包设计

- 包名：`aic8800-d80-dkms`（不再带 KVER），`Architecture: all`
- 版本：`PKG_VERSION`，`./deb/build.sh [VERSION]`，默认 `1.0.0`；
  GitHub Actions 在 Tag `v*` / `release_tag` 时取去掉前缀 `v` 的版本传入
  （如 Release `v0.1.0` → deb `0.1.0`）
- 依赖：`Depends: dkms, build-essential, usb-modeswitch, kmod`；
  `Recommends: linux-headers-amd64`（对应内核 headers 缺失时 postinst
  跳过编译并提示）
- 产物：`dist/aic8800-d80-dkms_<ver>_all.deb`（构建时不再需要内核头文件
  或编译器）

### 包内容

```
/usr/src/aic8800-d80-<ver>/dkms.conf
    PACKAGE_NAME="aic8800-d80"、PACKAGE_VERSION="<ver>"
    MAKE="make -C drivers/aic8800 KVER=$kernelver KDIR=/lib/modules/$kernelver/build"
/usr/src/aic8800-d80-<ver>/drivers/aic8800/...   （已应用 patches/*.patch 的源码）
/usr/lib/firmware/aic8800D80/*
/usr/bin/aic8800-modeswitch
/usr/lib/udev/rules.d/40-aic8800-modeswitch.rules
/usr/lib/systemd/system/aic8800-modeswitch@.service
```

- 模块由 DKMS 安装到 `/usr/lib/modules/<KVER>/updates/dkms/`，不需要
  `/etc/depmod.d/aic8800.conf` override
- 使用独立 DKMS 名 `aic8800-d80`，不与手工安装的 `aic8800/1.0.0` 冲突

### 维护者脚本

- `postinst configure`：
  - `dkms add -m aic8800-d80 -v <ver> || true`
  - 对每个存在 `/lib/modules/<k>/build` 的内核执行
    `dkms install -m ... -v ... -k <k> || true`
  - `systemctl daemon-reload`、`udevadm control --reload-rules`
  - 当前内核模块已构建且未加载时
    `modprobe -q aic_load_fw; modprobe -q aic8800_fdrv`
- `prerm`：
  - `remove`：卸载已加载的 `aic8800_fdrv`/`aic_load_fw`（会断开该网卡），
    再 `dkms remove ... --all || true`
  - `upgrade`：只 `dkms remove` 旧版本注册，不卸载运行中的模块（避免
    apt 升级时断网）
- `postrm remove|purge`：`dkms remove ... --all || true`、
  `depmod -a || true`
- 内核升级自动重建：依赖 `dkms` 包自带的
  `/etc/kernel/postinst.d/dkms` 与 `/etc/kernel/header_postinst.d/dkms`
  钩子（新内核/headers 安装时自动 `dkms autoinstall`）

## `deb/build.sh` 变化

- 移除 KVER 参数、内核头文件检查、模块编译、strip/xz、vermagic 校验、
  depmod override、按架构取名
- 保留：复制源码并应用 `patches/`、生成 `dkms.conf`、安装固件/脚本/udev/
  systemd、`dpkg-deb --root-owner-group`、`TMPDIR` 指向构建目录、
  `umask 022`、自动清理
- 用法：`./deb/build.sh [VERSION]`（也可用 `PKG_VERSION` 环境变量），
  校验版本号以数字开头

## GitHub Actions 变化

- build job 不再需要 `debian:trixie` 容器与 `linux-headers-*`：直接用
  `ubuntu-latest` + 安装 `patch` 构建（源码包与架构无关）
- `workflow_dispatch` 输入：移除 `kver`，改为可选 `version`（显式包版本）
  与 `release_tag`
- 版本解析优先级：`version` 输入 > `release_tag`（去 `v`）> Tag `v*`
  （去 `v`）> 默认 `1.0.0`
- artifact / Release 资产：`aic8800-d80-dkms_<ver>_all.deb` 与
  `SHA256SUMS`
- 触发规则不变：push `debian13` / PR 仅构建验证；Tag `v*` 或填写
  `release_tag` 才发布

## 文档与迁移

- 更新 `docs/deb-package.md`、`docs/github-actions.md`、`README.md`、
  `README.en.md`、`AGENTS.md`
- 旧预编译包 `aic8800-d80-kmod-<KVER>` 与新包模块路径/override 冲突，
  需先 `sudo apt remove aic8800-d80-kmod-6.12.123+deb13-amd64` 再装新包
  （文档写明）

## 已确认的选项

1. 包名/DKMS 名：`aic8800-d80-dkms` / `aic8800-d80`。
2. 默认版本保持 `1.0.0`，Release Tag（如 `v0.1.0`）覆盖为 `0.1.0`。
3. postinst 为所有已装 headers 的内核编译。

## 验证结果（2026-12-31）

- `./deb/build.sh` 生成 `dist/aic8800-d80-dkms_1.0.0_all.deb`（约 913K），
  `DPKG` 控制信息、维护者脚本、`dkms.conf`、补丁应用与文件权限均正确；
- 从包内源码直接 `make` 针对 `6.12.123+deb13-amd64` 编译成功，两个模块
  vermagic 均为 `6.12.123+deb13-amd64 SMP preempt mod_unload modversions`；
- `./deb/build.sh 0.1.0` 产物 `Version: 0.1.0`、源码目录
  `/usr/src/aic8800-d80-0.1.0`、`dkms.conf` 版本一致；非法版本 `v0.1.0`
  报错退出（rc=1）；
- workflow 内嵌脚本通过 `bash -n`，版本解析逻辑模拟验证通过；
- 实际 `dpkg -i` + DKMS 安装验证待卸载旧预编译包后由用户执行。
