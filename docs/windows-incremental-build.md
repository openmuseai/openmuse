# Windows CI 增量构建方案（按域复用上次产物）

目标：把 Windows 出包从"每次全量约 55 分钟"改成"只有真正改动的域才重编，其余复用上次
成功构建的产物"。约束不变：**构建逻辑留在 `scripts/ci/*` 里，workflow 只做工具链准备、
缓存搬运和产物上传**（`actions/cache` 的 restore/save 属于搬运，不属于构建逻辑）。

> **状态：已实现**（外层仓库 `06148ed`；第 1、2、3、4、5、6、9、10 节可直接对照代码）。
> 落地文件：`scripts/ci/lib/domains.ps1`（指纹 + 复用判定 + 标记）、
> `scripts/ci/domain-fingerprints.ps1`（导出 workflow 用的 cache key）、
> `scripts/ci/build-windows.ps1 -DomainCacheDir/-ForceRebuild`（跳过与记录）、
> `scripts/ci/prune-caches.ps1`（10 GB 额度清理）、
> `.github/workflows/windows-build.yml`（每域 restore/save）。
>
> 与最初设计的差异，都是实测逼出来的：
>
> 1. **`Swatinem/rust-cache` 被整段删掉**（第 7 节的 P0 就是它），rust 域改成显式缓存
>    `rust-lib/target/x86_64-pc-windows-msvc`。
> 2. 只缓存 **codegen / assets / rust / flutter** 四个域；`plugins`（约 2.5 分钟）、
>    `dsh` closure（约 1 分钟）出包时重建更划算，指纹仍然计算并记录，便于日后加缓存。
> 3. 指纹在 **Bootstrap 之后** 计算：Flutter/Rust/MSVC/`vendors/` 都是域输入，早算会得到
>    `flutter=absent` 这类假值，导致 key 与标记对不上、缓存永远不命中。
> 4. `pack` 阶段用打包库已有的 `--skip-app-build` 复用 Flutter 产物（它会先校验
>    `build\windows\x64\runner\Release\OpenMuse.exe` 存在），不单独缓存最终产物，
>    避免把"输出"当"输入"缓存而掩盖打包回归。
>
> **已实测**（第 12 节）：全量 69 分钟 → 四个域全复用 **10 分钟**（run D，`0c9f8d3`），
> `rust core` 2115s → 0s、engine assets 463s → 0s、codegen 367s → 4s；同一 commit 的
> 复用产物与重建产物**逐字节一致**（37653 个文件，0 差异，见 12.4）。

## 1. 现状：钱花在哪（run 10 / run 11 实测）

| # | 阶段 | 命令入口 | run 10 耗时 | run 11 耗时 |
| --- | --- | --- | --- | --- |
| 1 | preflight + bootstrap | `bootstrap-windows.ps1` | 全流程前 ~190s | 70s |
| 2 | codegen | `frontend/scripts/code_generation/generate.cmd` + `apply-brand.py` | 450.1s | — |
| 3 | engine assets | Helix `hx.exe` + runtime + 23 个语法库、open-file-viewer | 376.2s | — |
| 4 | **rust core** | `run_muse_step.py core`（cargo make，profile `production-windows-x86`） | **1575.8s** | — |
| 5 | @muse packages（Plugin） | `run_muse_step.py packages` | 143.1s | — |
| 6 | muse closure（DSH） | `build-muse-closure.py --skip-pack` | 50.0s | — |
| 7 | **pack windows client** | `pack-windows-client.py`（Flutter build + 便携树 + zip + Inno） | **661.2s** | 645.3s |
| 8 | verify + artifacts | `verify-windows-portable.py` | 8.9s | 17.3s |
| — | 合计（Build 步） | | 3265s | 3401s |

run 11 的 job 是 62 分 26 秒（`Build` 3401s，其中含 checkout 后的工具链步骤）。

结论：**rust core（26 分钟）和 pack（11 分钟）占掉 70%**，而这两块恰恰是"输入没变就不该重跑"的
典型。codegen + engine assets（约 14 分钟）同理。

各域产物的实际体积（本机测得，用于缓存预算）：

| 域 | 产物路径 | 体积 |
| --- | --- | --- |
| rust core | `frontend/client/frontend/rust-lib/target/x86_64-pc-windows-msvc/release/` | 4.0 GB（整个 target 5.76 GB） |
| rust 交付物（只需要这个） | 同上 `dart_ffi.dll` | 62 MB |
| codegen | `appflowy_flutter/lib/**/*.g.dart` + `*.freezed.dart` | 154 个文件 / 9 MB |
| engine assets | `appflowy_flutter/assets/engines/`（helix 81.5 MB + viewer 21.8 MB） | 103 MB |
| Flutter 构建目录 | `appflowy_flutter/build/windows/` | 489 MB（其中 `runner/Release` 252 MB） |
| Plugin（@muse） | `middlewares/dsh/**`（含 pnpm `node_modules`） | 1.47 GB |
| DSH closure | `tmp/muse-closure/node_modules` | 342 MB |
| 本地下载缓存 | `frontend/client/dist/cache`（Node、npm cache、Inno Setup） | 257 MB |
| pack 产物 | `frontend/client/dist/windows/`（便携树 785 MB + zip 260 MB + 安装包 154 MB） | 1.2 GB |

