<!-- BEGIN:nextjs-agent-rules -->
# This is NOT the Next.js you know

This version has breaking changes — APIs, conventions, and file structure may all differ from your training data. Read the relevant guide in `node_modules/next/dist/docs/` before writing any code. Heed deprecation notices.
<!-- END:nextjs-agent-rules -->

# Antigravity IDE CDP 浏览器连接排障规则

如果在此项目中使用 `browser_subagent` 或其他浏览器工具遇到 CDP (Chrome DevTools Protocol) 连接 400 错误（例如 `failed to connect to browser via CDP`），请按照以下规则排查：

1. **检查 `--remote-allow-origins` 参数**：
   - 默认由 IDE 自动运行的 Chrome 实例可能未携带 `--remote-allow-origins=*`。
   - 这会导致新版本的 Chrome (如 Chrome 149+) 拒绝 WebSocket 连接，从而导致 Playwright/CDP 客户端连接时返回 HTTP 400。
   - 解决办法是手动杀死旧的 Chrome 并带上该参数重启：
     ```bash
     # 1. 杀死旧实例
     pkill -f "Google Chrome --remote-debugging-port=9222"
     # 2. 带参数重启
     "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --remote-debugging-port=9222 '--remote-allow-origins=*' --user-data-dir="$HOME/.gemini/antigravity-browser-profile" --disable-fre --no-default-browser-check --no-first-run &>/dev/null &
     ```

2. **清空残留的旧状态与重启**：
   - 即使端口 9222 重新可用，Antigravity IDE 内部可能仍缓存了先前的连接失败状态。
   - 建议引导用户或直接尝试重新加载窗口：在 IDE 中按 `Cmd+Shift+P` 运行 `Developer: Reload Window`。
   - 若依然失败，建议用户完全重启 Antigravity IDE。

# 📦 ReaderQ 编译打包与版本一致性工作流规则

1. **显式指令触发原则 (Explicit Instruction Trigger Policy)**：
   - **禁止在常规功能修改、Bug 修复或本地调试开发中自动触发 Git Tag 打包与 GitHub Actions 部署**！
   - **只有当用户在对话中明确发出“请执行版本打包”的指令后**，方可触发下述完整的 Release 版本提升与云端/本地双端编译打包 SOP 流程。

2. **版本优先提升 (Version-First Policy)**：
   - 在接收到“请执行版本打包”指令后，**首先更新 `package.json` 中的 `version` 字段**（如从 `1.0.86` 提升至 `1.0.87`）；
   - 确保 `package.json` 中的版本修改已 `git commit` 并包含于即将编译的代码库中，这样 Next.js `next.config.mjs` 构建时才能将正确的 `NEXT_PUBLIC_APP_VERSION` 注入到前端 Bundle 中。

3. **双端双向同步编译 (Synchronous Dual Build)**：
   - 当执行版本打包时，**必须同时执行本地 release 编译与 GitHub Actions 云端编译**，不能漏掉任何一方：
     - **步骤 A（本地 AAB 编译）**：首先在本地执行 `npm run build && cd android && ./gradlew bundleRelease`，生成最新的本地 `app-release.aab`；
     - **步骤 B（GitHub Actions 云端发布）**：打上与 `package.json` 版本一致的 Git Tag (如 `git tag v1.0.87`) 并推送到远程 `git push origin main && git push origin v1.0.87`，触发 GitHub Actions 云端构建多平台 Desktop 桌面客户端与 Android APK/AAB。

4. **双端版本一致性核验 (Version Consistency Check)**：
   - 在部署打包完成后，**必须显式核对并向用户确认**：
     - 本地 `package.json` 版本；
     - GitHub Tag 版本；
     - 本地生成的 `app-release.aab` 内注入的版本号。
   - 确保桌面端 (Desktop) 与移动端 (Android) 客户端的版本号 100% 保持严格一致！

# 🛡️ Android 模拟器调试安全规则 (Emulator Data Protection Policy)

1. **严禁擅自清除应用数据 (Never Clear App Data)**：
   - **绝对禁止**在调试过程中执行 `adb shell pm clear`、`adb shell am clear-data` 或任何会清除应用缓存/数据的命令！
   - 清除应用数据会导致用户需要从头重新同步所有 Readwise 文章数据，**极其浪费时间**。
   - **只有当用户在对话中明确指示"请清除应用数据"时**，才可以执行此操作。

