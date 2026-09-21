# Windows CI（GitHub Actions）

Windows 出包走 GitHub Actions，但 **Actions 只是环境壳**：YAML 只负责 checkout、装工具链、
调用仓库自己的脚本、上传产物。所有构建逻辑都在 `scripts/ci/*.ps1` 里，所以同一套命令在
开发机和任何 CI 上都跑得出一样的结果，将来换 CI 厂商也不用重写构建。

## 为什么 workflow 放在 `openmuse` 而不是 `muse-client`

Windows 产物横跨三棵树：

| 树 | 提供什么 |
| --- | --- |
| `openmuse`（本仓库） | `middlewares/dsh` 的 `@muse` 包、`tmp/muse-closure/tarballs`（278 个 tgz，9.3 MB，已入库）、`frontend/client` submodule |
| `frontend/client`（`openmuseai/muse-client`） | Flutter 应用、Rust `dart_ffi`、打包脚本 |
| `vendors/`（**被 .gitignore 忽略**） | Helix、open-file-viewer、AppFlowy-Collab、flutter_pty、ioffice 替身 |

`vendors/` 不在版本库里，所以 CI 必须自己把它还原出来——这就是 `fetch-vendors.ps1` 的职责。

## 文件清单

```
.github/workflows/windows-build.yml     # 薄壳：环境 + 调用 + 上传
.github/workflows/diagnose-windows.yml  # 薄壳：只跑诊断（分钟级，用来查"CI 为什么看不到 VS"）
scripts/ci/bootstrap-windows.ps1        # 环境检查/补齐：VS、python、node/pnpm、cargo、cargo-make、rustup target、vendors，以及 Flutter 的 VS 18 生成器补丁
scripts/ci/diagnose-windows-vs.ps1      # 打印 VS/vswhere/cmake/flutter doctor 的真实情况，-CheckBuild 还会在空项目上试一次 flutter build windows
scripts/ci/build-windows.ps1            # 真正的构建：代码生成 -> 引擎资产 -> Rust 核心 -> @muse 包 -> closure -> 打包 -> 校验 -> 产物
scripts/ci/fetch-vendors.ps1            # 从公开源按 pin 还原 vendors/（可用 -Verify 只检查）
scripts/ci/run_muse_step.py             # 调用 client 的打包库 muse_windows.py（core / packages / info）
scripts/ci/lib/toolchain.ps1            # 工具链发现（PATH 上没有 flutter/cargo/node 时自动补齐，并导出 FLUTTER_HOME）
scripts/ci/lib/github.ps1               # GitHub token 解析 + REST 调用 + artifact 下载（被下面两个脚本共用）
scripts/ci/download-artifacts.ps1       # 下载已成功 run 的产物到本地并核对 SHA256SUMS
scripts/ci/patches/flutter_pty-win.patch          # flutter_pty 0.4.2 -> Windows 命令行补丁
scripts/ci/patches/patch_collab_word_layout_utf8.py  # collab ViewLayout office 变体（UTF-8 安全版）
scripts/ci/vendors/ioffice/**           # iOffice Word 的替代包（按约定不内置引擎）
```

## vendors 的来源（全部公开、全部按 commit pin）

| 目录 | 来源 | Pin |
| --- | --- | --- |
| `vendors/helix` | `github.com/helix-editor/helix` | `079a789e8` |
| `vendors/open-file-viewer` | `github.com/xushanpei/open-file-viewer` | `f37c9e487` |
| `vendors/AppFlowy-Collab` | `github.com/AppFlowy-IO/AppFlowy-Collab` | `4dfccefb9` + office-layout 补丁 |
| `vendors/flutter_pty` | `pub.dev` 的 `flutter_pty 0.4.2` | + `flutter_pty-win.patch` |
| `vendors/ioffice` | 本仓库 `scripts/ci/vendors/ioffice` | 替身包 |
| `vendors/deepseek-harness` | `github.com/deepseek-ai/deepseek-harness` | 仅 `-WithHarness`（重打 closure 时才需要） |

`assets/engines/**`（hx.exe、runtime、23 个语法 DLL、viewer.js）在 client 里是 **gitignore 的构建产物**，
CI 每次都会重新生成，不入库也不需要缓存。

## 前置条件（重要）

`.gitmodules` 把 `frontend/client` 指向 `https://github.com/openmuseai/muse-client`，并 pin 了
一个具体 commit。**这个 commit 必须先推上去**，否则 CI 里 submodule 是空目录：

```powershell
cd D:\agentic\src\openmuse-io\openmuse\frontend\client
git push https://github.com/openmuseai/muse-client.git main_rebrand_0908
# 然后在 openmuse 里把 gitlink 指到该 commit 并推送
cd ..\..
git add frontend/client && git commit -m "chore(client): sync submodule" && git push origin main
```

workflow 的第一步会检查 `frontend/client/frontend/appflowy_flutter/pubspec.yaml`，缺了就带提示失败。

### 推送权限

凭据现在是通的：`OPENMUSE_TOKEN` 里的 classic PAT 属于 **`openmuseai`**，带 `repo` + `workflow`。
`scripts/ci/*` 按 `-Token` → `OPENMUSE_TOKEN`（先进程、再用户环境变量）→ `GH_TOKEN` / `GITHUB_TOKEN`
→ `gh auth token` → git 已存凭据的顺序取用，所以推送和触发 workflow 都不需要再登录：

```powershell
cd D:\agentic\src\openmuse-io\openmuse
git push origin main                                                     # 外仓库
cd frontend\client
git push https://github.com/openmuseai/muse-client.git main_rebrand_0908  # client 分支
```

换 token 时：

```powershell
setx OPENMUSE_TOKEN "<新的 classic PAT，需 repo + workflow>"
```

只对新开的进程生效；脚本另外会读用户级环境变量，所以不重开终端也能生效。

三条备选路径：

1. **让 git 自己记凭据**：正常 `git push`，让 Git Credential Manager 弹一次登录即可。
   ⚠️ **不要**用 `cmdkey /generic:"git:https://github.com" /pass:"<PAT>"` 写这条凭据：GCM 存的是自己
   序列化过的 blob，读不懂这种纯文本条目，实测结果是 push 挂 300 秒后报
   `fatal: Cannot prompt because user interactivity has been disabled`。已经写进去的话，
   `cmdkey /delete:"git:https://github.com"` 删掉就能恢复正常登录（本仓库踩过一次）。
2. **`gh` 那条路**：`gh auth login --with-token` 后 `remote-build-windows.sh` 可直接用；
   它会把 `OPENMUSE_TOKEN` 导出成 `GH_TOKEN`。
3. **完全不碰 `openmuseai`**：把本仓库和你自己的 client fork 都推到自己名下，触发 workflow 时把
   `client_repository` 填成 `https://github.com/<you>/muse-client.git`。注意两点：`workflow_dispatch`
   要求 workflow 文件在**该仓库的默认分支**上；submodule 是按 commit 号取代码的，所以 fork 里必须有
   `.gitmodules` 指向的那个 commit（也就是本地 client 分支里的 `ea49d8d`）。

client 的提交必须能到达 CI，否则服务端 checkout 出来是空目录——这是整条链路的前置条件。

## 触发方式

```powershell
# GitHub UI: Actions -> "Windows build" -> Run workflow
```

