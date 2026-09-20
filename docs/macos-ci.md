# macOS CI（GitHub Actions）

macOS 出包走 GitHub Actions，但 **Actions 只是环境壳**：YAML 只负责 checkout、装工具链、
调用仓库自己的脚本、上传产物。所有构建逻辑都在 `scripts/ci/*.sh` 里，所以同一套命令在
开发机和任何 CI 上都跑得出一样的结果。约定与 [windows-ci.md](./windows-ci.md) 相同，
只是入口从 `.ps1` 换成 `.sh`。

## 为什么 workflow 放在 `openmuse` 而不是 `muse-client`

macOS 产物和 Windows 一样横跨三棵树：

| 树 | 提供什么 |
| --- | --- |
| `openmuse`（本仓库） | `middlewares/dsh` 的 `@muse` 包、`tmp/muse-closure/tarballs`、`frontend/client` submodule |
| `frontend/client`（`openmuseai/muse-client`） | Flutter 应用、Rust `dart_ffi`、`pack-macos-client.py` / `lib/muse-macos.sh` |
| `vendors/`（**被 .gitignore 忽略**） | Helix、open-file-viewer、AppFlowy-Collab、ioffice 替身、deepseek-harness |

`vendors/` 不在版本库里，所以 CI 必须自己把它还原出来——继续用 `fetch-vendors.ps1`
（GitHub `macos-14` runner 自带 `pwsh`）。`appflowy_flutter/pubspec.yaml` 里的
`../../../../../vendors/ioffice/...` 解析到**仓库根的上一级**，所以脚本会在
`<parent>/vendors` 建一条指向 `<root>/vendors` 的符号链接（Windows 上是 junction）。

打包细节（`.app` 布局、闭包、ad-hoc 签名）见 client 仓库的
[`frontend/client/doc/packaging-macos.md`](../frontend/client/doc/packaging-macos.md)。

## 文件清单

```
.github/workflows/macos-build.yml       # 薄壳：环境 + 调用 + 上传
.github/workflows/diagnose-macos.yml    # 薄壳：只跑诊断（分钟级）
scripts/ci/bootstrap-macos.sh           # 环境检查/补齐：Xcode、python、node/pnpm、
                                        # cargo、cargo-make、rustup target、Helix 用的
                                        # rustc 1.90.0、protoc / protoc-gen-dart、vendors
scripts/ci/build-macos.sh               # 真正的构建：代码生成 -> 引擎资产 -> Rust 核心
                                        # -> @muse 包 -> closure -> pack -> 校验 -> 产物
scripts/ci/diagnose-macos.sh            # 打印 Xcode / Flutter / rust / node 的真实情况，
                                        # --check-build 还会在空项目上试一次 flutter build macos
scripts/ci/remote-build-macos.sh        # 本机用 OPENMUSE_TOKEN 触发并跟踪 run（不依赖 gh）
scripts/ci/download-artifacts.sh        # 下载已成功 run 的产物到本地并核对 SHA256SUMS
scripts/ci/lib/github.sh                # token 解析 + REST + artifact 下载（不把
                                        # Authorization 转发到签名 URL）
scripts/ci/fetch-vendors.ps1            # 与 Windows 共用：按 pin 还原 vendors/
scripts/ci/run_muse_step.py             # 调用 client 的 muse_windows.py（core / packages / info）
```

Helix 引擎资产脚本 `frontend/client/frontend/appflowy_flutter/tool/build_macos_engine_assets.sh`
把 `hx` 钉在 `cargo +1.90.0` 上，所以 bootstrap 会额外 `rustup toolchain install 1.90.0`。
Rust 核心仍然走 `frontend/rust-toolchain.toml` 钉住的 **1.85** 通道。

## 前置条件

与 Windows 相同：`.gitmodules` 把 `frontend/client` 指向 `openmuseai/muse-client` 的一个
具体 commit，**这个 commit 必须先推上去**，否则 CI 里 submodule 是空目录。详见
[windows-ci.md](./windows-ci.md) 的「前置条件」。

凭据同样走 `OPENMUSE_TOKEN`（classic PAT，`repo` + `workflow`）。`scripts/ci/*.sh` 的取值顺序是
`--token` → `OPENMUSE_TOKEN` → `GH_TOKEN` / `GITHUB_TOKEN` → `gh auth token`。

```bash
export OPENMUSE_TOKEN='<PAT with repo + workflow>'   # 本机已经配好则不必再设
```