## 2. 域划分与依赖图

按你说的三层再细分，每个域独立可复用：

```
codegen ──┐
assets  ──┤
          ├─> pack(Flutter host) ──> zip/installer ──> artifacts
rust-core ┘        ▲
                   │
plugins ──> dsh-closure ─┘        （closure 提供 <app>/muse/**）
```

| 域 | 名称 | 输入（决定是否重建） | 产物 |
| --- | --- | --- | --- |
| `codegen` | 生成 Dart 源 + 品牌 | client 提交、`pubspec.lock`、`apply-brand.py`、品牌配置 | 154 个生成文件 + 品牌产物 |
| `assets` | 引擎资源 | `vendors/helix`、`vendors/open-file-viewer` 的提交、语言选择表、esbuild 版本 | `assets/engines/**` |
| `rust` | **Host-Rust** | `frontend/client/frontend/rust-lib` + `frontend` 树的提交、`Cargo.lock`、`rustc -V`、`cargo profile`、`vendors/helix` 提交、MSVC 工具集版本 | `dart_ffi.dll`（+ target 目录用于增量编译） |
| `plugins` | **Plugin**（@muse） | `middlewares/**` 提交、pnpm-lock、node/pnpm 版本 | 各包 `dist/**` |
| `dsh` | **DSH**（closure） | `tmp/muse-closure`（tracked tarball 的哈希）、dsh 版本、node/pnpm 版本 | `tmp/muse-closure/node_modules`、`dist/cache` |
| `flutter` | **Host-Flutter** | client 提交 + codegen + assets + 品牌、Flutter SDK 版本、MSVC/SDK/CMake/Ninja 版本 | `appflowy_flutter/build/windows/**` |
| `pack` | 打包 | 以上全部 + `pack-windows-client.py`、`inno_setup_config.iss` | 便携树 + zip + 安装包 |

关键点：**`flutter` 与 `pack` 分开**。`flutter` 缓存的是 Flutter/CMake 构建目录（489 MB），
输入没变就能省掉 645s 里的大部分编译；`pack` 缓存的是最终交付物，只有在"所有上游都命中"时
才会命中，用来做"完全复现同一次构建"。

## 3. 指纹（key）怎么算

新增 `scripts/ci/domain-fingerprints.ps1`：只算 key，不做构建，把结果写到 `$GITHUB_OUTPUT`：

```powershell
pwsh scripts/ci/domain-fingerprints.ps1 -Profile release -CargoProfile production-windows-x86
# 输出（示例）
# rust=<sha256>
# plugins=<sha256>
# dsh=<sha256>
# codegen=<sha256>
# assets=<sha256>
# flutter=<sha256>
# pack=<sha256>
```

每个 key 都是 `sha256(规范化后的清单)`，清单由三类组成：

1. **源码身份**（用 git 对象，不读文件内容，快且稳）
   - 外层仓库提交 `git rev-parse HEAD`（CI 上是 `github.sha`）
   - client 子模块提交 `git -C frontend/client rev-parse HEAD`（就是 gitlink）
   - 子树：`git -C <repo> ls-tree -r -z <commit> -- <paths>`，把输出排序后一起哈希
     （只列该域相关路径，例如 rust 只列 `frontend/rust-lib`、`frontend/Makefile.toml`、`frontend/rust-toolchain.toml`）
   - vendors：`vendors/helix`、`vendors/open-file-viewer`、`vendors/AppFlowy-Collab`、
     `vendors/flutter_pty`、`vendors/deepseek-harness` 的提交 + `flutter_pty-win.patch` 的哈希
   - closure 的 tarball：`tmp/muse-closure/tarballs/**` 的文件哈希（278 个文件 / 9 MB，很快）
2. **工具链身份**（工具链一变，产物不再可信）
   - `rustc -V`、`cargo -V`、`cargo make --version`、Flutter `--version --machine`、
     `node -v`、`pnpm -v`
   - MSVC 工具集/Windows SDK/CMake/Ninja：`vswhere -latest -property installationVersion` +
     `VC\Tools\MSVC\<ver>`、`Windows Kits\10\Include\<ver>`、`cmake --version`、`ninja --version`
     （runner 镜像每月更新 VS，漏了这一项就会复用上个月编译的 MOC/CMake 产物）