| 输入 | 默认 | 说明 |
| --- | --- | --- |
| `profile` | `release` | `release` / `debug` |
| `rust_targets` | `x86_64-pc-windows-msvc` | 逗号分隔的 rustup target；第一个是被打包的目标 |
| `client_repository` | 空 | client submodule 地址覆盖（填自己的 fork 时用），留空则用 `.gitmodules` |
| `rebuild_closure` | `false` | 从 `vendors/deepseek-harness` 重新打 closure（默认复用入库的 tarballs） |
| `skip_tests` | `true` | 跳过 Dart/Rust 测试 |
| `upload_portable` | `false` | 额外上传解包后的 portable 目录（约 700 MB） |
| `retention_days` | `14` | 产物保留天数 |

另外 `push` tag `v*` 也会触发一次出包。

## 产物

上传 `frontend/client/dist/windows/` 下的：

- `OpenMuse-windows-x64.zip`（portable，约 260 MB）
- `OpenMuse-windows-x64-setup.exe`（Inno Setup 安装包，约 155 MB）
- `SHA256SUMS.txt`、`build-info.txt`（commit、profile、构建时间）

## 本地复现（和 CI 完全一致）

```powershell
cd D:\agentic\src\openmuse-io\openmuse

# 1. 环境 + vendors
powershell -File scripts\ci\bootstrap-windows.ps1

# 2. 先看要做什么（-DryRun 保证不改任何文件）
powershell -File scripts\ci\build-windows.ps1 -DryRun

# 3. 完整构建（含 zip 和安装包）
powershell -File scripts\ci\build-windows.ps1

# 只重打 Flutter + zip（Rust 核心、@muse 包、closure 都已就绪时）
powershell -File scripts\ci\build-windows.ps1 -SkipCodegen -SkipEngineAssets -SkipCoreBuild -SkipPackages
```

`build-windows.ps1` 的开关：`-SkipPreflight -SkipCodegen -SkipEngineAssets -SkipCoreBuild
-SkipPackages -SkipClosure -RebuildClosure -SkipZip -SkipInstaller -SkipVerify -SkipTests -DryRun`，
另有 `-Profile debug`、`-CargoProfile <name>`、`-RustTargets a,b`，以及按域缓存的
`-DomainCacheDir <dir>`（命中则跳过并记录）和 `-ForceRebuild`（忽略所有缓存）。

```powershell
# 只改 Dart 时最常见的用法：命中就跳过，没命中就正常构建
powershell -File scripts\ci\build-windows.ps1 -DomainCacheDir .muse-domain-cache
```

## Runner 要求与时间预算

`windows-latest` 自带 VS 2022/2026 C++ 工具链、Python、Git、`tar`、Node；workflow 再补
Rust（`dtolnay/rust-toolchain@stable`）、Flutter 3.27.4（`subosito/flutter-action`）、Node 24、
pnpm 11.7.0。Inno Setup 不用装：`ensure_iscc()` 会自己下载 portable 版本到 `dist/cache`。

| 阶段 | 大致耗时 |
| --- | --- |
| checkout + 工具链 | 2-4 min |
| `helix` 编译（hx.exe） | 5-10 min（rust 域命中后直接跳过） |
| 语法库 `hx --grammar build` | 5-10 min（含 fetch） |
| Rust 核心 `cargo make` | 10-20 min |
| Flutter AOT + 打包 + zip | 15-25 min |
| 安装包（Inno） | 约 3 min |

按域缓存上线后实测（`docs/windows-incremental-build.md` 第 12 节）：全量 **69 min**；
四个域全部命中时 **10 min**（`Build` 步骤 5.4 min：pack 187s + @muse 97s + closure 30s）；
只重建 codegen 时 **18 min**。剩下省不掉的是 Flutter SDK 安装（120s）、Bootstrap 取 vendors（65s）、
@muse 打包（97s）、closure（30s）和安装包编译。

job `timeout-minutes: 240`；Rust 侧改由**按域缓存**负责（见
`docs/windows-incremental-build.md`）：`codegen`、`assets`、`rust`、`flutter` 各自一个
`actions/cache` 条目，key 是指纹，命中后对应步骤直接跳过；`cargo-make` 单独缓存。

历史注意：`Swatinem/rust-cache` 曾经"恢复了但没起作用"——1297 MB 的条目每次都被 restore，
`rust core` 仍要 26 分钟全量重编。根因是它被放在 Bootstrap 之前，`vendors/helix` 还不存在，
动作中途抛 `Error: The cwd: ...\vendors\helix does not exist`，于是只恢复了 `~/.cargo`
的 registry，`target/` 从未进过缓存。该 action 已删除，细节见
**`docs/windows-incremental-build.md`** 第 7 节。

## 交叉编译

- Rust 核心的目标由 `frontend/Makefile.toml` 的 profile 决定：`production-windows-x86` 里写死了
  `RUST_COMPILE_TARGET = "x86_64-pc-windows-msvc"`。想编别的目标要新增 profile。
- `-RustTargets` 只做 `rustup target add`（并且是在 `frontend/` 目录里执行，这样 target 装到
  `rust-toolchain.toml` pin 的 1.85 通道上），给它加更多目标不会改变打包目标。
- Flutter Windows desktop 官方只有 x64，没有 arm64 打包路径，所以 Windows 产物固定 x64。
- Helix 的 `hx.exe` 与 viewer 资产永远按原生 x64 构建（它们随宿主进程运行，跨架构没有意义）。

## 可复现性说明（closure）

`tmp/muse-closure/tarballs` 里 278 个 tgz 已入库，所以 CI 不需要 `vendors/deepseek-harness`
就能组出 Node 运行时。但要注意 `build-muse-closure.py --skip-pack` 只跳过“打 harness 包”，它仍然会：

1. `npm pack dshmarket@latest`（**取 npm 上的最新版，不是固定版本**）；
2. 把 `middlewares/dsh/**` 里的 `@muse` 包全部重新 `npm pack`；
3. 用 `npm install --omit=dev --legacy-peer-deps` 装 closure 的依赖（这一步用的是 npm，不是 pnpm）。

后果：如果 dshmarket 上游发了新版本（本机实测时是 `1.47.0 -> 1.48.0`），`tarballs/` 里会出现新的
`dshmarket-<版本>.tgz`、删掉旧的，`package.json` / `package-lock.json` 也会被重写。CI 不会把这些
改动提交，所以每次产物自洽；但仓库里入库的那份（`1.47.0`）会逐渐过期。

要固定 closure 版本，就在本地跑一次然后提交这几个文件的变更：

```powershell
cd D:\agentic\src\openmuse-io\openmuse\frontend\client\scripts
python build-muse-closure.py --skip-pack
cd ..\..\..
git add tmp/muse-closure && git commit -m "chore(closure): refresh dshmarket tarball"
```

**注意：不要把 `tarballs/muse/**` 的哈希写回 lock。** 上面第 2 步每次都把 `@muse` 包重新
`npm pack` 一遍，所以这些 tarball 是**这次构建自己产出**的，不是外部输入；`package-lock.json`
里为它们记的 `integrity` 只反映"上次打包那台机器"的字节，换一台 runner 必然对不上，closure
步骤会直接失败：

```
npm error code EINTEGRITY
npm error sha512-<lock 里记的> integrity checksum failed when using sha512:
  wanted sha512-<lock 里记的> but got sha512-<runner 重打的>. (<N> bytes)
```

`897d53a` 已经把 `tarballs/muse/**` 这 24 条 `integrity` 从 lock 里删掉（保留注册表依赖的，
以及 `--skip-pack` 原样复用的 `dsh`/`vendor` tarball 的 869 条 —— 那些是真正的输入，应该继续钉死）。
删掉之后就没有可比对的哈希，`npm install` 接受本机重打的包。**再跑上面的命令时，检查
`git diff tmp/muse-closure/package-lock.json` 里这些 `integrity` 有没有回来，回来就一并删掉再提交。**