## 触发方式

```text
GitHub UI: Actions -> "macOS build" -> Run workflow
```

| 输入 | 默认 | 说明 |
| --- | --- | --- |
| `profile` | `release` | `release` / `debug` |
| `rust_targets` | `aarch64-apple-darwin` | 逗号分隔的 rustup target；打包目标由 runner 的 arch 决定（`macos-14` = arm64） |
| `client_repository` | 空 | client submodule 地址覆盖，留空则用 `.gitmodules` |
| `rebuild_closure` | `false` | 从 `vendors/deepseek-harness` 重新打 closure（默认复用入库的 tarballs） |
| `skip_tests` | `true` | 跳过 Dart/Rust 测试 |
| `upload_app` | `false` | 额外上传解包后的 `OpenMuse.app` 目录 |
| `retention_days` | `14` | 产物保留天数 |

另外 `push` tag `v*` 也会触发一次出包。

本机触发（不需要安装 `gh`）：

```bash
cd /path/to/openmuse
./scripts/ci/remote-build-macos.sh                 # 当前分支，默认参数
./scripts/ci/remote-build-macos.sh --push          # 先 git push 再触发
./scripts/ci/remote-build-macos.sh --ref main -f profile=debug
./scripts/ci/remote-build-macos.sh --run-id <id> --download-logs
```

它按步打印进度（`[ok] / [running] / [FAIL]`），成功/失败/超时分别返回 0 / 1 / 2。
失败时把 run 日志 zip 落到 `tmp/ci-logs/`（加 `--download-logs` 时成功也会拉日志）。

分钟级诊断：

```bash
./scripts/ci/remote-build-macos.sh --workflow diagnose-macos.yml
# 或 GitHub UI: Actions -> "Diagnose macOS toolchain"
```

## 产物

构建成功后，zip **已经上传**。它不在 job 日志的 Summary 页，而在 **这次 run 的 Artifacts** 栏
（run 页底部，或 API `/actions/runs/{id}/artifacts`）：

