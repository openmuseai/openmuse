# Windows PTY / Helix 诊断脚本

排查 Windows 侧 PTY（`vendors/flutter_pty`）与 Helix（`hx`）启动行为的工具与证据脚本。

## 为什么需要这些

Windows 上曾出现两类问题，都是靠这里的脚本定位的：

1. 启动终端时报 `Failed to create process` —— 根因在 `flutter_pty` 的
   `build_command` / `build_environment` 对命令行的拼装与转义（补丁见
   `scripts/ci/patches/flutter_pty-win.patch`）。
2. `hx` 首次打开慢 —— 需要区分"进程创建慢"还是"语法/主题首次加载慢"，
   于是有了冷启动 / 热池两套探针。

## 脚本

| 脚本 | 用途 |
| --- | --- |
| `pty_win_smoke.c` | **补丁的回归测试**。直接包含插件的翻译单元，驱动 `build_command` / `build_environment`，再用 `CreateProcessW` 真正拉起子进程——就是当初报 `Failed to create process` 的那条路径 |
| `pty_hx_probe.py` | 冷启动探针：进程创建、PTY 建立、`hx` 首帧各自耗时 |
| `pty_hx_warm_probe.py` … `pty_hx_warm_probe5.py` | 热池/复用场景的迭代探针（5 为当前版本，前面几个保留了当时的测量方式） |

## 跑补丁回归测试

```powershell
# 需要 VS 的 x64 native tools 环境（cl.exe）
cl /nologo /I..\..\..\vendors\flutter_pty\src /I..\..\..\vendors\flutter_pty\src\include ^
   scripts\windows\pty\pty_win_smoke.c /Fe:%TEMP%\pty_win_smoke.exe
%TEMP%\pty_win_smoke.exe
```

退出码 0 表示补丁的 Windows 命令行/环境变量拼装与真实 `CreateProcessW` 都正常。

## 探针前置条件

- 已构建的客户端与 `hx`（`scripts/ci/build-windows.ps1` 会一起产出）
- Python 3

```powershell
python scripts/windows/pty/pty_hx_probe.py --help
```

## 用探针验证下载下来的 CI 产物

`pty_hx_probe.py` 默认测本仓库 `frontend/client/dist/windows/OpenMuse`，也可以用
`--packed` 指向任意一份打包树——比如 CI artifact 解压出来的目录，这样测的就是 CI 编出来的
`hx` 与 `runtime`，而不是本机那份：

```powershell
pwsh scripts/ci/download-artifacts.ps1 -SkipPortable
python scripts/windows/pty/pty_hx_probe.py `
    --packed "tmp\ci-artifacts\<run id>\<artifact 目录>" `
    --repeat 2
```

输出的 `first output ...ms` 就是首帧延迟；`--no-lsp` 可以看到语言服务器占了多少。
`--workspace` 用来换掉打开文件时的工作目录（默认仍是本仓库的 `frontend/client`）。