为什么不能靠"让本地包等于 runner 包"来解决：Windows 工作区是 CRLF（`core.autocrlf=true`）、
runner 是 LF，看起来像行尾差异，但把打包内容统一成 LF 并**不能**复现 runner 的字节 —— runner
那边的 `dist/` 是它自己构建的，另外 git 里本来就存成 CRLF 的文件在两边都是 CRLF。实测：统一成
LF 后重打 24 个包，22 个仍与入库版本不同，且复现不出 runner 的哈希（见
`docs/windows-incremental-build.md` 12.5）。

## 远程构建：把 GitHub Windows Runner 当远程编译机

开发回路：

```
改脚本/客户端  ->  git push  ->  触发 workflow  ->  Windows runner 跑 scripts/ci/*.ps1
                                                     |
                                              失败 -> 拉失败步骤日志 -> 本地改 -> 再来一轮
```

### 方式 A：gh CLI（macOS / Linux 首选）

```bash
brew install gh && gh auth login
gh workflow list
gh workflow run windows-build.yml --ref main
gh workflow run windows-build.yml --ref main -f profile=debug -f rust_targets=x86_64-pc-windows-msvc
gh run list
gh run watch <run-id>
gh run view <run-id> --log            # 全量日志
gh run view <run-id> --log-failed     # 只看失败步骤
```

本仓库把这一串封装成了 `scripts/ci/remote-build-windows.sh`：

```bash
./scripts/ci/remote-build-windows.sh                 # 当前分支，默认参数
./scripts/ci/remote-build-windows.sh --push -f profile=debug
./scripts/ci/remote-build-windows.sh --ref main -f rebuild_closure=true
```

它失败时退出码非 0（可以直接卡住合并/发布），并自动 `gh run view --log-failed`。

### 方式 B：REST API（Windows 上没装 gh 时）

`scripts/ci/remote-build-windows.ps1` 用 Actions REST API 做同一件事，本机实测可用：

```powershell
$env:GH_TOKEN = '<PAT，需要 repo + workflow>'
pwsh scripts/ci/remote-build-windows.ps1 -Push
pwsh scripts/ci/remote-build-windows.ps1 -Inputs @{ profile = 'debug' }
pwsh scripts/ci/remote-build-windows.ps1 -RunId 35426123723 -DownloadLogs   # 只看已存在的 run
```

它按步打印进度（`[ok] / [running] / [FAIL]`），失败时列出失败步骤、给出等价的 gh 命令，
`-DownloadLogs` 会把日志 zip 落到 `tmp/ci-logs/`；成功/失败/超时分别返回 0 / 1 / 2。

### 取回产物（构建成功后）

`scripts/ci/download-artifacts.ps1` 把成功 run 的安装包和 zip 拉到本机，并逐文件核对
构建时生成的 `SHA256SUMS.txt`（校验不通过返回 1，可以直接当发布闸门）：

```powershell
pwsh scripts/ci/download-artifacts.ps1                       # 取最近一次成功的 run
pwsh scripts/ci/download-artifacts.ps1 -RunId 35428710489    # 指定 run
pwsh scripts/ci/download-artifacts.ps1 -SkipPortable         # 只要安装包，不要 200MB+ 的 zip
pwsh scripts/ci/download-artifacts.ps1 -VerifyOnly           # 只复核已下载的内容
```

产物落在 `tmp/ci-artifacts/<run id>/<artifact 名>/`。注意 artifact 的下载链接是一次
**签名跳转**：脚本先取 `Location`、再不带 token 去取字节流（带着 Authorization 去打
签名 URL 会被存储端拒绝），这段在 `scripts/ci/lib/github.ps1` 里。Windows PowerShell 5.1
默认不加载 `System.Net.Http`，所以脚本在用 `HttpClient` 之前会
`Add-Type -AssemblyName System.Net.Http`（否则报 `Cannot find type
[System.Net.Http.HttpClientHandler]`）。

核对 `SHA256SUMS.txt` 时只有**本机确实下载到的**文件参与比对：构建目录里的品牌输入
（`flowy_logo.ico`、`inno_setup_config.iss`）不在 artifact 里，脚本把它们标成 `skip`，
只有哈希真的不一致才算失败（返回 1）。

### 在本机验证取回的产物（一次真实结果）

第十次运行（`35440118665`，commit `dd503bb`）是第一次绿到底的，Build 各步耗时：
codegen 450.1s、引擎资源 376.2s、Rust 核心 1575.8s、`@muse packages` 143.1s、closure 50s、
`pack windows client` 661.2s、`verify portable build` 5.5s、artifacts 3.4s；产物是
`OpenMuse-windows-x64.zip`（259.9 MB）和 `OpenMuse-windows-x64-setup.exe`（154 MB）。

```powershell
pwsh scripts/ci/download-artifacts.ps1 -RunId 35440118665     # 403.9 MB
# 解压 tmp/ci-artifacts/35440118665/extracted -> 37 650 文件 / 776 MB
python scripts/windows/pty/pty_hx_probe.py `
    --packed tmp\ci-artifacts\35440118665\extracted\OpenMuse --repeat 1
```

| 检查 | 结果 |
| --- | --- |
| 交付物哈希 | `OpenMuse-windows-x64.zip` 与 `OpenMuse-windows-x64-setup.exe` 都与构建时 `SHA256SUMS.txt` 一致 |
| 目录结构 | 37 650 文件 / 776 MB；`OpenMuse.exe`、`dart_ffi.dll`（62.5 MB）、`flutter_windows.dll`、`muse\node\node.exe`、`helix\hx.exe`（26.2 MB）与 `runtime` 齐全 |
| 能启动 | 窗口 `OpenMuse`（1686x900）出现，进程路径就在解压目录里 |
| 自带引擎被拉起 | 该进程把**解压目录里**的 `hx.exe` 和 `conhost.exe`（ConPTY host）拉起来了 |
| 自带引擎可用 | `--packed` 探针跑出 `helix 25.07.1 (079a789e)`，打开文件首帧 383ms / 2109 字节（本机构建同项 366ms / 2109 字节） |
| 应用日志 | workspace 打开、full/instant index provider 注册、`full index succeeded`；只有 appcast 404（本机同样是 404，更新源没发布） |

本会话拿不到的证据也如实记下来：UIA 控件树与像素级截图都不可得——UIA 报
`80040154 REGDB_E_CLASSNOTREG`，抓图拿到的 Flutter 表面是白屏。对照实验说明这是本会话的
渲染/抓图能力问题，而不是 CI 产物的问题：用同一套脚本抓**本机构建**的 exe，窗口抓图与 CI 产物
逐字节相同（sha256 `7780296780df9cd2`），整屏抓图也逐字节相同（`f8eef83e39b597cd`，窗口区域
非白像素同为 38.2%）。

第十一次运行（`35485901993`，commit `97c4255`，client `a31688e`）是修复"侧车起不来"（上表第 10 条）
之后的第一次跑：全绿，job 从 03:10:52Z 到 04:13:18Z（62 分 26 秒），其中 Build 步 3401s、Checkout 15s、
Bootstrap 70s、Flutter 114s、Rust cache 44s、上传产物 15s。artifact 403.9 MB（内含 zip 259.9 MB +
安装包 154 MB）。取回后做了这些验证：

| 检查 | 结果 |
| --- | --- |
| 产物里是哪个 client | `build-info.txt` 记录 `client: a31688e8bcf6a41737963e7692e1798d50f22134`，正是修复提交 |
| 哈希 | `SHA256SUMS.txt` 里 4 个文件，2 个校验通过，2 个本来就不在 artifact 里（`flowy_logo.ico` / `inno_setup_config.iss`） |
| 解压 | 37 653 文件 / 776 MB（run 10 是 37 650，差异来自已知的 dshmarket 漂移与 `@img/sharp-wasm32` 等） |
| 复现旧故障 | 往 `profiles\web\node_modules\@deepseek-ai\` 放 45 个空目录、再把 `.muse-seeded` 写成该构建自己的 generation 后启动：0 个 `ERR_MODULE_NOT_FOUND`、0 条 `failed to import loader entry`，正常打印 `dsh web: http://127.0.0.1:3080/?token=…`；泄漏目录被清掉而 `.muse-seeded` 未变（是清理逻辑干的，不是重新播种），224 个回流 junction 未被误删 |
| 全新 home | `MUSE_DSH_HOME=<空目录>` 启动正常：`profiles/web/node_modules/@muse` 21 个条目、`profiles/node_modules/@deepseek-ai` 224 个 junction，日志出现 `dsh web:` |
| 安装包 | `/VERYSILENT /DIR=D:\install\OpenMuse` 退出码 0；装完后 `dart_ffi.dll`、`OpenMuse.exe`、`muse\patch.yml`、`muse\closure\node_modules\@deepseek-ai\dsh\package.json` 与解压树逐字节一致；安装后的客户端在同样 45 个泄漏目录下仍然 0 错误、正常启动 |
| 下载脚本 | 首次取 403.9 MB 时 `Invoke-WebRequest` 用默认超时中断在 315.6 MB；`lib/github.ps1` 现在显式传 `-TimeoutSec 0`，重跑成功 |

