# Windows CI 增量构建方案（按域复用上次产物）

目标：把 Windows 出包从"每次全量约 55 分钟"改成"只有真正改动的域才重编，其余复用上次
成功构建的产物"。约束不变：**构建逻辑留在 `scripts/ci/*` 里，workflow 只做工具链准备、
缓存搬运和产物上传**（`actions/cache` 的 restore/save 属于搬运，不属于构建逻辑）。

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
删掉 7 天内没命中的 `win-*` 条目（脚本 `scripts/ci/prune-caches.ps1`，在 Summary 步里跑，失败不影响构建）。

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

## 7. P0：先查清 rust core 为什么没被 rust-cache 救到

这是单点收益最大的一项（1576s ≈ 26 分钟），而且**现在就应该已经生效**却没有：

- `actions/caches` 里确实有 `v0-rust-windows-x64-Windows_NT-x64-0f19b2cb-4a8c3fd0`（1297 MB，
  创建于 09-19 12:33，run 11 的 03:11 有 `last_accessed`），说明**恢复是按预期发生的**；
- 但 `rust core` 仍要 ~26 分钟，说明恢复出来的 target 目录没有让 Cargo 走增量（每次都全量重编）。

要先定位的可能原因（按概率）：

1. **保存时机**：rust-cache 在**构建之前**保存的是上一次运行后的 target；如果第一次成功构建
   之前就存过一份"空 target"，之后的 key 又一直命中同一份，就会永远全量编译。
   验证：在 CI 里打 `Get-ChildItem target\x86_64-pc-windows-msvc\release\*.dll` 与
   `cargo build` 输出的 `Compiling` 计数。
2. **cargo-make 用了不同 target 目录**：`run_muse_step.py` 调 `cargo make ... appflowy-core-release`，
   若 Makefile 里设了 `CARGO_TARGET_DIR`（或 `--target-dir`），而 rust-cache 缓存的是默认路径，
   两者就不是同一个目录。本机 `frontend/client/frontend/rust-lib/target/x86_64-pc-windows-msvc/release`
   存在，所以本机是默认路径；要在 CI 侧确认（打 `CARGO_TARGET_DIR` 与构建后 `dart_ffi.dll` 的路径）。
3. **指纹化的 `shared-key`**：现在 `shared-key: windows-x64` 固定，若 rust-cache 算出的 key 里
   含 `Cargo.lock` 哈希而锁文件在构建过程中被改（例如 codegen 之后 `cargo` 又动过 lock），
   就会每次生成新 key → 从不命中。验证：job 日志里搜 `Cache restored from key` / `Cache not found`。

三种情况的处理分别是：改成"构建成功后再 save"（用
`actions/cache/restore` + `actions/cache/save` 手写，或给 rust-cache 传 `save-if`）；
统一 `CARGO_TARGET_DIR` 并把它纳入缓存路径；固定 key 里去掉易变项（只保留 rustc 版本 +
`Cargo.lock` 内容哈希，且 lock 不再被构建改写）。

顺带可以评估 **sccache**（`mozilla-actions/sccache-action` + `RUSTC_WRAPPER=sccache`）：它缓存的是
**编译单元**级别，改一个 crate 时其它 crate 直接命中，正好补上"域内小改动"的场景；凭据是
GitHub Actions cache（与现有预算共享，需要一起算）。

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
- **不做的**：不做跨仓库共享缓存、不把源码树打进缓存（只用 git 对象算 key）、不在 YAML 里写构建命令。
