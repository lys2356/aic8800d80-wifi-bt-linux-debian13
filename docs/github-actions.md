# GitHub Actions 构建与发布 .deb 方案

本方案已实施：工作流文件为 `.github/workflows/build-deb.yml`。

## 目标

在 GitHub 上自动完成 `deb/build.sh` 的构建，并将预编译 `.deb` 发布到
GitHub Release，用户无需本地编译即可下载安装。

## 关键问题：Runner 内核与 Debian 13 内核不一致

GitHub 托管的 `ubuntu-latest` 运行的是 Ubuntu 内核，直接在那里执行
`./deb/build.sh` 产出的模块 vermagic 是 Ubuntu 内核版本，对 Debian 13
用户不可用（预编译模块与内核版本强绑定）。

**解决**：在 `debian:trixie` 容器中构建。容器内安装 Debian 13 官方
`linux-headers-amd64` 及编译工具，`deb/build.sh` 本身不运行目标内核，
只需要 headers 与 `KVER` 参数即可编译，产出面向 Debian 13 当前稳定
内核的包。

## Workflow 实现（`.github/workflows/build-deb.yml`）

### 触发条件

| 事件 | 行为 |
|---|---|
| push `debian13` / PR | 仅构建验证，上传 artifact（不发布） |
| push Tag `v*`（如 `v1.0.0`） | 构建 + 创建/更新 GitHub Release，附 `.deb` 与 `SHA256SUMS`，自动生成 Release Notes |
| `workflow_dispatch` 手动触发 | 可选输入：`kver`（指定 headers 版本）、`release_tag`（填写则创建/更新 Release，留空仅构建 + artifact） |

### Job 设计

1. `build`（`runs-on: ubuntu-latest`，`container: debian:trixie`，
   `timeout-minutes: 30`，继承工作流级 `permissions: contents: read`）
   - `Install build dependencies`：安装
     `build-essential linux-headers-amd64 patch xz-utils kmod git ca-certificates`
     （手动指定 `kver` 时为 `linux-headers-<kver>`）。
     在 checkout 之前执行，因为 vanilla Debian 容器没有 `git`。
   - `actions/checkout@v4`
   - `Determine target kernel version`：取输入 `kver`，留空则取
     `/lib/modules/*/build` 存在的最新版本，校验后输出 `kver`
   - `Build .deb`：执行 `./deb/build.sh "$KVER"`
   - `Generate checksums`：在 `dist/` 生成 `SHA256SUMS` 并
     `sha256sum -c SHA256SUMS` 自检
   - `actions/upload-artifact@v4`：上传 `dist/*.deb` 与 `dist/SHA256SUMS`，
     artifact 名 `aic8800-d80-kmod-deb`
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
git tag v1.0.0
git push ysliu v1.0.0

# 或手动触发：GitHub → Actions → Build and release .deb → Run workflow
#   kver: 6.12.123+deb13-amd64（留空 = Debian 13 最新 headers）
#   release_tag: v1.0.0（留空 = 仅构建并上传 artifact）
```

### Release 策略

- 包名自带内核版本，例如
  `aic8800-d80-kmod-6.12.x+deb13-amd64_1.0.0_amd64.deb`。
- Release 资产：`.deb` 与 `SHA256SUMS`（校验：`sha256sum -c SHA256SUMS`）。
- 每次 Debian 13 内核更新后，重新触发一次 workflow 或打 Tag 即可产出
  适配新内核的包；具体内核版本以构建时 Debian trixie 仓库最新 headers
  为准（手动触发时也可指定 `kver`，但 Debian 仓库只保留近期版本，旧版本
  可能已不可用）。
- `deb/build.sh` 中 `PKG_VERSION=1.0.0` 保持不变；Tag 命名建议 `v1.0.0`
  与之呼应。Release Job 独立持有写权限，PR 触发的构建不持写权限。
- 本地构建方式（`./deb/build.sh [KVER]`）保持不变，可用于任意已安装
  headers 的内核。

## 已确认的选项

1. 构建触发范围：push `debian13` + PR + Tag `v*` + 手动（`workflow_dispatch`）。
2. 容器构建方式：`debian:trixie` 安装 Debian 13 官方 headers
   （`linux-headers-amd64`，可手动指定版本）。
3. Release 资产：`.deb` + `SHA256SUMS`。

## 文档同步

- `docs/deb-package.md` 增加「GitHub Actions 构建与发布」一节，链接本文件。
- `README.md` / `README.en.md` 的 Debian 包小节补充从 GitHub Release 下载
  预编译包、CI 触发说明与文档索引。
- `AGENTS.md` 的 Debian package 小节提及 workflow 与本文档。

## 验证结果（2026-12-31）

- workflow YAML 人工核对结构、无 Tab；内嵌 3 段 `run` 脚本全部通过
  `bash -n`；
- 内核版本检测逻辑本地复测：正确选出 `6.12.123+deb13-amd64` 且
  `/lib/modules/<KVER>/build` 存在；
- 本地按工作流相同步骤执行 `./deb/build.sh 6.12.123+deb13-amd64`、
  `cd dist && sha256sum *.deb > SHA256SUMS && sha256sum -c SHA256SUMS`
  通过（产物约 874K，校验成功）；
- 未在实际 GitHub Actions 上触发运行（需推送到 GitHub 后验证）。