3. **参数身份**：`-Profile release|debug`、`CargoProfile`、`rust_targets`、`Selection`（语言表）、
   `CXXFLAGS` 注入值、`PYTHONUTF8` 等会改变输出的环境变量。

`pack` 的 key 直接由其它 6 个 key + `pack-windows-client.py`/`verify-windows-portable.py`/
`inno_setup_config.iss` 的哈希组合而成 —— 只要有一个上游变了，`pack` 就不会误命中。

## 4. 缓存布局与 YAML 接线

缓存全部走 `actions/cache/restore` + `actions/cache/save`，key 来自上一步脚本的输出；YAML 里
不出现任何构建命令（除既有的 `build-windows.ps1` 调用）。

| 域 | 缓存路径 | 压缩后估算 | key | 命中后的行为 |
| --- | --- | --- | --- | --- |
| `rust` | `frontend/client/frontend/rust-lib/target/x86_64-pc-windows-msvc/release/dart_ffi.dll` | ~25 MB | `win-rust-<fp>` | `build-windows.ps1` 自动 `-SkipCoreBuild` |
| `codegen` | `appflowy_flutter/lib` 的 154 个生成文件 + 品牌产物清单 | ~10 MB | `win-codegen-<fp>` | `-SkipCodegen` |
| `assets` | `appflowy_flutter/assets/engines/**` | ~50 MB | `win-assets-<fp>` | `-SkipEngineAssets` |
| `plugins` | `middlewares/dsh/**/dist/**` + pnpm store | ~300 MB | `win-plugins-<fp>` | `-SkipPackages` |
| `dsh` | `tmp/muse-closure/node_modules` + `frontend/client/dist/cache`（Node/npm/Inno） | ~150 MB | `win-dsh-<fp>` | `-SkipClosure` |
| `flutter` | `appflowy_flutter/build/windows/**` | ~200 MB | `win-flutter-<fp>` | pack 步走增量编译 |
| `pack`（可选） | `frontend/client/dist/windows/**` | ~700 MB | `win-pack-<fp>` | 直接进入 verify/artifacts |

预算：GitHub 每个仓库 10 GB。当前已用 6.0 GB（Windows/macOS 各一套 Flutter SDK 与 rust-cache，
其中 macOS 的 3 GB 属于另一条流水线）。上表中 P1+P2 全部加起来约 0.8 GB，**在预算内**；
`pack` 那 0.7 GB 属于 P3，先不做，或者做成"只在 `workflow_dispatch` 且输入
`reuse_pack=true` 时启用"。

需要配套的修剪：缓存按 key 累积（同名 key 不会重复保存，但改一次输入就多一份），
定期用
`GET /repos/{o}/{r}/actions/caches` + `DELETE /repos/{o}/{r}/actions/caches/{id}`
删掉 7 天内没命中的 `win-*` 条目（脚本 `scripts/ci/prune-caches.ps1`，目前**还没接进 workflow**，
要手动跑；见第 11 节的跨机器注意事项）。

## 5. 构建脚本要改什么

1. `build-windows.ps1` 增加 `-DomainCacheDir <dir>`（默认 CI 上取 `$env:RUNNER_TEMP\domain-cache`）：
   每一步开始前读 `<dir>/<domain>.json`，里面的 `fingerprint` 与期望值一致就跳过该步，
   否则执行、成功后写回 `{fingerprint, builtAt, toolVersions}`。这样"跳过"是**脚本自己判断**的，
   YAML 只负责把缓存目录搬进来搬出去。
2. `pack-windows-client.py` 增加 `--skip-flutter-build`（构建目录已由缓存恢复时只做组装、
   zip 与 Inno），并把"是否复用了构建目录"写进 `build-info.txt`。
3. `build-info.txt` 增加一行 `domains: rust=cache,plugins=cache,dsh=cache,codegen=build,assets=cache,flutter=cache`
   —— 出问题时第一眼就能看出这包是不是复用出来的。
4. 新增 `-ForceRebuild`：忽略域缓存全量构建。

## 6. 正确性护栏（比速度更重要）

1. **指纹必须覆盖全部输入**；漏项的后果是"看起来成功、其实陈旧"的包。为此：
   - 每个域在 CI 里打印命中/重建与关键输入（`rust fp=… toolchain=1.90.0 msvc=14.51.36231`），
     摘要进 job summary；
   - 每周一次（或 `cron`）跑一次 `-ForceRebuild` 的全量构建做对照；
   - 发布（`push tags: v*`）时**强制全量**：正式包不复用缓存，避免"缓存里是脏产物"。
2. **工具链必须在指纹里**（rustc/Flutter/node/pnpm/MSVC/SDK/CMake/Ninja）。runner 镜像更新是
   最常见的"输入没变但产物该变"的场景。
