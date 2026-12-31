# Debian 包（.deb）构建与免编译安装方案

本方案已实施：构建脚本为仓库根目录下的 `deb/build.sh`，产物输出到 `dist/`。

## 目标

新增一条构建命令，生成预编译内核模块的 `.deb`，通过 `dpkg` 直接安装，
**无需编译、无需 DKMS、无需内核头文件与编译器**：

```bash
sudo dpkg -i dist/aic8800-d80-kmod-*.deb
# 或（自动处理依赖）
sudo apt install ./dist/aic8800-d80-kmod-*.deb
```

## 新增文件

| 路径 | 说明 |
|---|---|
| `deb/build.sh` | 一键构建脚本，仅依赖 `dpkg-deb`、`make`、`dpkg`（无需 debhelper） |
| `dist/*.deb` | 构建产物（不提交） |
| `deb/build/` | 临时构建目录（不提交） |

- `.gitignore` 追加 `dist/`、`deb/build/`
- `README.md` / `README.en.md` 增加「Debian 包（免编译安装）」小节，
  并在「本仓库的主要修改」表格补充一行

## 构建流程（`deb/build.sh`）

1. 参数：`KVER` 默认为 `uname -r`，也可作为位置参数或环境变量指定其他
   已安装内核（要求 `/lib/modules/<KVER>/build` 存在）。
2. 在临时目录复制 `dkms-source/drivers/aic8800`，应用 `patches/*.patch`
   （已应用的补丁跳过，不污染源树；当前 `dkms-source` 已含 patch 01，
   patch 03 在构建时应用）。
3. 执行：

   ```bash
   make -C drivers/aic8800 KVER="$KVER" KDIR="/lib/modules/$KVER/build"
   ```

   得到 `aic8800_fdrv.ko`、`aic_load_fw.ko`，用 `strip --strip-debug` 去除
   调试信息（与 DKMS 产物一致）后压缩为 `.ko.xz`，并校验模块 `vermagic`
   等于目标 `KVER`。
   `TMPDIR` 指向构建目录内的临时目录，使构建不依赖可写的 `/tmp`。
4. 用 `dpkg-deb --root-owner-group --build` 组装包（root:root 属主），
   输出到 `dist/`；成功后清理 `deb/build/`。

示例产物文件名：

```
dist/aic8800-d80-kmod-6.12.123+deb13-amd64_1.0.0_amd64.deb
```

## 包内容

```
/usr/lib/modules/<KVER>/updates/aic8800/aic8800_fdrv.ko.xz
/usr/lib/modules/<KVER>/updates/aic8800/aic_load_fw.ko.xz
/usr/lib/firmware/aic8800D80/*                          (2.1M，取自 dkms-source/fw)
/usr/bin/aic8800-modeswitch                             (取自仓库根 aic8800-modeswitch.sh)
/usr/lib/systemd/system/aic8800-modeswitch@.service     (ExecStart 指向 /usr/bin)
/usr/lib/udev/rules.d/40-aic8800-modeswitch.rules
/etc/depmod.d/aic8800.conf                              (override，仅对该 KVER 优先本包模块)
DEBIAN/control, postinst, prerm, postrm
```

### 控制信息（DEBIAN/control）

- 包名：`aic8800-d80-kmod-<KVER>`（包名包含内核版本，多内核包可共存、便于卸载）
- 版本：`1.0.0`（对应 DKMS `PACKAGE_VERSION`）
- 架构：`dpkg --print-architecture`（当前为 `amd64`）
- 依赖：`usb-modeswitch, kmod`
- 维护者：`ysliu <ysliu@loong.is>`

### 维护者脚本

- `postinst configure`：
  - `depmod <KVER>`
  - `systemctl daemon-reload`（存在 systemd 时）
  - `udevadm control --reload-rules`
  - 若 `lsmod` 未加载则 `modprobe -q aic_load_fw aic8800_fdrv || true`（失败不报错）
- `prerm remove`：
  - 尝试 `modprobe -r aic8800_fdrv aic_load_fw || true`
- `postrm remove`：
  - `depmod <KVER> || true`

## 与现有安装方式的关系

- 不调用也不删除 DKMS；`/etc/depmod.d/aic8800.conf` 中的 `override`
  仅针对本包目标 `KVER`，使本包模块优先于该内核的旧 DKMS 模块，
  其他内核不受影响。
- 若系统此前用 DKMS 安装过同版本模块，文档提示可先执行
  `sudo dkms remove aic8800/1.0.0 --all` 避免重复。
- 手工安装（`install.sh`）写入的 `/etc/udev/rules.d/40-aic8800-modeswitch.rules`
  与 `/etc/systemd/system/aic8800-modeswitch@.service` 与包内 `/usr/lib` 版本
  内容等价，共存不影响使用；文档建议清理手工文件。

## 内核升级后的行为

预编译包与内核版本强绑定：升级内核后需用新内核重新运行 `deb/build.sh`
生成对应的新包；若希望内核升级自动重建，继续使用 DKMS 安装路径。

## GitHub Actions 构建与发布

仓库提供 `.github/workflows/build-deb.yml`，在 `debian:trixie` 容器中安装
Debian 13 官方内核头文件（`linux-headers-amd64`）构建，并发布预编译包：

- push `debian13` / PR：仅构建验证并上传 artifact（不发布）
- push Tag `v*`（如 `v1.0.0`）：构建并创建/更新 GitHub Release，附 `.deb`
  与 `SHA256SUMS`
- `workflow_dispatch`：手动触发，可选输入 `kver`（指定 headers 版本）与
  `release_tag`（填写则发布）

CI 构建的内核版本取决于构建时 Debian 13 仓库的最新 headers；更新内核后
重新触发即可得到新包。详见 [github-actions.md](github-actions.md)。

## 已确认的选项

1. 仅提供预编译包（完全免编译），不额外提供 DKMS 源码 deb。
2. 包名采用 `aic8800-d80-kmod-<KVER>`（多内核共存）。
3. 构建方式采用单脚本 + `dpkg-deb`（零额外依赖，无需 `debhelper`）。

## 验证结果（2026-12-31）

在 Debian 13（内核 `6.12.123+deb13-amd64`）上验证：

- `./deb/build.sh` 成功，约 10 秒，产物
  `dist/aic8800-d80-kmod-6.12.123+deb13-amd64_1.0.0_amd64.deb`（874K）；
- 补丁处理：patch 01 正确跳过（已应用），patch 03 正确应用；
- `dpkg-deb -I`：control 字段、依赖、维护者脚本均正确；
- `dpkg-deb -c`：文件与权限（root:root、644/755）符合预期；
- `modinfo -F vermagic`：两个模块均为 `6.12.123+deb13-amd64 SMP ...`；
- 重复构建后工作区无残留（`deb/build/` 自动清理）；
- 指定不存在的 `KVER` 时报错退出并给出提示。