用到的端点（做自有构建工具时可直接照抄）：

| 用途 | 请求 |
| --- | --- |
| 触发 | `POST /repos/{o}/{r}/actions/workflows/{file}/dispatches`，body `{"ref":"main","inputs":{...}}` |
| 列表/找 run | `GET /repos/{o}/{r}/actions/runs?event=workflow_dispatch&branch=<ref>` |
| 最近成功的 run | `GET /repos/{o}/{r}/actions/workflows/{file}/runs?status=success&per_page=1` |
| run 状态 | `GET /repos/{o}/{r}/actions/runs/{id}` |
| 步骤状态 | `GET /repos/{o}/{r}/actions/runs/{id}/jobs` → `.jobs[].steps[].status/conclusion` |
| 产物列表 | `GET /repos/{o}/{r}/actions/runs/{id}/artifacts` |
| 产物下载 | `GET /repos/{o}/{r}/actions/artifacts/{artifact_id}/zip`（302 到签名 URL） |
| 日志 | `GET /repos/{o}/{r}/actions/jobs/{job_id}/logs` 或 `.../runs/{id}/logs`（zip） |
| 重跑 / 取消 | `POST .../runs/{id}/rerun`、`POST .../runs/{id}/cancel` |

Token 说明（本机已经配好，正常使用不需要任何 token 参数）：

| 用途 | 存哪里 | 怎么存 | 说明 |
| --- | --- | --- | --- |
| Actions REST API、脚本 | 用户环境变量 `OPENMUSE_TOKEN` | `setx OPENMUSE_TOKEN "<PAT>"`（新开的终端生效） | 项目统一用这个变量名；脚本取值顺序 `-Token` → `OPENMUSE_TOKEN` → `GH_TOKEN`/`GITHUB_TOKEN` → `gh auth token` → 凭据管理器 |
| `git push` / `git fetch` | Git Credential Manager 自己的存储 | `git config --get credential.helper` 看用的是哪个；交互式跑一次 `git push` 让它记住即可 | **不要**用 `cmdkey /generic:"git:https://github.com"` 去写这一条：那是纯文本格式，GCM 认不出来，之后每次 push 都会转去要交互输入（表现为 `fatal: Cannot prompt because user interactivity has been disabled`）。踩过一次，删掉那条 `cmdkey` 记录后 GCM 自己的凭据立刻恢复可用 |
| gh CLI | gh 自己的配置/keyring | `gh auth login` 或 `gh auth login --with-token` | macOS 上最省事的方式；`remote-build-windows.sh` 会把 `OPENMUSE_TOKEN` 导出成 `GH_TOKEN` 给它用 |

PAT 需要 `repo` + `workflow` 两个 scope（`workflow` 缺了会在推送 workflow 文件时被拒）。
`scripts/ci/remote-build-windows.ps1` 会打印 `using the token from OPENMUSE_TOKEN` 说明它
用的是哪一个来源。PAT 曾在对话里明文出现过，用完建议在 GitHub → Settings →
Developer settings → Personal access tokens 里轮换一次，然后：

```powershell
setx OPENMUSE_TOKEN "<新 PAT>"      # 需要重开终端
```

## 真跑发现的问题

前两次真跑各暴露了一个本地永远复现不出来的问题，都已修复；这两类问题正是必须用真机 CI 的理由。