3. **不做"猜测式"部分复用**：不做"只把某个中间目录拷回来"这种半吊子做法；域要么整体命中、
   要么整体重建。rust 的 target 目录是唯一的例外，因为它本身就是 Cargo 的增量缓存（交给
   `Swatinem/rust-cache` 管，见第 7 节）。
4. 缓存命中必须伴随**产物校验**：`verify-windows-portable.py` 与 SHA256SUMS 仍然每次都跑
   （约 15s，不能省）。

## 7. P0：rust core 为什么没被 rust-cache 救到（已定位，已修）

**结论：不是保存时机问题，也不是 target 目录不对——是 `Swatinem/rust-cache` 那一步自己报错了。**

```
Workspaces:
    D:\a\openmuse\openmuse\frontend\client\frontend\rust-lib
    D:\a\openmuse\openmuse\vendors\helix
Restore Key:
    v0-rust-windows-x64-Windows_NT-x64-0f19b2cb
Cache hit for: v0-rust-windows-x64-Windows_NT-x64-0f19b2cb
Cache Size: ~1297 MB (1360124049 B)
Cache restored successfully
...
Error: The cwd: D:\a\openmuse\openmuse\vendors\helix does not exist!
    at ToolRunner.<anonymous> (file:///D:/a/_actions/Swatinem/rust-cache/v2/dist/cleanup-BWEbZ6YT.js:29708:35)
```

`vendors/` 由 `scripts/ci/fetch-vendors.ps1` 还原、在 **Bootstrap** 步骤里才出现，而 rust-cache
被放在 Bootstrap **之前**，于是它连"要缓存哪些目录"都算不出来，动作中途抛错：

- 恢复的那 1297 MB **基本只是 `~/.cargo` 的 registry/git**（依赖下载缓存），
  `rust-lib/target` 并不在其中；
- 保存路径同样被打断，所以 target 从来没进过缓存——这正好解释了"命中却依然 28 分 36 秒全量重编"。

修法（本轮直接落地）：删掉这个 action，rust 域自己缓存
`frontend/client/frontend/rust-lib/target/x86_64-pc-windows-msvc`，key 用第 3 节的指纹，
并在**构建成功之后**由 `actions/cache/save` 保存；`*.pdb` 在保存前删掉（约 122 MB，
cargo 不会再读），整域包体从 4.0 GB 降到约 3.9 GB。

`plugins`/`dsh` 两个域保留"每次重建"（合计约 3.5 分钟），只记录指纹，不占额度。

顺带评估过 **sccache**（`mozilla-actions/sccache-action` + `RUSTC_WRAPPER=sccache`）：它按编译单元
缓存，能覆盖"同一域内改一个小 crate"的场景。域缓存的粒度够用之前先不上，因为 sccache 与
`actions/cache` 共用同一个 10 GB 预算，两层缓存会互相挤占。


## 8. 预期收益（按"这次改了什么"）

以 run 11 的 3401s（Build）为基线，"跳过"的时间用 run 10 的分步数字估算：

| 场景 | 命中 | 重建 | 预计 Build 时长 | 省 |
| --- | --- | --- | --- | --- |
| 只改文档 / CI 脚本（不动任何构建输入） | 全部（含 pack） | 无（只 verify + artifacts） | ~1 分钟 | **~56 分钟** |
| 只改 Dart/UI（Flutter host） | rust、plugins、dsh、assets | codegen 的 build_runner 部分 + flutter/pack | ~15-20 分钟（P0 修好后 rust 不算） | ~35 分钟 |
| 只改 Rust 核心 | codegen、assets、plugins、dsh | rust + pack（dart_ffi 变了要重链） | ~25-30 分钟（含 rust 增量） | ~25 分钟 |
| 只改 @muse 插件 | codegen、assets、rust | plugins + dsh + pack | ~20 分钟 | ~35 分钟 |
| 只改 DSH/harness 或 closure tarball | 其余 | closure + pack | ~20 分钟 | ~35 分钟 |
| 全改 / 发布 tag | 无 | 全部 | ~55-57 分钟 | 0（不比现在差） |

前提是 P0 也解决：否则"改 Dart"这一行仍然要付 26 分钟的 rust core。

## 9. 实施顺序（每步都能独立验收）