2. **仅更新应用本身 (Update APK Only)**：
   - 调试时只使用 `./gradlew installDebug` 或 `adb install -r` 来更新应用代码，保留用户已同步的数据。
   - 如果需要验证"首次安装"场景（如本地缓存为空），应通过**代码逻辑模拟**或**临时删除特定 key**的方式，而不是清除全部数据。

3. **数据库操作谨慎 (Database Caution)**：
   - 如需修改数据库中的特定条目用于调试，使用 `adb shell run-as readerq.qiuyang.ai` 进入应用沙盒后精确操作。
   - 不要批量删除或重置数据库。

# ✈️ iOS TestFlight 内部测试更新协同规则

1. **主动询问原则（先确认、再上传）**：
   - 凡是改动影响了 iOS 端会运行的代码（包括 `flutter_app/lib/`、`flutter_app/rust/`、`flutter_app/ios/` 或 `flutter_app/packages/readerq_ffi/`），在完成修改与测试验证后，**必须主动询问用户是否需要同步更新 iOS TestFlight**；纯文档改动或纯 Android / Windows / macOS 专属改动无需打扰。
   - **禁止未经用户确认擅自上传 TestFlight**；仅在用户明确回复同意后执行发布命令。

2. **标准发布命令与参数**：
   - 常规同步更新（自动递增 `flutter_app/pubspec.yaml` Build 号 → 编译 Rust Core / Flutter AOT / Widget 扩展 → 8 项合规巡检 → Cloud Signing 上传）：
     ```bash
     ./flutter_app/scripts/ios_testflight.sh
     ```
   - 若上一次因网络等原因上传失败需复用同一 Build 号重试：
     ```bash
     ./flutter_app/scripts/ios_testflight.sh --no-bump
     ```
   - 仅本地归档验收（不递增 Build 号、不上传）：
     ```bash
     ./flutter_app/scripts/ios_testflight.sh --archive-only --no-bump
     ```

3. **边界与安全约束**：
   - iOS TestFlight 更新**完全独立于全平台正式发版 SOP**，执行该脚本时**绝不**触发 `git tag`、`git push` 或 GitHub Actions 正式打包。
   - 本机自动上传凭据保存在 `flutter_app/.env.testflight.local` 与 `~/.appstoreconnect/private_keys/AuthKey_*.p8`（均不入库），严禁将其内容写入仓库或日志。
   - 注意 App Store Connect 单日高频上传约 20～25 次可能触发 24 小时限流（`ITMS-90382`），密集微调建议本地真机调试，阶段性稳定后再推 TestFlight。

# 🤖 Android Google Play 内部测试更新协同规则

1. **主动询问原则（先确认、再上传）**：
   - 凡是改动影响了 Android 端会运行的代码（包括 `flutter_app/lib/`、`flutter_app/rust/`、`flutter_app/android/` 或 `flutter_app/packages/readerq_ffi/`），在完成修改与测试验证后，**必须主动询问用户是否需要同步更新 Google Play 内部测试**；纯文档改动或纯 iOS / macOS / Windows 专属改动无需打扰。
   - **禁止未经用户确认擅自上传 Google Play**；仅在用户明确回复同意后执行发布命令。

2. **标准发布命令与参数**：
   - 常规同步更新（自动递增 `flutter_app/pubspec.yaml` Build 号 → 16 KB 对齐编译 `prod` Release AAB → 6 项本地合规巡检 → Google Play Android Publisher API v3 直传内部测试）：
     ```bash
     ./flutter_app/scripts/android_play_internal.sh
     ```
   - 复用当前 Build 号重试，或一并更新商店 `512×512` 图标：
     ```bash
     ./flutter_app/scripts/android_play_internal.sh --no-bump --update-store-icon
     ```
   - 仅本地构建与合规巡检（不递增 Build 号、不上传）：
     ```bash
     ./flutter_app/scripts/android_play_internal.sh --build-only --no-bump
     ```

3. **边界与安全约束**：
   - Google Play 内部测试更新**完全独立于全平台正式发版 SOP**，执行该脚本时**绝不**修改 `package.json`、触发 `git tag`、`git push` 或 GitHub Actions 正式打包。
   - 本机自动上传凭据保存在 `flutter_app/.env.play.local` 与 `~/.googleplay/readerq-play-publisher.json`（均不入库），严禁将其内容写入仓库或日志。