- 第一次绿跑（`35485728221`）：artifact 名 `openmuse-macos-release`，约 **485 MB**
- 下载页：[Actions run 35485728221](https://github.com/openmuseai/openmuse/actions/runs/35485728221)

`Upload unpacked app` 默认跳过：那是可选的整棵 `.app` 树（更大），要在 `workflow_dispatch` 里把
`upload_app` 打开才会传。日常交付物是 zip。

这 **不是** GitHub Release。`workflow_dispatch` 只上传 Actions artifact（保留
`retention_days` 天，默认 14）。打 `v*` tag 才会再走同一条出包；要挂到 Releases 页需要另外的
`softprops/action-gh-release` 一类步骤（尚未接）。

zip 里是：

- `OpenMuse-<version>-macos-universal.zip`（下载页文件名；当前 runner 实际是 arm64 单架构）
- `OpenMuse-macos.zip`（兼容别名，内容相同）
- `SHA256SUMS.txt`、`build-info.txt`（commit、profile、arch、构建时间）

真正的 universal 二进制需要再在 x86_64 runner（或 `lipo`）上编一次 Flutter，不在本 workflow 范围内。

## 本地复现（和 CI 完全一致）

```bash
cd /path/to/openmuse

# 1. 环境 + vendors（需要 pwsh 跑 fetch-vendors.ps1）
./scripts/ci/bootstrap-macos.sh

# 2. 先看要做什么
./scripts/ci/build-macos.sh --dry-run

# 3. 完整构建（含 zip 与校验）
./scripts/ci/build-macos.sh
```

`build-macos.sh` 的开关：`--skip-preflight --skip-codegen --skip-engine-assets
--skip-core-build --skip-packages --skip-closure --rebuild-closure --skip-zip
--skip-verify --skip-tests --dry-run`，另有 `--profile debug`、`--cargo-profile <name>`、
`--rust-targets a,b`。

## Runner 要求与时间预算

`macos-14` 自带 Xcode、Python 3、Git、`tar`、`pwsh`。workflow 再补 Rust
（`dtolnay/rust-toolchain@stable`）、Flutter 3.27.4（`subosito/flutter-action`）、Node 24、
pnpm 11.7.0。bootstrap 再补 `cargo-make 0.37.18`、`protoc`、`protoc-gen-dart 21.1.2`、
Helix 用的 rustc 1.90.0。

| 阶段 | 大致耗时 |
| --- | --- |
| checkout + 工具链 | 2-5 min |
| `helix` 编译（`hx`） | 5-10 min（命中 rust-cache 后更快） |
| 语法库 `hx --grammar build` | 5-10 min（含 fetch） |
| Rust 核心 `cargo make` | 10-25 min |
| Flutter AOT + 打包 + zip | 15-25 min |
| `verify-macos-app.py`（sidecar 启动） | 约 1 min |

job `timeout-minutes: 240`；Rust 侧用 `Swatinem/rust-cache` 缓存
`frontend/client/frontend/rust-lib` 和 `vendors/helix`，`cargo-make` 单独缓存。

## 交叉编译

- Rust 核心的目标由 `frontend/Makefile.toml` 的 profile 决定：`macos-14` 走
  `production-mac-arm64`（`RUST_COMPILE_TARGET = aarch64-apple-darwin`）。
- `--rust-targets` 只做 `rustup target add`（在 `frontend/` 目录里执行，装到 1.85 通道上），
  给它加更多目标不会改变打包目标。
- Helix 的 `hx` 与 viewer 资产永远按 runner 原生 arch 构建。
- 下载页文件名仍是 `macos-universal`，与现有 catalog 一致；本 workflow 不 lipo。

## 远程构建：把 GitHub macOS Runner 当远程编译机

开发回路：

```
改脚本/客户端  ->  git push  ->  触发 workflow  ->  macOS runner 跑 scripts/ci/*.sh
                                                    |
                                             失败 -> 拉失败步骤日志 -> 本地改 -> 再来一轮
```

`scripts/ci/remote-build-macos.sh` 用 Actions REST API，不依赖 `gh`。本机已设置
`OPENMUSE_TOKEN` 时直接：

```bash
./scripts/ci/remote-build-macos.sh --push --download
```

`--download` 在成功后调用 `download-artifacts.sh`，产物落到
`tmp/ci-artifacts/<run id>/`。artifact 的下载链接是一次**签名跳转**：脚本先取
`Location`、再不带 token 去取字节流（带着 Authorization 去打签名 URL 会被存储端拒绝），
这段在 `scripts/ci/lib/github.sh` 里。

核对 `SHA256SUMS.txt` 时只有**本机确实下载到的**文件参与比对：构建目录里的 `.app` 树
默认不进 artifact（除非打开 `upload_app`），脚本把缺的文件标成 `skip`，只有哈希真的
不一致才算失败（返回 1）。

本地验证取回的 zip：

```bash
./scripts/ci/download-artifacts.sh --run-id <id>
unzip -l tmp/ci-artifacts/<id>/openmuse-macos-release/*.zip
ditto -x -k tmp/ci-artifacts/<id>/openmuse-macos-release/OpenMuse-macos.zip /tmp/openmuse-macos
codesign --verify --deep --strict /tmp/openmuse-macos/OpenMuse.app
python3 frontend/client/scripts/verify-macos-app.py --root /tmp/openmuse-macos/OpenMuse.app
strings /tmp/openmuse-macos/OpenMuse.app/Contents/MacOS/OpenMuse | grep openmuseai.com
lipo -info /tmp/openmuse-macos/OpenMuse.app/Contents/MacOS/OpenMuse
```

用到的端点（与 Windows 相同，只是 workflow 文件名换成 `macos-build.yml`）：

| 用途 | 请求 |
| --- | --- |
| 触发 | `POST /repos/{o}/{r}/actions/workflows/macos-build.yml/dispatches` |
| 找 run | `GET /repos/{o}/{r}/actions/workflows/macos-build.yml/runs?event=workflow_dispatch&branch=<ref>` |
| run 状态 | `GET /repos/{o}/{r}/actions/runs/{id}` |
| 步骤状态 | `GET /repos/{o}/{r}/actions/runs/{id}/jobs` |
| 产物下载 | `GET /repos/{o}/{r}/actions/artifacts/{id}/zip`（302 到签名 URL） |

PAT 需要 `repo` + `workflow`。`remote-build-macos.sh` 会打印 `using the token from OPENMUSE_TOKEN`。

## 故障排查

| 现象 | 原因 / 处理 |
| --- | --- |
| `frontend/client is empty` | client commit 没推到 `openmuseai/muse-client`，见 Windows 文档的前置条件 |
| `the desktop packs require Flutter 3.27.x` | 工具链版本不对；脚本会读 `FLUTTER_HOME` |
| `cargo make` 找不到 | bootstrap 会自动 `cargo install cargo-make --version 0.37.18`；已装其他 0.37.x 也能用 |
| `protoc-gen-dart is not on PATH` | bootstrap 会 `dart pub global activate protoc_plugin 21.1.2` 并把 `~/.pub-cache/bin` 加进 PATH |
| `could not find package ... ioffice` | 仓库上一级没有 `vendors` 链接；`fetch-vendors.ps1` 与 `bootstrap-macos.sh` 都会建 |
| 语法高亮 dylib 数量为 0 | `hx --grammar fetch/build` 需要网络；失败时只提示，构建继续 |
| 打开即闪退 | ad-hoc 签名缺了 `disable-library-validation`；`pack-macos-client.py` 会深度签 Frameworks |
| Gatekeeper 拦截 | 未公证的正常现象；用户右键 → 打开。正式渠道需要 Apple Developer 证书与公证 |
| `pwsh` 找不到 | 本机开发需要 PowerShell 7 才能跑 `fetch-vendors.ps1`；GitHub `macos-14` 自带 |
| job Summary 里看不到 zip | 产物在 **run 页底部 Artifacts**，不在单个 job 的日志 Summary。第一次绿跑 `35485728221` 上传了 `openmuse-macos-release`（485 MB）。`Upload unpacked app` 默认 skip |
| `npm error code EINTEGRITY`（`tarball data ... seems to be corrupted`） | `build-muse-closure.py --skip-pack` 用 `shutil.rmtree` 删 `package-lock.json`，删不掉文件，于是 Windows 入库的 integrity 还在，而 macOS `npm pack` 打出来的 `@muse` tarball gzip 元数据不同。bootstrap / `build-macos.sh` 会删掉这份 lockfile 再装 |

## 真跑发现的问题

| # | 现象 | 原因 | 修复 |
| --- | --- | --- | --- |
| 1 | Bootstrap：`fetch-vendors.ps1: Cannot overwrite variable IsWindows because it is read-only or constant`（run 35483047582） | PowerShell 7 把 `$IsWindows` 做成自动只读变量，而 PowerShell 标识符大小写不敏感，所以脚本里的 `$isWindows` 就是在给它赋值 | 改名为 `$onWindows`（`$env:OS -eq 'Windows_NT'`） |
| 2 | Build：`muse closure` 报 `npm error code EINTEGRITY`，一串 `@muse` / `dsh-model-capabilities` tarball “seems to be corrupted”（run 35483234069）。此前 preflight、codegen（355s）、引擎资产（305s，含 `hx`）、Rust 核心（1371s）、`@muse packages`（136s）全部通过 | `--skip-pack` 本意是丢掉 `node_modules` 和 `package-lock.json` 再按现有 tarball 重装，但它对两者都调用 `shutil.rmtree(..., ignore_errors=True)`。lockfile 是文件，rmtree 失败被吞掉，Windows 上记录的 sha512 还在。macOS `npm pack` 打出的 tarball 内容等长但 gzip/uid 元数据不同，integrity 对不上 | 两处一起修：`scripts/ci/patch-muse-closure.py` 把 skip-pack 改成文件走 `unlink`、目录走 `rmtree`；`build-macos.sh` 在调用 packer 之前无条件删掉 `tmp/muse-closure/package-lock.json` |

诊断 workflow（run 35482855841）在同一次推送上全绿：Checkout、Flutter 3.27.4、Rust、Node、Bootstrap（`--skip-vendors`）、Diagnose（含空项目 `flutter build macos`）全部通过。

第三次 macOS 出包（run [`35485728221`](https://github.com/openmuseai/openmuse/actions/runs/35485728221)，commit `b2e351b`）全绿，耗时 1h 4m 54s（Build 57m 32s）。Actions artifact `openmuse-macos-release` **485 MB** 已上传；job 日志里的 `Upload unpacked app` 是 skip（默认不传整棵 `.app`）。

## 已验证 / 未验证

已验证 —— 本机脚本：

- `bash -n` 通过；YAML 可被解析；`scripts/ci/**/*.sh` 以 LF 检出（`.gitattributes`）。

已验证 —— GitHub `macos-14` 上的真实运行：见本文件末尾「CI 运行记录」（随每次真跑更新）。

未验证：

- x86_64（`macos-13`）与 universal `lipo`。
- Apple 公证 / Developer ID 签名。
- 全新机器上完全不依赖缓存的构建。