| 阶段 | 内容 | 验收标准 |
| --- | --- | --- |
| **P0** | 诊断并修好 rust-cache 不生效（第 7 节） | 连续两次相同输入的 run，第二次 `rust core` ≤ 300s，日志出现 `Cache restored from key` |
| **P1** | `domain-fingerprints.ps1` + rust/codegen/assets 三个域的 restore/save 与脚本跳过；`-ForceRebuild`；`build-info.txt` 记录命中情况 | 只改 docs 的 run：`rust/codegen/assets` 显示 `cache`，Build ≤ 20 分钟，产物哈希与全量构建一致 |
| **P2** | plugins/dsh 域（含 pnpm store、`dist/cache`）+ 修剪脚本 | 只改 Dart 的 run：四个域 `cache`，Build ≤ 20 分钟 |
| **P3** | flutter/pack 域（`--skip-flutter-build`）、tag 强制全量、job summary 摘要 | 同一 commit 连续跑两次，第二次 ≤ 3 分钟且 zip/installer 哈希一致 |
| **P4** | 评估 sccache 与自托管 runner | 改一个 crate 的 run：`rust core` ≤ 5 分钟 |

每一阶段都必须能回答："这次为什么复用了？"——由 `build-info.txt` 的 `domains:` 行与 job summary
给出，而不是靠猜。

## 10. 风险与边界

- **缓存污染**：缓存是"上次成功构建的产物"，一旦某次构建实际是坏的却成功了（例如 Flutter 静默
  跳过了某个插件），缓存会把它扩散。缓解：每个域命中后仍然跑该域的**校验**（`verify`、`hx --version`、
  `dart_ffi.dll` 的导出符号检查），并把校验结果写进 `build-info.txt`。
- **并发**：workflow 已用 `concurrency.group: windows-build-${ref}` 且 `cancel-in-progress: false`，
  同分支不会并发写同一份缓存；不同分支共用 key 时按输入取，天然只命中相同输入的缓存。
- **额度**：超过 10 GB 时 GitHub 淘汰最久未使用的条目——所以"小而值钱"的域（rust dll、codegen、
  assets）优先于"大而不值钱"的（pack 整包）。P3 上线前先看 `cache/usage`。
- **不做的**：不做跨仓库共享缓存、不在 YAML 里写构建命令。
- **唯一的例外**：`codegen` 域的产物（`*.freezed.dart` / `*.g.dart`）就写在被跟踪的
  `appflowy_flutter/lib`、`packages` 里，build_runner 不提供独立输出目录，所以这个域必须缓存
  源码树。安全性来自两点：指纹覆盖的是**提交后的树对象哈希**（`git rev-parse HEAD:<path>`），
  命中即代表"这棵树与上次成功的输入逐字节相同"；`pub get`/品牌脚本在复用时照常执行，不依赖
  缓存里的状态。其余三个域只缓存纯产物目录，不涉及源码。

## 11. 怎么跑、怎么验证

本地（不需要 CI）：

```powershell
# 看每个域的指纹（与 workflow 的 cache key 同源）
pwsh scripts/ci/domain-fingerprints.ps1 -Root .

# 试跑：打印每个域"复用/重建"的决定，不执行真实构建
pwsh scripts/ci/build-windows.ps1 -Root . -SkipTests -DryRun -DomainCacheDir .muse-domain-cache

# 强制全量（忽略所有缓存）
pwsh scripts/ci/build-windows.ps1 -Root . -SkipTests -ForceRebuild -DomainCacheDir .muse-domain-cache

# 清理再也命中不了的缓存（先 -DryRun 看清单）
pwsh scripts/ci/prune-caches.ps1 -DryRun
```

**修剪只能在 runner 上做（或在工具链与 runner 一致的机器上）。** 指纹里含**本机工具链版本**
（Flutter / MSVC / Rust），所以开发机算出的"当前 key"和 runner 的不是同一套：2026-09-21 在本机
dry-run，脚本把 runner 刚存下的 `win-codegen-1c05cf39…` / `win-rust-000be1c3…` /
`win-flutter-4128f6c3…` 全部列为待删，还打算删掉 `win-assets-014ed669…` —— 而后者正是 runner
**当前在用**的 assets 缓存（run H 刚刚 restore 的就是它，只是本机指纹算出的是另一个值）。
脚本现在有两道护栏：默认 `-MinAgeHours 6` 不碰新条目，并且不在 GitHub Actions 里跑时会打印警告；
但 6 小时后这些"假过期"条目仍会被本机判死，所以跨机器修剪要显式 `-DryRun` 复核清单。

CI 上的验收步骤（两个 run，输入完全不变）：

1. **run A**：改动落地后第一次跑 → 四个域全部 `rebuild`，构建成功后 `Save * cache` 各写一条；
2. **run B**：同一个 commit 直接再 dispatch 一次 → 期望四个域 `reuse`，
   `Build` 步骤出现 `reused (domain cache)`、`--skip-app-build`，
   `build-info.txt` 的 `domains:` 行是 `reused=codegen,assets,rust,flutter rebuilt=none`；
