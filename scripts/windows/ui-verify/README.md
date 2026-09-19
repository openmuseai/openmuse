# Windows UI 验证脚本

一组用来在没有交互式桌面的情况下验证 Windows 客户端 UI 的脚本集合（本机通过 SSH 会话
调用，逐帧抓图 + UI Automation 取控件树）。它们互相调用，建议整体保留。

## 依赖

- Windows 10/11，PowerShell 5.1 或更高
- Python 3（仅抓图/点击类脚本需要）
- 客户端已经用 `scripts/ci/build-windows.ps1` 打出可运行的 `dist/windows/**/OpenMuse.exe`

## 常用流程

```powershell
# 1. 启动客户端并把窗口调到前台（-Out 是一个目录，不是文件名）
powershell -File scripts/windows/ui-verify/launch-and-capture.ps1 -Out tmp\ui-verify

# 2. 导出控件树，确认界面结构（不只是"有窗口"，而是真有控件）
powershell -File scripts/windows/ui-verify/uia-dump.ps1          # 全量树
powershell -File scripts/windows/ui-verify/uia-verify2.ps1       # 断言关键控件存在

# 2b. 验证 CI 产物：下载解压后把 -Exe 指向那个 exe（其余脚本的默认路径按脚本位置推导，
#     tmp/ui-verify 之类不再写死在这台机器上）
pwsh scripts/ci/download-artifacts.ps1 -SkipPortable
powershell -File scripts/windows/ui-verify/launch-and-capture.ps1 `
    -Exe "tmp\ci-artifacts\<run id>\<artifact 目录>\OpenMuse\OpenMuse.exe" `
    -Out tmp\ui-verify-ci

# 3. 抓图（几种后端，按可用性挑选）
python scripts/windows/ui-verify/dxgi-capture.py   <out.png>     # Desktop Duplication
python scripts/windows/ui-verify/printwindow-capture.py <out.png> # PrintWindow(PW_RENDERFULLCONTENT)
python scripts/windows/ui-verify/wgc-capture.py    <out.png>     # Windows.Graphics.Capture

# 4. 交互 / 定位问题
python scripts/windows/ui-verify/focus-app.py                    # 把窗口拉回前台
python scripts/windows/ui-verify/click_at.py <x> <y>             # 指定坐标点击
powershell -File scripts/windows/ui-verify/diagnose-window.ps1   # 窗口样式/层级/尺寸诊断
powershell -File scripts/windows/ui-verify/restore-windows.ps1   # 恢复被最小化/移出屏幕的窗口
```

## 脚本清单

| 脚本 | 用途 |
| --- | --- |
| `launch-and-capture.ps1` | 启动 exe 并抓第一帧 |
| `relaunch-with-output.ps1` | 重启并把 stdout/stderr 落盘，便于看启动期日志 |
| `uia-dump.ps1` | 完整 UI Automation 控件树 |
| `uia-verify.ps1` / `uia-verify2.ps1` | 断言式校验（v2 为当前版本） |
| `diagnose-window.ps1` | 窗口样式、Z 序、位置尺寸诊断 |
| `restore-windows.ps1` | 恢复窗口到可见区域 |
| `focus-app.py` / `activate-openmuse.ps1` / `topmost-openmuse.ps1` | 抢焦点 / 置顶 |
| `hide-window.ps1` / `defocus-capture.ps1` | 隐藏或让出焦点后再抓图 |
| `background-capture.ps1` / `move-and-capture.ps1` / `dismiss-update-and-capture.ps1` | 不同窗口状态下的抓图 |
| `force-frame.ps1` | 强制刷新一帧，避免抓到空白 |
| `click_at.py` | 坐标点击 |
| `dxgi-capture.py` / `printwindow-capture.py` / `wgc-capture.py` | 三种抓图后端 |
