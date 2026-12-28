# ReaderQ iOS TestFlight 个人测试与更新指南

本文档用于将 ReaderQ（含主应用 `ai.qiuyang.readerq` 与「读客日报」桌面小组件 `ai.qiuyang.readerq.NewspaperWidget`）编译发布到 **TestFlight 内部测试（Internal Testing）**，供个人设备安装、做标注与持续迭代更新——**无需提交 App Store 公开审核，也无需填写商店截图或简介**。

---

## 一、一次性前置配置（首次约 3 分钟，之后永久生效）

### 1. 确认 Apple Developer App ID（若尚未注册）
登录 [Apple Developer Identifiers](https://developer.apple.com/account/resources/identifiers/list)（Team: `yang qiu / 35AMNH67V8`），确认以下两个 Explicit App ID 存在（如不存在点击 `+` 新建 App IDs → App）：
- `ai.qiuyang.readerq`（主应用）
- `ai.qiuyang.readerq.NewspaperWidget`（小组件扩展）

> 注：ReaderQ 的 iCloud 配置同步与小组件共享均基于默认自带的 Keychain Access Group，**无需**额外勾选 iCloud Container 或 App Groups 权限。

### 2. 在 App Store Connect 创建 App 记录
登录 [App Store Connect](https://appstoreconnect.apple.com) → **App** → 点击左上角 `+` → **新建 App**：
- **平台**：勾选 `iOS`
- **名称**：`ReaderQ`（如提示重名可改为 `ReaderQ 读客阅读`，仅用于后台区分）
- **主要语言**：简体中文
- **套装 ID（Bundle ID）**：选择 `ai.qiuyang.readerq`
- **SKU**：填写 `readerq-ios`
- **用户访问权限**：选择 `完全访问权限`

创建完成后直接停留在后台即可，**不需要**填写商店截图、隐私政策网址或提交 App Store 审核。

### 3. 生成 App Store Connect API Key（推荐，实现命令行全自动免弹窗上传）
1. 在 App Store Connect 顶部进入 **用户和访问 → 集成 → App Store Connect API → 团队密钥**；
2. 点击 `+` 生成新密钥：
   - **名称**：`ReaderQ-Local-TestFlight`
   - **访问权限**：选择 **管理（Admin）**（支持 `xcodebuild` 全自动 Cloud Signing 签发分布证书、描述文件与上传 TestFlight）
3. 下载生成的 `AuthKey_<KEY_ID>.p8` 文件（仅可下载一次，请妥善保存），放到本机标准目录并收紧权限：
   ```bash
   mkdir -p ~/.appstoreconnect/private_keys
   mv ~/Downloads/AuthKey_*.p8 ~/.appstoreconnect/private_keys/
   chmod 600 ~/.appstoreconnect/private_keys/AuthKey_*.p8
   ```
4. 复制本地配置模板并填入 **Key ID**、**Issuer ID**（页面顶部 UUID）与 `.p8` 路径：
   ```bash
   cp flutter_app/.env.testflight.example flutter_app/.env.testflight.local
   ```
   > `.env.testflight.local` 与 `*.p8` 均已被 `.gitignore` 忽略，绝不会被提交到 Git。

### 4. 配置 TestFlight 内部测试组（免审秒装）
1. 进入 App Store Connect → **ReaderQ** → **TestFlight**；
2. 在左侧 **内部测试** 栏点击 `+` 新建群组（例如 `我的设备`），勾选 **启用自动分发**；
3. 将你自己的 Apple ID 加入该内部测试组；
4. 在 iPhone / iPad 的 App Store 安装官方 **TestFlight** App。

---

## 二、日常一键编译与更新命令

所有日常更新都在项目根目录执行：

```bash
# 1. 标准一键发布到 TestFlight（自动 Build 号 +1 -> 编译 Rust & Flutter -> 合规巡检 -> 自动签名上传）
./flutter_app/scripts/ios_testflight.sh

# 2. 仅本地编译归档并做合规巡检（不改 pubspec.yaml，不上传）
./flutter_app/scripts/ios_testflight.sh --archive-only

# 3. 如果上传环节因网络中断失败，复用当前 Build 号重试（避免跳号）
./flutter_app/scripts/ios_testflight.sh --no-bump

# 4. 手动指定 Build 号上传
./flutter_app/scripts/ios_testflight.sh --build-number 20010

# 5. 不配置 API Key，归档完成后自动打开 Xcode Organizer 手动点 Distribute 上传
./flutter_app/scripts/ios_testflight.sh --open-organizer
```

> **安全边界**：本脚本只负责本地 iOS TestFlight 构建与上传，**绝不会**自动创建 Git Tag、执行 `git push` 或触发 GitHub Actions 全平台发版。

---

## 三、常见问题排查

1. **提示找不到 App 记录 / Bundle ID 未在 App Store Connect 注册**
   - 检查是否已按“步骤一.2”在 App Store Connect 创建 `ai.qiuyang.readerq` 应用记录。
2. **提示某个 Build 号已存在（Redundant Binary Upload）**
   - 直接不带 `--no-bump` 重新运行 `./flutter_app/scripts/ios_testflight.sh`，脚本会自动将 `pubspec.yaml` 中的 Build 号 `+1`。
3. **上传成功后 TestFlight 还没显示？**
   - App Store Connect 通常需要 **3~10 分钟** 对上传的构建做异步处理。由于 [Info.plist](../ios/Runner/Info.plist) 已配置 `ITSAppUsesNonExemptEncryption = false`，处理完成后无需人工回答加密问卷，会自动推送到你的内部测试组。
4. **TestFlight 版本能否与真机调试版无缝切换？**
   - 两者使用相同的 `ai.qiuyang.readerq` Bundle ID 与 Keychain Access Group。首次从 Xcode 调试版切换到 TestFlight 安装时，TestFlight 会提示覆盖安装（iCloud Keychain 同步的 Token/配置及 OSS 云端数据会自动保留）。
5. **每日上传频率与构建数限制**
   - Apple 未公布固定硬性每日次数，正常每天推 3～10 次内部测试毫无问题；但短时间/单日密集上传约 **20～25 次**可能触发 `ITMS-90382` 限流保护并冷却 **24 小时**。
   - 单个构建有效期为 **90 天**，同一 App 最多可同时保持 **100 个活跃构建**。密集微调建议先用本地真机调试，阶段性收口后再推送 TestFlight。