3. **耗时对比**：run A / run B 的 job 墙钟时间与每个步骤的 `done in Ns`；
4. **产物一致性**：两次 run 的 `dart_ffi.dll`、`data\app.so`、`OpenMuse.exe` 哈希必须相同
   （缓存的产物就是上次全量构建的产物，若不同说明有东西没被指纹覆盖 → 立即查第 3 节）。

第 4 条是这套方案真正的验收标准：**快**可以靠少做事，**一致**才说明"少做的事确实不需要做"。

## 12. 实测（2026-09-20，`windows-latest`）

四个 run，都用 `workflow_dispatch` 的默认输入（`release` / `x86_64-pc-windows-msvc` / `skip_tests=true`）：

| run | commit | 复用情况 | job 墙钟 | `Build` 步骤 |
| --- | --- | --- | --- | --- |
| A 填充缓存 | `06148ed` | `rebuilt=codegen,assets,rust,flutter` | 69 min | 63 min |
| B 增量（失败） | `751c016` | 四域全部 `reuse`，但 `apply-brand.py` 报错（见下） | 5 min | — |
| C 只重建 codegen | `0c9f8d3` | `reused=assets,rust,flutter rebuilt=codegen` | 18 min | 12.4 min |
| **D 全部复用** | `0c9f8d3` | `reused=codegen,assets,rust,flutter rebuilt=none` | **10 min** | **5.4 min** |

### 12.1 `Build` 步骤内部（秒）

| 阶段 | A 全量 | C（重建 codegen） | D（全复用） |
| --- | --- | --- | --- |
| preflight | 1.2 | 1.1 | 0.9 |
| code generation and brand files | 367.4 | 321.9 | **4.2** |
| engine assets（Helix + viewer） | 463.4 | **0.2** | **0** |
| rust core | 2115.3 | **0** | **0** |
| @muse packages | 151.6 | 128.0 | 96.8 |
| muse closure | 51.1 | 55.3 | 30.0 |
| pack windows client | 615.2 | 227.4 | 186.7 |
| verify portable build | 5.8 | 4.8 | 4.3 |
| artifacts | 0.7 | 0.7 | 1.1 |

三个被缓存的域（codegen、assets、rust）在 D 里合计从 49 分钟降到 4 秒。**剩下的时间都不在缓存的域里**：
D 的 10 分钟里，`Build` 只有 5.4 分钟（pack 187s + @muse 97s + closure 30s），另外 4.6 分钟是
Flutter action 装 SDK（120s）、Bootstrap 取 vendors（65s）、四个 restore（19s）、Checkout（12s）、
上传（11s）和收尾。

顺序上也能看出 cache key 是对齐的：D 的四个 `Restore` 全部 `Cache restored from key`，
`Save` 全部跳过（`cache-hit == true`），而 A 的四个 `Restore` 全是 `Cache not found` 且构建后
四个 `Save` 各写了一条。

### 12.2 缓存条目实际体积

zstd 压缩后比目录小得多，预算比设计时估计的宽裕：

| 域 | 目录 | 缓存条目 |
| --- | --- | --- |
| codegen（lib + packages + 生成的语言文件/图标） | ~23 MB | 42 MB（含各 package 的 `.dart_tool`） |
| assets（assets/engines） | ~103 MB | 19 MB |
| rust（`target/x86_64-pc-windows-msvc`，已删 `.pdb`） | ~3.9 GB | 615 MB |
| flutter（`build/windows`） | ~489 MB | 113 MB |

四个域合计约 0.8 GB（外加 Flutter SDK 与 pub 的既有条目），远低于 10 GB 额度——所以
"cache 太贵所以少缓存几个域"这个前提并不成立，真正的限制是**复用正确性**，不是空间。

### 12.3 踩过的坑（都留在代码和本节里）

1. **`Swatinem/rust-cache` 完全没生效**（第 7 节）：它在 Bootstrap 之前跑，`vendors/helix` 还不存在，
   action 直接报错退出，只恢复了 `~/.cargo`，`target/` 从未进过缓存。删掉它换成 rust 域显式缓存后，
   `rust core` 从 2115s 变成 0s。
2. **codegen 的产物不只在 `lib/`**：run B 四域都命中了，却在 `apply-brand.py` 里崩了——
   `generate.cmd` 还会写 `assets/translations`（easy_localization 语言文件）和 `assets/flowy_icons`，
   两者都**没有**被 git 跟踪，只缓存 `lib/` + `packages/` 就会漏掉它们，而 `stamp_translations`
   是往目录里写文件、不会创建目录。修法：缓存路径加上这两个目录，codegen 的产物检查也要求它们，
   并且 `Test-MuseDomainReusable` 改成**现算**产物列表而不是读 marker 里存的那份（否则旧 marker
   会替新要求背书）。
