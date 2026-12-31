# GitHub Actions 构建与发布 .deb 方案

本方案已实施：工作流文件为 `.github/workflows/build-deb.yml`。当前
`deb/build.sh` 构建的是 DKMS 源码包（`aic8800-d80-dkms`，`Architecture: all`），
与内核小版本解耦，详见 [deb-package.md](deb-package.md)。

## 目标

在 GitHub 上自动完成 `deb/build.sh` 的构建，并将 `.deb` 发布到
GitHub Release，用户无需本地编译打包即可下载安装。

## 为什么不再需要 Debian 容器与内核头文件

早期方案构建的是预编译单内核包，必须针对 Debian 13 内核 headers 编译，
因此需要在 `debian:trixie` 容器中安装 `linux-headers-amd64`。改为 DKMS
源码包后，包内只有驱动源码、固件与脚本（`Architecture: all`），模块在
安装端由 DKMS 针对本机内核编译，构建阶段不依赖内核头文件或编译器，
workflow 可直接在 `ubuntu-latest` 上运行。

## Workflow 实现（`.github/workflows/build-deb.yml`）

### 触发条件

| 事件 | 行为 |
|---|---|
| push `debian13` / PR | 仅构建验证，上传 artifact（不发布） |
| push Tag `v*`（如 `v0.1.0`） | 构建 + 创建/更新 GitHub Release，附 `.deb` 与 `SHA256SUMS`，自动生成 Release Notes |
| `workflow_dispatch` 手动触发 | 可选输入：`version`（显式包版本）、`release_tag`（填写则创建/更新 Release，留空仅构建 + artifact） |

### Job 设计

1. `build`（`runs-on: ubuntu-latest`，`timeout-minutes: 15`，继承工作流级
   `permissions: contents: read`）
   - `actions/checkout@v4`
   - `Install packaging tools`：安装 `patch`
   - `Determine package version`：按优先级解析包版本
     `version` 输入 > `release_tag`（去 `v`）> Tag `v*`（去 `v`）> 留空
     （`deb/build.sh` 默认 `1.0.0`）；非法版本报错退出
   - `Build .deb`：`./deb/build.sh "$PKG_VERSION"`（版本为空时用默认值）
   - `Generate checksums`：在 `dist/` 生成 `SHA256SUMS` 并
     `sha256sum -c SHA256SUMS` 自检
   - `actions/upload-artifact@v4`：上传 `dist/*.deb` 与 `dist/SHA256SUMS`，
     artifact 名 `aic8800-d80-dkms-deb`
2. `release`（`runs-on: ubuntu-latest`，`needs: build`，
   `permissions: contents: write`，仅在 push Tag `v*` 或
   `workflow_dispatch` 填写 `release_tag` 时执行）
   - `actions/download-artifact@v4`：下载 artifact 到 `dist/`
   - `softprops/action-gh-release@v2`：
     `tag_name` 取 `inputs.release_tag || github.ref_name`（手动触发且
     tag 不存在时会在当前提交创建 tag），`files: dist/*.deb dist/SHA256SUMS`，
     `generate_release_notes: true`，`fail_on_unmatched_files: true`

### 使用方式

```bash
# 发布（推荐）：推送 Tag，自动构建并创建 GitHub Release
git tag v0.1.0
git push ysliu v0.1.0

# 或手动触发：GitHub → Actions → Build and release .deb → Run workflow
#   version: 0.1.0（留空 = 从 release_tag / Tag 推导，否则默认 1.0.0）
#   release_tag: v0.1.0（留空 = 仅构建并上传 artifact）
```

### Release 策略

- Release 资产：`aic8800-d80-dkms_<ver>_all.deb` 与 `SHA256SUMS`
  （校验：`sha256sum -c SHA256SUMS`）。
- Tag 名（如 `v0.1.0`）自动映射为 deb 内部版本号 `0.1.0`，包名、
  `DEBIAN/control`、`dkms.conf` 版本与源码目录一致。
- 同一个 Tag 重复触发发布时会更新同名资产。
- Release Job 独立持有写权限，PR 触发的构建不持写权限。
- 本地构建方式（`./deb/build.sh [VERSION]`）与 CI 一致，无需内核头文件。

## 已确认的选项

1. 构建触发范围：push `debian13` + PR + Tag `v*` + 手动（`workflow_dispatch`）。
2. 构建方式：DKMS 源码包，`ubuntu-latest` 直接构建（无需 Debian 容器与 headers）。
3. Release 资产：`.deb` + `SHA256SUMS`。

## 文档同步

- `docs/deb-package.md` 重写为 DKMS 源码包说明并链接本文件。
- `README.md` / `README.en.md` 的 Debian 包小节更新为 DKMS 包安装、从
  GitHub Release 下载、版本规则与文档索引。
- `AGENTS.md` 的 Debian package 小节更新为 DKMS 源码包与 workflow 说明。

## 验证结果（2026-12-31）

- workflow YAML 人工核对结构、无 Tab；内嵌 4 段 `run` 脚本全部通过
  `bash -n`；
- 版本解析逻辑模拟验证：Tag `v0.1.0` → `0.1.0`、`release_tag` `v0.2.0`
  → `0.2.0`、`version` `0.3.0` → `0.3.0`、分支触发 → 默认值；
- 本地按工作流相同步骤执行 `./deb/build.sh`、`sha256sum *.deb > SHA256SUMS`
  通过；`./deb/build.sh 0.1.0` 产物版本与 `dkms.conf` 一致；
- 未在实际 GitHub Actions 上触发运行（需推送到 GitHub 后验证）。