| # | 现象 | 原因 | 修复 |
| --- | --- | --- | --- |
| 1 | Bootstrap：`git apply` 报 `patch does not apply`（run 35426123723） | runner 镜像的 `core.autocrlf=true` 让 `flutter_pty-win.patch` 以 CRLF 检出，补丁上下文和 LF 的目标文件对不上。本地工作区是 LF，所以本地怎么试都通过 | `fetch-vendors.ps1` 应用前把补丁和目标文件都规范成 LF，并用 `-c core.autocrlf=false -c core.eol=lf` 锁定；另加 `.gitattributes` 让补丁始终以 LF 检出 |
| 2 | Bootstrap：缺 `cargo-make` 却没被发现（run 35426123723） | `cargo make --version` 在没装的机器上输出 `error: no such command: 'make'`，被 `Get-Version` 当成版本号，于是跳过了安装 | `Get-Version` 要求退出码为 0 且输出匹配 `^cargo-make\s+\d`；装不上时自动去掉 `--locked` 重试 |
| 3 | Build：`flutter pub get` 报 `could not find package flutter_pty`（run 35426387609） | `appflowy_flutter/pubspec.yaml` 用 `path: ../../../../../vendors/flutter_pty` 引用 vendor，这个相对路径落在**仓库根目录的上一级**（开发者布局是 `<parent>/openmuse` 紧挨 `<parent>/vendors`）。GitHub 把仓库检出到 `D:\a\openmuse\openmuse`，上一级是 `D:\a\openmuse`，里面没有 `vendors` | `fetch-vendors.ps1` 在仓库根目录的上一级建一个指向 `<root>/vendors` 的 junction，复刻开发者布局；`-Verify` 里也加了对应检查。同样写法的还有三个 `vendors/ioffice/...` 依赖，一并解决 |
| 4 | Build：`apply-brand.py` 报 `UnicodeEncodeError: 'charmap' codec ...`（run 35426798726） | runner 控制台代码页是 cp1252，而 `apply-brand.py` 要打印中文品牌名，脚本在真正干活之前就崩了 | workflow 与 `build-windows.ps1` 都设置 `PYTHONUTF8=1` + `PYTHONIOENCODING=utf-8`，不依赖调用方环境 |
| 5 | Build：`Could not find package 'build_runner'` ×20（run 35426798726） | `generate.cmd` 最后一句是 `cd`，所以**永远返回 0**，里面 `dart run build_runner` 失败不会被发现；它还会对 14 个没有声明 `build_runner` 的包也执行一遍。而客户端仓库**不跟踪任何生成文件**，所以真实失败会推迟到 Flutter 构建阶段才以看不懂的错误爆出来 | codegen 步骤改为按产物判定：检查 `appflowy_flutter/lib` 下是否真的出现了生成文件；没有则在声明了 `build_runner` 的包里逐个执行（每一步都判退出码）。第四次跑生成出 153 个文件（本地同口径 154 个），确认没问题 |
| 6 | Build：Rust 链接报 `/usr/bin/link: extra operand '...rcgu.o'`（run 35427641535） | runner 的 PATH 里有 `C:\Program Files\Git\usr\bin`，Git 自带的 coreutils `link` 和 MSVC 的 `link.exe` 同名，rustc 挑中了它。客户端的 `muse_windows.py: run_vs()` 本来用 vcvars 修正过，但它把 `call "vcvars64.bat" && set "PATH=...;%PATH%" && <cmd>` 写成一行，cmd 在 vcvars 执行**之前**就展开了 `%PATH%`，vcvars 补的 MSVC 路径于是又被覆盖掉（本机 PATH 里本来就有 MSVC，所以本地永远正常） | `scripts/ci/lib/toolchain.ps1` 新增 `Add-MsvcLinkerPath`：用 vswhere 定位 MSVC 的 `bin\Hostx64\x64` 并无条件**前置**到 PATH，让它在上述展开之后依然排在 Git 前面。已在本机复现该条件（把 Git 的 `usr\bin` 置于 PATH 最前）并验证修复生效。客户端那行 `run_vs` 的写法建议后续在客户端仓库一并修正 |
| 8 | Build：`pack windows client` 报 `CMake Error at CMakeLists.txt:2 (project): Generator Visual Studio 16 2019 could not find any instance of Visual Studio.`（run 35431036007 与 run 35433637429 都卡在这里，之前 codegen、引擎资源、Rust 核心、`@muse packages`、closure 全部通过） | Flutter 3.27.4 的 `visual_studio.dart` 里 `cmakeGenerator` 只认识 17，其余一律兜底到 `'Visual Studio 16 2019'`；而 windows-latest 镜像现在只装了 VS 18（2026，18.9.12120.119），于是让 CMake 去找一个机器上不可能存在的 2019 生成器。用专门的诊断 workflow 证实这与本项目无关：镜像上 `flutter doctor -v` 能识别 VS、三条 vswhere 查询都返回实例、两个必需组件都在，而 `flutter create` + `flutter build windows` 在**空项目**上同样一秒就失败。本机一直正常是因为本机 SDK 已被手工补上 `18 => 'Visual Studio 18 2026'`——对比上游 3.27.4 的源码确认上游没有这一行，是本机 SDK 被改过 | bootstrap 给 SDK 补上这一条，并删掉 `bin/cache/flutter_tools.stamp` 逼 Flutter 重编 tools 快照（Flutter 只在 stamp 缺失或过期时才重编，仅改 `.dart` 不生效），最后校验快照时间戳晚于源文件。该步幂等：SDK 已支持 18 时只报告 `knows Visual Studio 18`（本机实测）。之前基于错误判断加的"安装 VS CMake 组件"修复已删除；两个组件仍会被报告，因为 Flutter 判定"可用"需要它们 |
| 9 | Build：`pack windows client` 里 MSVC 报 `error C2338: static assertion failed: 'error STL1011: The /await compiler option, <experimental/coroutine>, … are deprecated by Microsoft and will be REMOVED SOON …'`，指向 `permission_handler_windows` 与 `webview_windows` 两个插件（run 35436960015；此时 generator 问题已解决，CMake 配置通过、编译到插件才失败） | VS 18 的 MSVC 14.51 把 `/await`（C++/WinRT 需要）相关的 `<experimental/coroutine>` 弃用从警告升级成了硬错误。这两个插件来自 pub.dev，不在本仓库里，改不了它们的 CMakeLists | 头文件自己的报错信息就给了办法：定义 `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS`。用 `CXXFLAGS` 注入（CMake 用它初始化 `CMAKE_CXX_FLAGS`，且必须在首次 configure 之前设好），作用域只限 `pack windows client` 这一步，跑完恢复原值。本机用同一 generator 建了个最小 CMake 工程做对照：不设 `CXXFLAGS` 的 vcxproj 没有这个宏，设了的在 `PreprocessorDefinitions` 里出现 `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS`，`CMakeCache.txt` 的 `CMAKE_CXX_FLAGS` 同样可见 |