3. **改了"某个域缓存什么"必须换掉该域的 key**：cache key 只由指纹决定，指纹描述的是**输入**，
   所以路径集合变化不会自动换 key，`actions/cache/save` 会和旧条目撞 key 而失败。本次是手动删掉
   `win-codegen-*` 再跑。以后遇到同类改动：先 `prune-caches.ps1` 删掉那个域的条目，或者给 key
   加一个 schema 版本号（`domains.ps1` 里已有全局 `schema=1`，改动大时可以整体加一）。
4. **全量构建比改动前慢约 4 分钟**：A 是 69 min，改动前的全量是 65 min。差在四个 `Save`
   （打包 + 上传约 0.8 GB）和不再有 `~/.cargo` registry 缓存上。这是"第一个 run 变慢、后续 run
   快 7 倍"的取舍，值得。

### 12.4 产物一致性（验收第 4 条）

run C（重建 codegen）和 run D（四个域全部复用）是**同一个 commit** `0c9f8d3`，把两者的
`OpenMuse-windows-x64.zip` 解出来逐条目算 SHA256（排除每次都会变的 `build-info.txt`）：

| 项 | C（重建 codegen） | D（全复用） |
| --- | --- | --- |
| 条目数 | 37653 | 37653 |
| 未压缩字节数 | 776 MB | 776 MB |
| 仅 C 有 / 仅 D 有 / 内容不同 | — | **0 / 0 / 0** |
| `OpenMuse.exe` | `8FE3EE390A896033…` | `8FE3EE390A896033…` |
| `data/app.so` | `613C0573FDE82045…` | `613C0573FDE82045…` |
| `dart_ffi.dll` | `C98945DDDD7A0126…` | `C98945DDDD7A0126…` |

`data/app.so` 与改动前那次全量构建（client `ebd7e58`）记录的哈希一致，说明"复用"没有改变交付物。
注意 `dart_ffi.dll` 跨 run 本来就会不同（PE 头里有时间戳），所以有意义的比较是同一 commit 的
C ↔ D，而不是跨 commit 比哈希。

### 12.5 client 一换，四个域全 miss；以及 closure 里本来就有的一个坑（2026-09-21）

run E（`b00b153`）是"client 子模块被另一个会话从 `ebd7e58` 推到 `96196f9`"之后的第一次构建。
四个 `Restore` 全部 0–2 秒返回 `Cache not found`：

```
codegen   rebuild  70c8a5001d33f266
assets    reuse    014ed669277edcc6      <- 只有 assets 命中（它的指纹不含 client 树）
rust      rebuild  000be1c306970b01
flutter   rebuild  ba0f6d3152112375
```

这是**设计要的行为**：`codegen`/`rust`/`flutter` 的指纹里含 `client=HEAD^{tree}`，客户端代码变了
就必须重编。代价是 run E 走全量，52 分钟后**在 closure 步骤失败**（原因见下），因此四个域一个都没
存下来 —— 一次失败的全量构建等于白烧 52 分钟，下一轮仍是全量。两条结论：

- 增量只在"同一 client commit 的第二次及以后"生效；client 一变，第一轮必然全量。
- 失败发生在 `Save` 之前时缓存不会前进，所以失败要尽快修掉，否则每轮都付全量的钱。

**失败与增量改动无关**，是入库 closure 里本来就有的坑：`build-muse-closure.py --skip-pack` 每次都会
把 `middlewares/dsh/**` 的 `@muse` 包重新 `npm pack`（它们必须带上本次源码改动，不能复用旧包），
而 `package-lock.json` 里却记着这些 tarball 的 `integrity`。那份哈希是"上次在本机打包"的字节，
runner 上重打必然不同 → `npm install` 判定损坏：

```
npm error code EINTEGRITY
npm error sha512-G2AW1RVl... integrity checksum failed when using sha512:
  wanted sha512-G2AW1RVl... but got sha512-9KW2h3f/me5... (56810 bytes)
```

走过的弯路值得记下来：第一反应是行尾（Windows 工作区 CRLF / runner LF），但**不是**。把待打包的
文本统一成 LF 后重打 24 个包，22 个仍与入库版本不同，而且复现不出 runner 的哈希
（`plugin-appflowy-workspace` 在 runner 上是 `9KW2…`，LF 化后本机打出 `WhYpwFAY…`）——说明 runner
那边的 `dist/` 是它自己构建的，两边字节无法离线对齐；另外 git 里本就存成 CRLF 的文件在两边都是
CRLF，统一 LF 反而制造了新差异。

正确做法是**不把自产工件的哈希钉进 lock**：`897d53a` 删掉了 `tarballs/muse/**` 这 24 条
`integrity`，保留注册表依赖与 `--skip-pack` 原样复用的 `dsh`/`vendor` tarball 的 869 条（那些是
真输入）。机制用隔离探针验证过（等价 runner：全新 npm cache + 先删掉 `node_modules`）：

