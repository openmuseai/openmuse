# 正常 Desktop 本地签名与 Keychain 验收

日期：2026-11-17。适用于正常国内 `com.openmuseai.office` 的本地验收，不是应用上架或公证发行流程。

## 已定位的两个问题

1. ad-hoc 应用没有有效的应用 Keychain 身份，现有 Data Protection Keychain 写入返回 `-34018`，密码登录可在内存成功，但退出后会话丢失。
2. 仅添加 application/team identifier 后重新签名，即使 `codesign --verify --deep --strict` 通过，仍不代表系统允许启动。实际 AMFI 日志返回 `No matching profile found`，拒绝未获匹配 profile 授权的 restricted entitlements。不能把静态验签当成免登录验证通过。

已用经过真实启动/重启验证的 profile 签名正常版替换安装；没有切换到明文文件或传统 Keychain，没有撤销证书、清除账号数据或改变正常应用身份。

## 候选准备工具

`scripts/release/sign-macos-local.py` 要求显式输入正常 `.app`、全新输出目录、Developer ID profile、已有 Developer ID Application 证书名称和团队 ID。

工具先核对：

- macOS Developer ID 类型，拒绝 App Store / development profile。
- 团队、完整 Bundle ID、有效期、所选证书是否被 profile 包含。
- profile 是否授权本应用的私有 Keychain group，拒绝 debug 授权。
- 原应用 deep/strict 签名；若已有其他共享 Keychain 或 app group，拒绝替换其策略。

验证通过后才复制到独立输出目录，嵌入 profile，保留已有运行时设置，并声明仅本应用的 application identifier、team identifier 和私有 Keychain group。不会修改输入或安装目录，不会自动联网下载依赖，不会读取或复制私钥。

本地模式明确不加 Apple timestamp，不宣称 notarized / published。正式发行仍应使用对应渠道的完整签名、时间戳与公证链路，不能把本地候选上传为发行产物。

候选回执记录代码/profile 摘要、证书指纹、版本和签名校验结果；`osLaunchVerified` 默认 false。只有完成真实启动、正常登录保存、退出和重新启动恢复后，验收记录才可单独标记通过。

## 验收步骤

1. Apple 团队使用现有 App ID 和 Developer ID 证书生成匹配 profile；本轮最终生成页为 `OpenMuse Desktop Developer ID 2026`。本轮已取得用户明确确认并完成生成。
2. 用候选准备工具校验并签名，核对嵌入 profile 与签名团队。
3. 在正常账号界面登录，确认日志出现 session persist finished，而不是 persistence failed。
4. 正常退出后重新启动，界面应直接恢复同一账号及插件状态，不再次输入密码。
5. 使用通过验收的候选替换正常安装，保留原安装作为私有回滚备份；再次核对版本、签名、登录恢复和手机连接。
6. 保持三个导航插件安装、配置已检测，总服务关闭，运行实例和所属语言进程均为 0。

## 回归证据

`python3 scripts/release/test_sign_macos_local.py`：3 项通过，覆盖渠道/团队/证书/过期拒绝、私有 Keychain 授权、运行时设置保留和共享策略拒绝。真实现有 Mac App Store profile 的 CLI 调用也在输出创建前被拒绝，输入 executable 摘要未变化。

依据：[Apple provisioning profiles 与 restricted entitlements](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)、[应用默认 Keychain 身份](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)。最终结果见 [端到端验收记录](E2E-2026-11-17.zh-CN.md)。

## 本轮实际结果

已生成并下载匹配 Developer ID profile，候选 deep/strict 校验和实际系统启动通过。国内账号正常登录后退出，重启直接恢复已认证工作区；再替换正常安装位置并重新启动，同样无需输入凭据。OPPO 重连读取到同一宿主配置。实际证据见签名验收回执与端到端报告。首次候选登录后曾停留加载页，重启恢复，仍需单独复现诊断；未用该现象推断保存失败。profile、证书私钥及会话值不进入仓库。