| 10 | 装了 CI 产物之后启动客户端（或点 Retry）报 `SIDECAR_EXIT` / `Bad state: DSH sidecar exited with 1`；`%APPDATA%\OpenMuse\dsh-sidecar.log` 里是 `Error [ERR_MODULE_NOT_FOUND]: Cannot find package '@deepseek-ai/dsh-client-ui-…' imported from …\profiles\web\` 加一行 `Did you mean to import "…/lib/index.js"?`，以及 `failed to import loader entry` / `plugin tree failed to load`（run 35440118665 的产物，本机 `D:\install\OpenMuse` 复现） | Node 解析裸名 `@deepseek-ai/*` 时先看 profile 自己的 `node_modules`，再看安装闭包回流目录 `$DSH_HOME/profiles/node_modules`。旧包——或共用同一个 DSH home 的另一个同源代码构建（本机 `%LOCALAPPDATA%\Programs\DSH Office` 就是一份）——会往 `profiles\web\node_modules\@deepseek-ai\` 里复制**一部分**宿主包；这些目录没有可读的 `package.json`，Node 于是对**正好这几个包**报上面那句 "Did you mean"，Loader 加载失败、sidecar 退出 1，UI 只剩 `Bad state`。客户端本来会清理这个目录，但清理写在 `seedClosurePlugins` 里，只在**重新播种**时跑，而播种标记 `.muse-seeded`（内容 `3\t<museRoot>\t<版本>\t<connector mtime>`）在同一个安装路径 + 同一版本下一直有效，所以之后产生的泄漏会一直留着 | 把清理改成每次启动都做：`dsh_sidecar.dart` 新增 `clearLeakedHostPackages()`，在 spawn 之前无条件删掉 `profiles/web/node_modules/@deepseek-ai`（宿主包本来就不允许留在 profile 里，闭包回流目录负责供包），对共用回流目录只删既不是 link、也不是 dsh 托管 proxy（`package.json` 里有 `dsh.moduleFallback`）的条目。本机复现与验证：在 profile 里放 3 个空目录（`dsh-client-ui-cordis`、`dsh-client-ui-workflow-run`、`cordis-plugin-timer`），从 profile 目录 `import.meta.resolve()` 这三个包立刻报同样的错、同目录其它 `@deepseek-ai/*` 正常；删掉这 3 个目录后全部正常。并实测这类泄漏能完整经历一次启动而不被清理（`.muse-seeded` 命中），所以只靠重播种挡不住 |

| 11 | **第 10 条修好、CI 全绿之后仍然报同一个 `SIDECAR_EXIT`**（本机装的 run 11 产物，9/20 14:26 那次启动；log 里一次性失败 **129 个包**，全部 `imported from …\profiles\web\`，每条都带 `Did you mean to import "…/lib/index.js"`；而且这次启动**先**打印了 `dsh web:` 和 muse 插件 `BOUND`，之后才崩） | 第 10 条的清理只覆盖了"整个 `@deepseek-ai` 作用域被复制进来"这一种形态，而 Node 的裸名解析语义比这更狠：解析会**停在第一个含有同名目录的 `node_modules`**，因此**根本不会**再去 `profiles/node_modules` 找（本机状态矩阵实测：profile 里没有该目录 → 走回流目录成功；profile 里有一个空的作用域目录 → 也成功；profile 里有同名目录但**不能解析** → 立刻 `Cannot find package '<绝对路径>/index.js'` + `Did you mean …/lib/index.js`）。"不能解析"包括：没有 `package.json` 的普通目录、有 `package.json` 但 `main`/`exports` 指向的文件不存在（**半拷贝**）、悬空链接、指向另一个安装的链接。而 dsh 自己就会写这种条目：`healProfileModuleFallback`（`dsh-app-boot/lib/index.js:712`）把只被 bundle 需要的包投影成 `profiles/web/node_modules/@deepseek-ai/<pkg>` → junction → `profiles/web/.dsh-module-fallback/node_modules/@deepseek-ai/<pkg>` → 安装闭包；但写投影的 `ensureProfileSymlink`（`:450`）**只要路径已存在就直接 return**，而 `moduleFallbackCurrent` 只校验链接指向，于是坏条目永远不会被修好。共享 home 里的另一份同源代码构建、被中断的安装/拷贝、以及上一版安装留下的投影，都能制造这种条目 | 把"删作用域"升级成"**逐条校验、只留能解析的**"：`clearLeakedHostPackages()` 现在对三个作用域（`profiles/node_modules`、`profiles/web/node_modules`、`profiles/web/.dsh-module-fallback/node_modules`）逐条判断——目标必须是目录、`package.json` 能解析、声明的 `main` 文件（或 `exports`）存在、且目标位于**本次安装** `museRoot` 之内（dsh 自己的 proxy 包按其 `dsh.moduleFallback` 记录保留）——其余一律删除；删除是安全的，因为缺条目会让 `moduleFallbackEntryCurrent` 判否，dsh 启动时的 `healProfilesModuleFallback` 会按**当前**安装重新写一份。另外在启动循环里加了**一次自动重试**：sidecar 因模块解析失败退出时，先重建回流目录再重启一次，这样"启动后才出现的坏条目"也只代价一次重启，而不是让 UI 卡在 `SIDECAR_EXIT`。回归测试 `module fallback repair drops every entry that cannot resolve` 覆盖了上述每一种坏形态 |

第一次跑里 checkout、submodule（成功取到 `ea49d8d`）、Rust/Flutter/Node/pnpm 工具链、
vendor 克隆与 collab 补丁全部通过；第二次跑 Bootstrap 全绿（问题 1、2 修复生效）；
第三次跑 Build 前移到 codegen（问题 3、4、5）；第四次跑 codegen 与引擎资源全过
（`generated sources: 153`、`shipped 23 grammar libraries`），卡在 Rust 核心的链接（问题 6）；
第五次跑链接通过（**rust core done in 1449.2s**，引擎资源 354.5s、codegen 336.6s），
推进到 `@muse packages` 的 harness 缺失（问题 7）；第六次跑在 Bootstrap 里 4 分钟就失败——
harness 已拉到但"是否装了依赖"这个检查被我放在了安装步骤之前，顺序修好后 Bootstrap 全绿；
第七次跑一路通过 codegen（516.8s）、引擎资源（423s）、Rust 核心（1705.9s）、
`@muse packages`（155.9s）和 closure（58.7s），只在最后的 `pack windows client` 被 CMake
generator 拦住（问题 8）；第八次跑同样停在这里，说明第一次对问题 8 的判断（缺 VS 的 CMake
组件）是错的——真正原因是 Flutter 3.27.4 不认识 VS 18，靠诊断 workflow 才查出来；第九次跑
generator 问题解决，一路编译到插件，被 MSVC 14.51 的 `/await` 硬错误拦住（问题 9）。
另外第九次跑里 `cargokit` 的 `resolve_symlinks.ps1` 报过一次 `Get-Item` 找不到
`C:\Users\runneradmin\AppData`（路径在空格处被截断），没有中断构建，先记录待观察。
第十次跑（`35440118665`）全绿：Build 各步走完、产物上传，zip 与安装包随后下载到本机并验证。
把 CI 产物装到本机后暴露了第 10 个问题：DSH sidecar 起不来（`Bad state: DSH sidecar exited with 1`），
根因是 profile 里混进了宿主包（详见上表第 10 条）。修好客户端（client `a31688e`）之后再跑一次 CI，
第十一次运行全绿，产物与安装包都在本机验过（见下文"在本机验证取回的产物"）。

### 第 10 条的复现与验证（打包好的客户端，A/B）

`%APPDATA%\OpenMuse\dsh` 是共享 home，所以测试前把 `profiles\web\.muse-seeded` 设成**该构建自己**的
generation（内容形如 `3\t<museRoot>\t<版本>\t<connector mtime ms>`），让播种逻辑跳过，否则重新播种会把
泄漏清掉、掩盖现象：

| 步骤 | 旧构建（run `35440118665` 产物，装在 `D:\install\OpenMuse`） | 新构建（含 `clearLeakedHostPackages`） |
| --- | --- | --- |
| home 干净时启动 | 正常，末尾 `dsh web: http://127.0.0.1:3080/?token=…` | 正常，同上 |
| 往 `profiles\web\node_modules\@deepseek-ai\` 放 45 个空目录后再启动 | **34 个包导入失败**：`failed to import loader entry timer (@deepseek-ai/cordis-plugin-timer): Cannot find package …`，接着 `dsh: plugin tree failed to load`，**没有** `dsh web:` 输出，sidecar 退出 1 | **0 错误**，`dsh web: http://127.0.0.1:3080/?token=…` |
| 启动一次后那 45 个泄漏目录 | 原样留着（`.muse-seeded` 未变，证明没有重新播种） | 已被删除，且 `.muse-seeded` **仍未变**——是新的清理逻辑干的，不是重新播种 |
| 回流目录 `profiles\node_modules\@deepseek-ai` | 224 个 junction | 224 个 junction，未被误删 |

对应的单元测试在客户端仓库 `test/plugins/dsh_agent/dsh_sidecar_seed_test.dart`
（`a valid seed marker does not keep leaked host packages alive`）；本机 `flutter test test/plugins/dsh_agent/`
48 个用例全过。

### 第 11 条：Node 的解析语义与 dsh 的回流目录（决定性证据）

用闭包自带的 `node.exe` 做状态矩阵（探针脚本放在 `profiles\web\` 里，这样解析起点与 dsh 完全一致——
Node 用**脚本文件所在位置**做基准，不是 CWD；这一点第一次被测错，导致每个用例都"失败"）：

| `profiles\web\node_modules\@deepseek-ai\x` 的状态（回流目录里始终有一份好的 `x`） | `import.meta.resolve('@deepseek-ai/x')` |
| --- | --- |
| 不存在 | ✅ 落到回流目录 |
| 存在但是空的**作用域目录**（里面没有 `x`） | ✅ 落到回流目录 |
| 存在 `x`，没有 `package.json` | ❌ `Cannot find package '…\@deepseek-ai\x\index.js'` + `Did you mean to import "@deepseek-ai/x/lib/index.js"?` |
| 存在 `x\package.json`，但 `main` 指向的文件不存在 | ❌ 同上（**半拷贝**） |
| `x` 是**悬空** junction | ❌ `Cannot find package '@deepseek-ai/x'`（无 `Did you mean`） |
| `x` 是 junction → 完整包 | ✅ |
| junction → junction → 完整包（dsh 的两跳投影） | ✅ |
| junction → 目标丢了 `package.json` | ❌ 同"半拷贝" |

结论：**只要同名目录存在却解析不了，回流目录再好也不起作用**；两类报错文本的差别（有没有 `Did you mean`）
正好区分"半拷贝 / 无清单"和"悬空链接"。14:26 那次日志里的 129 个包**全部**带 `Did you mean`，
也就是说当时 profile 里是一批**半拷贝**条目，而且这次启动**先**成功打印了 `dsh web:`——
说明坏条目是在启动过程中或之后出现的，纯"启动前清一次"挡不住。

dsh 侧对应的代码（`muse/closure/node_modules/@deepseek-ai/dsh-app-boot/lib/index.js`）：

- `healProfileModuleFallback`（`:712`）：`dependencyClosure()` 找出"只被所选 bundle 需要"的包，然后建两级
  junction——`profiles/web/.dsh-module-fallback/node_modules/<pkg>`（`:734` `ensureSymlink`）和
  `profiles/web/node_modules/<pkg>`（`:737` `ensureProfileSymlink`）。
- `ensureProfileSymlink`（`:450`）：`lstatSync(link)` 成功就 `return`——**已存在的条目是什么都不管**。
- `moduleFallbackCurrent` / `moduleFallbackEntryCurrent`（`:642` / `:629`）：只检查链接是否指向解析出的安装目录。
- 反过来 `healProfilesModuleFallbackLocked`（`:669`）在"代次不新"时会对每个包重新 `ensureSymlink`，而
  `ensureSymlink`（`:407`）对**不是**链接、也没有 `dsh.moduleFallback` 记录的目录会直接抛错
  （`dsh: <link> exists and is not a symlink or dsh-managed module proxy`）——所以半拷贝目录必须先由客户端删掉，
  dsh 才能自愈。这也是删除安全的依据：缺条目会让代次判定为否，dsh 会按**当前**安装重写一份。

这也解释了旧修法为什么只对"它看到的状态"有效（本机实测：往 profile 里放一个只有 `package.json` 的
`cordis-plugin-timer`，启动一次即被删掉、启动成功），却挡不住启动后才出现的坏条目。

排查命令（Windows PowerShell，可直接贴；先退出客户端）：

```powershell
$dsh = "$env:APPDATA\OpenMuse\dsh"
# 1) 逐条看两个作用域里有没有解析不了的条目
Get-ChildItem "$dsh\profiles\web\node_modules\@deepseek-ai","$dsh\profiles\node_modules\@deepseek-ai" -Force -ErrorAction SilentlyContinue |
  ForEach-Object {
    [pscustomobject]@{
      Entry       = $_.FullName.Substring($dsh.Length + 1)
      Link        = $_.LinkType
      PackageJson = Test-Path (Join-Path $_.FullName 'package.json')
      EntryFile   = Test-Path (Join-Path $_.FullName 'lib\index.js')
    }
  } | Format-Table -AutoSize

# 2) 用 dsh 自带的 node，以 profile 目录为基准解析（脚本必须放在 profiles\web 里）
$probe = "$dsh\profiles\web\_probe.mjs"
'@'
for (const s of ['@deepseek-ai/dsh-client-hmr','@deepseek-ai/cordis-plugin-timer']) {
  try { console.log('OK  ', s, import.meta.resolve(s)) } catch (e) { console.log('FAIL', s, e.code, e.message.split('\n')[0]) }
}
'@ | Set-Content -Encoding UTF8 $probe
& 'D:\install\OpenMuse\muse\node\node.exe' $probe
Remove-Item $probe -Force
```

第 11 条之后的修法只需要看两件事：报错里有没有 `Did you mean to import`（=半拷贝，profile 里那条目录的
`main`/`exports` 指向的文件没了）、启动后 `profiles/web/node_modules/@deepseek-ai` 是不是又出现了。

**上游（vendors/deepseek-harness）建议**，客户端这边只能做事后清理，根治要改 dsh 自己（都在
`@deepseek-ai/dsh-app-boot/lib/index.js`）：

1. `ensureProfileSymlink`（`:450`）应与 `ensureSymlink` 一样**校验后再决定**：已存在的路径若是普通目录、
   悬空链接，或指向的包不能解析，就删掉重建，而不是"存在即返回"。
2. `moduleFallbackEntryCurrent`（`:629`）应把"解析得开"纳入判定（至少检查 `package.json` 与声明的入口），
   否则半拷贝条目会被当成"当前代次"，永远不会被 `healProfilesModuleFallbackLocked` 重写。
3. `ensureModuleProxy`（`:548`）写 proxy 时应先写临时目录再原子改名，避免中断留下"有清单没入口"的目录。
4. 更彻底的一条：**一个 home 只服务一份安装**。同一个 `%APPDATA%\OpenMuse\dsh` 被两份同源代码构建
   （本机的 OpenMuse 与 `%LOCALAPPDATA%\Programs\DSH Office`）共用时，两边的回流目录会互相覆盖。
   客户端已经支持 `MUSE_DSH_HOME` 指定独立 home，产品侧要不要默认隔离需要单独决定。

## 故障排查

| 现象 | 原因 / 处理 |
| --- | --- |
| `frontend/client is empty` | client commit 没推到 `openmuseai/muse-client`，见上文前置条件 |
| `the desktop packs require Flutter 3.27.x` | 工具链版本不对；脚本会读 `FLUTTER_HOME`，也可本地导出 |
| `cargo make` 找不到 | bootstrap 会自动 `cargo install cargo-make --version 0.37.18`；已装其他 0.37.x 也能用，只提示不重装 |
| 语法高亮 DLL 数量为 0 | `hx --grammar fetch/build` 需要网络；失败时只提示，构建继续（Helix 仍能开文件） |
| closure 相关报错 | 默认复用入库 tarballs（`--skip-pack`）；harness（`vendors/deepseek-harness`）现在由 bootstrap 统一拉取**并安装依赖**，要重打 tarball 再开 `rebuild_closure` |
| closure 步骤 `npm error code EINTEGRITY … wanted sha512-X but got sha512-Y (N bytes)` | lock 里钉了**本次构建自己产出**的 `tarballs/muse/**` 的哈希（见上文"可复现性说明"）。删掉 `tmp/muse-closure/package-lock.json` 里这些 `file:` 条目的 `integrity` 字段即可；注册表依赖与 `dsh`/`vendor` tarball 的条目要保留 |
| `error C2338 … /await … <experimental/coroutine> … are deprecated by Microsoft` | VS 18 的 MSVC 14.51 把 C++/WinRT 的 `/await` 弃用从警告升级成错误。`build-windows.ps1` 的 `pack windows client` 会通过 `CXXFLAGS` 定义 `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS`；手工复现时要在第一次 configure **之前**把该变量设进环境（CMake 只在首次 configure 时读取它，之后改无效，需删掉 build 目录重配） |
| `Generator Visual Studio 16 2019 could not find any instance of Visual Studio` | 机器上只有 VS 18（2026），而所用 Flutter 的 `cmakeGenerator` 不认识 18（3.27.4 上游只认 17，其余兜底 2019）。bootstrap 会自动给 SDK 补上并重编 tools 快照；本机遇到时同样在 `packages/flutter_tools/lib/src/windows/visual_studio.dart` 的 switch 里加 `18 => 'Visual Studio 18 2026',`，再删除 `bin/cache/flutter_tools.stamp` 让 Flutter 重编；或者换成已支持 VS 18 的 Flutter 版本。先用 `scripts/ci/diagnose-windows-vs.ps1 -CheckBuild` 确认是不是这一类问题 |
| `Cannot find type [System.Net.Http.HttpClientHandler]` | Windows PowerShell 5.1 默认不加载 `System.Net.Http`。`lib/github.ps1` 现在会先 `Add-Type -AssemblyName System.Net.Http`；自己写脚本时同理 |
| 首次启动弹更新提示 | WinSparkle 的 appcast 404（该版本未发 release），本机已知现象 |
| 客户端起来但侧边栏一直连不上，日志尾部是 `SIDECAR_EXIT` / `Bad state: DSH sidecar exited with 1` | 先读 `%APPDATA%\OpenMuse\dsh-sidecar.log` 的最后一段。若是 `ERR_MODULE_NOT_FOUND` + `Did you mean …/lib/index.js`，就是 profile 里混进了宿主包（上表第 10 条）：删掉 `%APPDATA%\OpenMuse\dsh\profiles\web\node_modules\@deepseek-ai` 再启动即可，带该修复的客户端每次启动都会自动清。同一个 DSH home 被多个构建共用时容易反复出现（本机还装了同源代码的 `%LOCALAPPDATA%\Programs\DSH Office`），诊断时可以用 `MUSE_DSH_HOME=<空目录>` 起一个隔离 home 对照 |
| 想确认是不是"工具链/产物"的问题 | `MUSE_DSH_HOME=<空目录>` 起一次客户端：这一次会走完整的首次播种 + 回流链接创建，能看到 `profiles/web/node_modules/@muse` 21 个条目、`profiles/node_modules/@deepseek-ai` 224 个 junction，日志里出现 `dsh web: http://127.0.0.1:3080/?token=…` 与 muse 插件 `BOUND` 即正常。新 home 能起来、旧 home 不能，问题就在 home 的残留状态，不在产物 |

## 已验证 / 未验证

已验证 —— 本机（Win11 + Windows PowerShell 5.1）：

- 全部脚本 `Parser::ParseFile` 无错；YAML 可被 `yaml.safe_load` 解析；`scripts/ci/**` 保持纯 ASCII。
- `fetch-vendors.ps1` 在**空目录**里从零跑通：三个仓库按 commit clone 成功（helix blobless 仅 9.5 MB）、
  collab 补丁与 `flutter_pty` 补丁应用成功、ioffice 替身就位；与已验证的 `vendors/` 对比：
  HEAD pin 全部一致、`view.rs` 逐字节一致、`flutter_pty_win.c` 仅换行符不同、ioffice 0 差异。
- `bootstrap-windows.ps1` 退出码 0（含 `fetch-vendors -WithHarness` 与 harness 的 `pnpm install`），
  逐项报告 VS / Python / Node / pnpm / Flutter。
- `build-windows.ps1 -DryRun` 退出码 0，且对 39329 个文件做前后指纹比对，**零改动**。
- `build-muse-closure.py --skip-pack` 退出码 0：@muse 包全部重打、`npm install` 装完 779 个包、
  入口 `closure/node_modules/@deepseek-ai/dsh/lib/bin.js` 就位。
- `download-artifacts.ps1`：token 解析（40 位 PAT）、run 查询、路径推导都通；无产物的 run
  明确报错并退出 1；对第十次运行的真实产物下载 403.9 MB、逐文件核对哈希、解压全部成功。

已验证 —— GitHub `windows-latest` 上的真实运行（每个失败点都变成了下一处的修复）：

- 工具链：VS 18 Enterprise、Python 3.12.10、Node 24.20.0、pnpm 11.7.0、Flutter 3.27.4、cargo 1.98.1。
- `verifying the vendor tree` 与 codegen：`generated sources: 153`（本机同口径 154，一致），
  第七次跑耗时 516.8s。
- `engine assets`：`hx` 编出、`shipped 23 grammar libraries`、helix 1461 文件 / 82 MB、
  viewer 190 文件 / 21.8 MB、`runtime.tar` 生成，第七次跑耗时 423s。
- `rust core`：第五次跑 1449.2s、第七次跑 1705.9s 通过（问题 6 的链接器修复生效）。
- `@muse packages`：第七次跑 155.9s 通过（问题 7 的 harness 修复生效）。
- `muse closure`：第七次跑 58.7s 通过，`--skip-pack` 复用了入库 tarball，npm 重装的
  `dshmarket` 是当时最新的 **1.48.0**（入库的是 1.47.0，这就是"closure 版本会漂移"那条说明的实例）。
- bootstrap 的 harness `pnpm install` 在 runner 上成功（run 35430690366 实测）。
- 快速失败：缺 harness 或未安装依赖会在约 4 分钟内退出，而不是跑到第 40 分钟。
- `diagnose-windows.yml` 这条分钟级诊断链路本身可用，并用来定位问题 8：打补丁**前**，
  镜像上 `flutter doctor -v` 能识别 VS、三条 vswhere 查询都返回实例、两个必需组件都在，
  而空项目的 `flutter build windows` 一秒失败；bootstrap 打上补丁并重编 tools 快照**后**，
  同一条命令 **45.2s 成功**（`Built build\windows\x64\runner\Release\vs_diag.exe`）。
  也就是说这条修复在 runner 上已经端到端验证过，而不只是"改动看起来对"。
- **第十次运行 `35440118665` 全绿**：`pack windows client` 661.2s 跑完（问题 9 的
  `CXXFLAGS` 修复在真实插件编译上生效），`verify portable build` 5.5s 通过，zip 与安装包
  都上传成功。这一跑还顺带说明：`rust core` 从 1705.9s 降到 1575.8s 只是机器波动，缓存仍未命中。
- 取回的产物在本机跑得起来（见上文"在本机验证取回的产物"）：解压 37 650 文件 / 776 MB，
  交付物哈希一致，进程启动并拉起自带 `hx.exe` + ConPTY，`--packed` 探针能让自带引擎渲染出文件，
  应用日志记录到 workspace 打开与索引完成。

未验证：

- 像素级 UI 与 UIA 控件树：本会话的 UIA COM 未注册、抓图只能拿到白屏（对本机构建的 exe
  结果逐字节相同，见上文），所以"界面长什么样"这一层在 CI 产物上没有得到独立证据。
- 安装包只校验了 sha256，没有在本机跑一次 `OpenMuse-windows-x64-setup.exe` 安装并启动。
- 全新机器上完全不依赖缓存的构建。按域缓存上线前的那些 run，Rust 缓存从未命中过
  （`rust-cache` 因 `vendors/helix` 不存在而中断，见上文）；现在由 rust 域显式缓存
  `rust-lib/target/x86_64-pc-windows-msvc`，命中情况会写进 `build-info.txt` 的 `domains:` 行。
- `cargokit` 的 `resolve_symlinks.ps1` 在第九次跑里报过一次 `Get-Item` ItemNotFound
  （路径在 `C:\Users\runneradmin\AppData` 的空格处被截断），没有中断构建，第十次跑也没再出现，
  暂不处理。

## 之后接 Linux / macOS

同一套约定：`scripts/ci/bootstrap-<os>.sh` + `scripts/ci/build-<os>.sh` 作为唯一入口，
workflow 只负责装工具链和上传。

macOS 已经接上，见 [macos-ci.md](./macos-ci.md)：`.github/workflows/macos-build.yml`、
`scripts/ci/bootstrap-macos.sh`、`scripts/ci/build-macos.sh`、`scripts/ci/remote-build-macos.sh`。
打包逻辑仍在 `frontend/client/scripts/pack-macos-client.py` 和
`frontend/client/scripts/lib/muse-macos.sh`，没有搬进 YAML。

Linux 同理，还不在本仓库里。