| 场景 | 结果 |
| --- | --- |
| tarball 字节 ≠ lock 记录的哈希，lock 里有 `integrity` | `EINTEGRITY`，报错格式与 run E 完全一致 |
| 同样的 tarball，lock 里没有 `integrity` | 安装成功 |

run F（`897d53a`）和 run G（`4054162`）都在中途被取消，没跑到 closure 步骤。run H（`ee90d8e`，client
期间又被另一个会话推进到 `5e3cbf3`）跑完：**45 分钟全绿**，closure 步骤 48.9 秒通过，三个域缓存写回
（assets 本来就是命中，因此没有 Save）：

```
muse closure                              48.9s     <- 修复生效，不再 EINTEGRITY
@muse packages                              98s
pack windows client                      490.5s
domains: reused=assets rebuilt=codegen,rust,flutter
Save codegen cache: win-codegen-1c05cf39a35a9399…
Save rust cache:    win-rust-000be1c306970b01…
Save flutter cache: win-flutter-4128f6c3919dad6a…
```

所以整条链路是：run E 失败（closure）、run F/G 被人工取消、run H 才第一次把 codegen/rust/flutter
三个域存上 —— **同一 commit、不改任何输入时，下一轮才会回到 10 分钟量级**。

两个顺带实测：全量 Build 这次 2274 秒（run A 是 3780 秒），其中 `rust core` 1366 秒（A 是 2115 秒）；
同一 `windows-latest` 不同批次机器本身就有 30% 级别差异，跨批次比时间要留余量。

### 12.6 只改 Dart 的客户端改动会造出"codegen miss + rust 命中"（2026-09-21）

run J（`8021742`，客户端只多了两个 Dart 文件）全量构建 19 分钟后失败：

```
lib/plugins/database/.../select_option_type_option_bloc.freezed.dart: error: Type 'SelectOptionPB' not found
lib/plugins/ai_chat/.../ai_change_model_bottom_sheet.dart: error: Type 'AIModelPB' not found
lib/workspace/.../view_title_bar.dart: error: The type 'dynamic' is not exhaustively matched ...
```

看起来像 Dart 源码退化，其实**一个字都没错**（同样的代码在 run H 里编译通过）。真正的机制：

- `SelectOptionPB` / `AIModelPB` / `ViewPB` 只存在于
  `appflowy_flutter/packages/appflowy_backend/lib/protobuf/**.pb.dart` —— **git 一个都不跟踪**
  （`git grep` 0 命中，磁盘 84 个文件），由 **cargo 的 build script**
  （`flowy_codegen::protobuf_file::dart_gen`）在 **rust core 步骤**里生成；
- 但 rust 域的可复用标记只看 `dart_ffi.dll`，codegen 只数 `lib/` 下的生成文件（不含 `packages/`）；
- 缓存清单里 **codegen 归档了 `packages/`**，所以过去要么两域都 miss（run A/H，rust 步骤会重建），
  要么 codegen 命中（顺带把这棵树带回来）——**从没出现过 "codegen miss + rust 命中"**；
- 而"只改 Dart"恰好就是这个组合：codegen 指纹含客户端树、rust 指纹不含 → codegen 重建、rust 跳过
  → 没人生成那棵树 → Flutter 编译全线报错，那些 `dynamic 未穷尽匹配` 只是下游症状。

修法（`9dd733d`）：rust 域的产物里加上这棵树（缓存缺它就不算可复用）、rust 缓存自带这棵树、
产物缺失时先 touch 全部 11 个 `rust-lib/**/build.rs`（只动 mtime，产物字节不变）逼 cargo 重跑生成，
跑完仍缺就直接抛错。本地验证：移走目录 → touch → 跑 CI 同款 `core` 步骤 → **84 个 `.pb.dart` 全部重建**
（852 秒）。run K（`9dd733d`）在 CI 上打出 `Dart protobuf sources are absent; forcing the codegen
build scripts to re-run`，`rust core` 1680 秒后 Flutter 编译干净，三个域正常写回。

两条要记住的操作规则：

1. **改了某个域的缓存路径清单，必须手动删掉该域的旧缓存条目**。key 只由指纹决定、不含路径清单，
   所以语义变了但 key 不变的条目会被恢复、被新的标记检查拒绝，然后因为 `cache-hit == true`
   让 `Save` 步骤永久跳过 —— 这次删的就是两个 `win-rust-*`（各 615 MB）。
2. **生成物由谁写，就必须由谁校验**。"是生成物"不等于"由 codegen 步骤生成"：
   `packages/**/protobuf` 与 `lib/generated` 分属两个步骤，只按 `lib/` 判断会漏。



