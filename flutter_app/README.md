# ReaderQ 2.0 — 六端统一原生智能阅读系统 (Flutter 3 + Rust 100k Core + Shadcn UI)

本目录为 ReaderQ 跨越 **iPad、iPhone、折叠屏（双屏 Duo / 大折内屏）、OPPO Android 直板机、macOS、Windows PC** 的新一代全原生客户端工程。

## 核心技术亮点

- **120Hz 全原生渲染 (`Flutter 3 Impeller` + `shadcn_ui` + `Lucide`)**：彻底消除 Electron 本地 HTTP 绕行与 Android 双 WebView 滚动重建卡顿；六端统一提供「明亮纯白 / 深邃暗黑 / 经典羊皮纸 / 禅意翡翠」四大精调阅读主题。
- **10 万+ 规模 Rust 原生存储与同步内核 (`rust/`)**：
  - 热数据 (`documents_meta`、`highlights`、`document_tags`、`highlight_tags`) 与冷数据 (`document_bodies` Zlib `RQZ1` 压缩块，节省约 78% 存储空间) 彻底分离；
  - 内置 **SQLite WAL + 256MB mmap + FTS5 (`trigram` 中英文子串毫秒级全文索引)**；
  - Readwise V3 + V2 断点游标流式同步器（自动重放离线 `outbox_mutations` 队列、429 指数退避、V3 `note` 归并、纯 V2 Kindle 书籍独立归档与 $O(1)$ 指纹去重）；
  - **一键无损旧库迁移器**：自动识别并迁移旧版桌面 `data/readerq.db` 或 Android `readerq_database`（含 AI 博客、双语字幕、禅读与回顾数据），自动清理孤儿空文档与错位记录。
- **全场景折叠屏铰链与形态自适应**：
  - **iPhone / OPPO 直板机**：5 项精简悬浮底栏 + 灵动岛/挖孔/手势条/输入法全面屏安全区适配；
  - **折叠屏内屏 / 双屏 Duo**：实时读取 `DisplayFeature` 物理折痕 `bounds`，精准沿铰链左右分栏（半折悬停态自动切换上屏视频 + 下屏双语歌词）；
  - **iPad / macOS / Windows**：可拖拽三~四栏工作区 + 全局 `⌘/Ctrl+K` 命令面板 + 全键盘流 (`j/k`、`[`/`]`、`\`)。
- **阿里云 OSS 六端增量同步与端到端加密配置保险箱**：全签名兼容私有 Bucket，支持主密码 `AES-256-GCM`（PBKDF2 10 万次迭代）一键加密同步全套 API/AI/视频凭证。

## 本地开发与六端构建命令

```bash
# 1. 运行 Rust 10 万级核心单元测试与迁移基准测试
cd flutter_app/rust && cargo test --release

# 2. 运行 Flutter 静态分析与多形态组件测试
cd flutter_app && flutter analyze && flutter test

# 3. macOS 原生客户端构建 (Apple Silicon + Intel Universal)
cd flutter_app && flutter build macos --release

# 4. iPhone / iPad (iOS / iPadOS Universal) 构建
cd flutter_app && flutter build ios --release

# 5. OPPO Android & 折叠屏构建
# 测试并存版 (包名 readerq.qiuyang.ai.next，不覆盖现网 App 数据)
cd flutter_app && flutter build apk --flavor next --release
# 正式原位升级版 (包名 readerq.qiuyang.ai，自动迁移旧版 Room 数据库)
cd flutter_app && flutter build apk --flavor prod --release

# 6. Windows PC 原生客户端构建 (在 Windows 环境执行)
cd flutter_app && flutter build windows --release
```
