# ReaderQ Android Google Play 内部测试一键上传指南

本文档用于将 ReaderQ（`readerq.qiuyang.ai`）编译并一键发布到 **Google Play 内部测试（Internal testing）**轨道，供个人设备免审即时更新——**无需提交公开审核，也无需每次打开浏览器手工上传**。

---

## 一、一次性前置配置（首次约 3 分钟，之后永久生效）

### 1. 在 Google Cloud 启用 API 并创建 Service Account
1. 打开 [Google Cloud Console](https://console.cloud.google.com/)，使用 `qxk2005@gmail.com` 登录并选择或新建一个项目（例如 `readerq-play-deploy`）。
2. 进入 **API 和服务 → 库**，搜索并启用 **Google Play Android Developer API**。
3. 进入 **IAM 和管理 → 服务账号** → **创建服务账号**：
   - **名称**：`readerq-play-publisher`
   - 创建后复制生成的邮箱地址（形如 `readerq-play-publisher@<project>.iam.gserviceaccount.com`）。
4. 点击该服务账号 → **密钥** → **添加密钥 → 创建新密钥 → JSON**，将下载的密钥放到本机固定目录并收紧权限：
   ```bash
   mkdir -p ~/.googleplay
   mv ~/Downloads/*.json ~/.googleplay/readerq-play-publisher.json
   chmod 600 ~/.googleplay/readerq-play-publisher.json
   ```

### 2. 在 Google Play Console 授权该服务账号
1. 打开 [Google Play Console](https://play.google.com/console) → **用户和权限** → **邀请新用户**；
2. 填入上面的 Service Account 邮箱地址；
3. 在 **应用权限** 中添加 **ReaderQ (`readerq.qiuyang.ai`)**，至少勾选：
   - **版本**：`发布到测试轨道`（Release to testing tracks）
   - **商店发布**（如需使用 `--update-store-icon` 一键替换商店 512×512 图标）：`管理商店商品详情`
   - **草稿应用**（若应用尚未首次公开审核通过）：`修改和删除草稿应用`
4. 保存并发送邀请（Google 服务账号无需点邮件确认，通常 **1～5 分钟**内权限生效）。

### 3. 创建本机环境变量配置
```bash
cp flutter_app/.env.play.example flutter_app/.env.play.local
```
> 如处于需代理访问 Google API 的网络环境，请在 `flutter_app/.env.play.local` 中填写 `PLAY_HTTP_PROXY="http://127.0.0.1:7890"`（留空则自动沿用系统环境变量 `HTTPS_PROXY`/`ALL_PROXY`）。
> `.env.play.local` 与 `*service-account*.json` / `play-publisher*.json` 均已被 `.gitignore` 忽略，**绝不会被提交到 Git**。

---

## 二、日常一键编译与更新命令

所有日常更新都在项目根目录执行：

```bash
# 1. 标准一键发布到内部测试（自动 Build 号 +1 -> 16KB 对齐编译 -> 7 项合规巡检 -> API 直传发布）
./flutter_app/scripts/android_play_internal.sh

# 2. 复用当前 Build 号上传，并同步将商店图标换成最新 512×512 黄底黑字 Q
./flutter_app/scripts/android_play_internal.sh --no-bump --update-store-icon

# 3. 仅本地编译并运行 7 项合规巡检（不改版本号、不上传）
./flutter_app/scripts/android_play_internal.sh --build-only --no-bump

# 4. 上传为草稿（不直接 rollout 生效）
./flutter_app/scripts/android_play_internal.sh --no-bump --draft

# 5. 自定义发布说明
./flutter_app/scripts/android_play_internal.sh --notes "修复听书锁屏暂停状态同步问题"
```

> **安全边界**：本脚本只负责本地 Android 测试轨道构建与上传，**绝不会**修改 `package.json`、创建 Git Tag、执行 `git push` 或触发 GitHub Actions 全平台发版。

---

## 三、常见问题排查

1. **提示 `Only releases with status draft may be created on draft app`**
   - Google Play 对尚未完成过正式审核的“草稿状态”应用，API 侧默认只接受 `--draft` 状态。可改用 `./flutter_app/scripts/android_play_internal.sh --no-bump --draft`，上传后在后台一键点发布即可。
2. **提示权限不足（403 `caller does not have permission`）**
   - 刚在 Play Console 邀请完 Service Account 通常需等待 1～5 分钟生效；同时确认已在 **应用权限 → ReaderQ** 中勾选「发布到测试轨道」（若带 `--update-store-icon` 需同时勾选「管理商店商品详情」）。
3. **国内网络下连接超时**
   - 在 `flutter_app/.env.play.local` 中设置 `PLAY_HTTP_PROXY`（支持 `http://` 与 `socks5h://`），脚本内置 `curl` 直连。
4. **签名检查报错（Debug 证书）**
   - 确保根目录 `android/keystore.properties` 指向存在的正式 `readerq-release.keystore`，`flutter_app/android/app/build.gradle` 会自动识别并使用正式发布密钥签名。
5. **16 KB 内存页对齐检查失败**
   - 确保 `flutter_app/packages/readerq_ffi/android/build.gradle` 保留 `-C link-arg=-Wl,-z,max-page-size=16384`，且使用 NDK 27+ 编译。
