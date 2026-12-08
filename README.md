# LexiRead — 离线优先英语阅读学习 App

> **跨平台 App 工程师（数据分析方向）技术评估交付项目**
> 聚焦「离线优先本地 SQLite 闭环」「60/120fps 手感动效与交互」「严谨数据埋点与分析体系」「可选本地同步后端冲突合并」与「工程化 CI 交付」。

---

## 一、技术选型与理由

| 维度 | 选型 | 选型理由 |
| --- | --- | --- |
| **跨端框架** | **Flutter 3.44.4** (Dart 3.12 / Impeller) | 1. **动效与帧率确定性高**：Impeller 预编译着色器消除首次动画 Shader Jank，配合 `CADisableMinimumFrameDurationOnPhone` 支持 120Hz ProMotion，特别契合本次评估 30% 权重的动效手感要求。<br>2. **手势与渲染可控性强**：可直接基于 `PageRoute` + `Hero` + `SpringSimulation` + `CustomPainter` 精细编排共享元素与物理跟手交互，无需桥接原生线程。 |
| **状态管理** | **Riverpod 2.x** (`flutter_riverpod`) | 依赖图清晰、编译期安全、支持 `ProviderScope.overrides` 直接注入内存 SQLite 与 Mock Transport 进行单元和 Widget 测试。 |
| **本地存储** | **SQLite (`sqflite` WAL + FTS5)** + **原生 Keychain / Private Vault** + `shared_preferences` | 1. 文章正文、FTS5 全文倒排索引、搜索历史、阅读进度、生词本、埋点事件队列、同步 Outbox 均为强结构化关系数据，SQLite 支持事务、外键、索引、BM25 全文检索、JSON1 聚合与崩溃安全。<br>2. Auth Token 通过零依赖原生 `MethodChannel`（iOS Keychain / Android `MODE_PRIVATE` Vault）持久化，并在无原生插件的测试环境自动降级至 `SharedPreferences`。 |
| **原生桥接能力** | 零三方插件原生 `MethodChannel`（`com.lexiread/tts` + `com.lexiread/secure_storage`） | 1. **离线英文 TTS 发音**：iOS 直连 `AVSpeechSynthesizer`、Android 直连 `TextToSpeech`（`Locale.US`），查词弹层与生词本卡片完全离线一键朗读单词与例句。<br>2. **安全凭据存储**：iOS `Security` Keychain 与 Android 私有 Vault，自动从旧版 Prefs 无感迁移。 |
| **动效方案** | 自定义 `InteractiveHeroPageRoute` + `SpringSimulation` + `CustomPainter` + `ShaderMask` | 零外部重型动画库开销；手势拖动与取消回弹完全遵守物理速度连续性；粒子庆祝与骨架扫光运行在独立 `RepaintBoundary` 与 GPU Shader 层。 |
| **数据层与同步** | **离线优先客户端 + 可选零依赖 Node.js 后端** (`node:sqlite`) | 克隆即可离线完整跑通（内置 24 篇分级英文、1,617 词条离线词典（含 75 条短语/习语）、24 张本地封面、SM-2 3D 闪卡、离线逐段听书与段内双语译文、Mock 同步/上报通道）；启动 `server/src/index.mjs` 即可端到端验证真实 Push/Pull 冲突合并、GLM BFF 代理与服务端 `event_id` 幂等入库。 |

---

## 二、本地启动与运行步骤

### 1. 环境要求
- Flutter SDK `>= 3.24`（开发验证环境：`Flutter 3.44.4` / `Dart 3.12.2`）
- iOS 运行需 Xcode 16+ 与 iOS Simulator（或已签名 iOS 真机）；Android 运行需 Android SDK
- 可选本地同步后端与分析脚本需 Node.js `>= 22.5`（使用内置 `node:sqlite`，无需 `npm install`）

### 2. 启动 Flutter 客户端（默认纯离线/Mock 闭环）
```bash
cd app
flutter pub get

# 在 iOS 模拟器运行（推荐）
open -a Simulator
flutter run

# 或在已连接的 iOS / Android 真机运行
flutter devices
flutter run -d <device_id>
```

> **真机运行说明**：
> - **iOS 真机**：打开 `app/ios/Runner.xcworkspace`，在 Xcode `Signing & Capabilities` 中选择你的 Apple Development Team，修改 Bundle Identifier（如 `com.yourteam.lexiread`），开启手机开发者模式后执行 `flutter run --release -d <ios_device_id>`。
> - **Android 真机**：开启 USB 调试后执行 `flutter run --release -d <android_device_id>`。

### 3. 登录与 Mock Token 校验方式
- 首次启动会自动幂等导入 24 篇分级文章、1,617 词条离线词典（含 75 条常用短语/习语）及演示账号：
  - **演示账号**：`reader@lexiread.app` / `Lexi1234!`（登录页提供「一键登录演示账号」，预置近期阅读进度、生词与历史埋点，方便直接体验完整链路与数据看板）
  - 也支持在登录页切换「快速注册」创建全新的空白离线账号。
- **鉴权校验机制**（[token_service.dart](app/lib/features/auth/token_service.dart)）：
  - 密码采用 `SHA-256(salt + password)` 摘要存储于本地 SQLite `users` 表。
  - 登录/注册成功后签发符合 RFC 7515 规范的 HMAC-SHA256 JWT：`base64Url(header).base64Url(payload).base64Url(HMAC-SHA256)`，包含 `sub` / `email` / `name` / `iat` / `exp`（有效期 30 天），通过 [token_storage.dart](app/lib/features/auth/token_storage.dart) 优先写入 iOS Keychain / Android 私有 Vault，并与服务端 `verifyJwt` 互通。
  - 冷启动恢复登录态时在本地进行恒定时间 HMAC-SHA256 验签与过期校验，无网络也能稳定保持登录态，防篡改。

### 4. （可选）启动本地 Node.js 同步与埋点服务端
```bash
# 无需安装任何第三方依赖，直接启动（默认监听 http://127.0.0.1:8787）
node server/src/index.mjs
```
启动后，进入 App 右上角「调试面板（⚙）」→ 将同步通道切换为 **「本地 Node 后端」**，即可验证真实 Push/Pull 同步与批量埋点入库。

### 5. 运行 SQL 分析报表脚本与自动化测试
```bash
# 运行 5 个数据分析查询（默认使用内置示例样本，也可传入真实 SQLite 文件路径）
node analytics/run_analytics.mjs --demo
node analytics/run_analytics.mjs server/data/lexiread_server.db

# 运行全部 Flutter 单元 & Widget 测试（使用 sqflite_common_ffi 真实执行 SQLite v1->v5 迁移）
cd app && flutter analyze --fatal-warnings --no-fatal-infos && flutter test --reporter expanded

# 运行本地后端同步冲突、幂等与 GLM BFF 集成测试
node --test server/test/sync.test.mjs
```
- **Mobile Pilot 声明式端到端回归流**：[app/.mobile-pilot/flows/core_learning_loop.yaml](app/.mobile-pilot/flows/core_learning_loop.yaml)（已在 iPhone 17 Pro 模拟器实测 26/26 步全通过，覆盖分类筛选 → Hero 进文 → 段内双语 SQLite 缓存 → 离线逐段听书浮窗 → 生词本 SM-2 3D 闪卡翻面 → 洞察页 SM-2 & AI 效能卡片）。

---

## 三、系统架构与离线同步策略

### 1. 分层与数据流向

```mermaid
flowchart TD
    UI["Flutter UI 层 (文章列表 / 沉浸阅读 / 生词本 / 阅读洞察 / 调试面板)"]
    Provider["Riverpod 状态层 (Auth / ArticleList / Vocabulary / Network / Preferences)"]
    Repo["Offline-First Repository (Article / Vocabulary / Auth / Insights)"]
    SDK["Analytics SDK (Schema / Session 30s / Dwell >=3s / Impression 50%x500ms)"]
    SQLite[("本地 SQLite WAL (7 张表) + SharedPreferences")]
    Sync["SyncEngine Outbox & BatchUploader (指数退避重试 / 断网缓存 / 冷启动补报)"]
    Transport{"Transport 通道"}
    Mock["内置 MockCollector & MockSync (零依赖闭环)"]
    Server["可选 Node.js Sync & Analytics Server (node:sqlite)"]

    UI --> Provider
    Provider --> Repo
    UI --> SDK
    Repo --> SQLite
    SDK --> SQLite
    SQLite --> Sync
    Sync --> Transport
    Transport -->|默认 / 离线降级| Mock
    Transport -->|联调本地后端| Server
```

### 2. 数据一致性与冲突解决策略
- **纯本地防丢与幂等保障**：
  1. SQLite 开启 `PRAGMA journal_mode = WAL` + `PRAGMA synchronous = NORMAL` + `PRAGMA foreign_keys = ON`。
  2. 阅读进度采用「滚动停止 350ms 防抖 + 2.5s 周期检查点 + `AppLifecycleState.inactive/paused/detached` 立即 flush」三重落库，同时记录 `scroll_offset` 与 `last_paragraph_index`（即使调整字号/行距仍能精确定位），进程被杀不丢进度。
  3. `reading_progress` 以 `(user_id, article_id)` 为主键、`vocabulary` 以 `(user_id, word_normalized, article_id)` 为唯一约束、`analytics_events` 以 `event_id` 为主键，所有写入天然幂等。
- **离线改动上行同步与冲突合并**（[conflict_resolver.dart](app/lib/core/sync/conflict_resolver.dart) & [server/src/index.mjs](server/src/index.mjs)）：
  - 所有本地写操作先落业务表并合并写入 `sync_outbox`（相同实体 Key 折叠去重），联网/下拉刷新时携带 `Authorization: Bearer <jwt>` 执行 `POST /api/sync/push` + `GET /api/sync/pull?user_id=...&since=<last_server_ts>`（增量游标持久化于 `lexi_last_sync_ts_<uid>`，避免重复全量拉取）；服务端对同步接口强制执行 JWT 验签（`401`）与防跨用户越权隔离（`403`）。
  - **`reading_progress` 冲突策略（语义合并 + 版本号 + LWW）**：
    - `total_read_seconds = max(local, remote)`（累计阅读时长单调递增，永不回退）
    - `is_completed = local || remote`（完读状态不可逆，不被旧端未读覆盖）
    - `progress_percent / scroll_offset / last_paragraph_index` 按 `updated_at` Last-Write-Wins，版本号 `version = max(local, remote) + 1`。
  - **`vocabulary` 冲突策略（Tombstone 软删除 + LWW）**：
    - 删除生词写入 `is_deleted = 1, deleted_at = ts` 墓碑记录，避免离线删除后被旧端同步复活；冲突时按 `updated_at` LWW 合并并递增 `version`。

---

## 四、本地数据库表结构、索引与迁移策略

### 1. 建表 SQL（Schema v1 + v2 + v3 + v4 + v5）
完整定义位于 [schema.dart](app/lib/core/db/schema.dart)：

```sql
-- 1. 用户表（本地持久化鉴权与 Token）
CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY,
  email TEXT NOT NULL UNIQUE,
  password_hash TEXT NOT NULL,
  display_name TEXT NOT NULL,
  access_token TEXT,
  token_expires_at INTEGER,
  last_login_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);

-- 2. 文章表（离线优先正文与元数据）
CREATE TABLE IF NOT EXISTS articles (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  subtitle TEXT NOT NULL,
  summary TEXT NOT NULL,
  category TEXT NOT NULL,           -- tech / business / culture / daily
  difficulty TEXT NOT NULL,         -- A2 / B1 / B2 / C1
  cover_asset TEXT NOT NULL,
  author TEXT NOT NULL,
  word_count INTEGER NOT NULL,
  estimated_minutes INTEGER NOT NULL,
  paragraphs_json TEXT NOT NULL,
  is_cached INTEGER NOT NULL DEFAULT 1,
  published_at TEXT NOT NULL,
  updated_at INTEGER NOT NULL
);

-- 3. 阅读进度表（联合主键幂等 + 同步版本号）
CREATE TABLE IF NOT EXISTS reading_progress (
  user_id TEXT NOT NULL,
  article_id TEXT NOT NULL,
  progress_percent REAL NOT NULL DEFAULT 0.0,
  scroll_offset REAL NOT NULL DEFAULT 0.0,
  last_paragraph_index INTEGER NOT NULL DEFAULT 0,
  is_completed INTEGER NOT NULL DEFAULT 0,
  completed_at INTEGER,
  total_read_seconds INTEGER NOT NULL DEFAULT 0,
  version INTEGER NOT NULL DEFAULT 1,
  sync_status TEXT NOT NULL DEFAULT 'pending',
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, article_id),
  FOREIGN KEY (article_id) REFERENCES articles(id) ON DELETE CASCADE
);

-- 4. 生词本表（软删除墓碑 + 原文出处锚点）
CREATE TABLE IF NOT EXISTS vocabulary (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  word TEXT NOT NULL,
  word_normalized TEXT NOT NULL,
  phonetic TEXT NOT NULL,
  part_of_speech TEXT NOT NULL,
  meaning_zh TEXT NOT NULL,
  meaning_en TEXT NOT NULL,
  example_sentence TEXT NOT NULL,
  article_id TEXT NOT NULL,
  paragraph_index INTEGER NOT NULL,
  context_sentence TEXT NOT NULL,
  is_deleted INTEGER NOT NULL DEFAULT 0,
  deleted_at INTEGER,
  version INTEGER NOT NULL DEFAULT 1,
  sync_status TEXT NOT NULL DEFAULT 'pending',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  UNIQUE (user_id, word_normalized, article_id),
  FOREIGN KEY (article_id) REFERENCES articles(id) ON DELETE CASCADE
);

-- 5. 本地埋点事件队列表（event_id 主键幂等去重 + 退避调度）
CREATE TABLE IF NOT EXISTS analytics_events (
  event_id TEXT PRIMARY KEY,
  event_name TEXT NOT NULL,
  user_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  app_version TEXT NOT NULL,
  platform TEXT NOT NULL,
  network_type TEXT NOT NULL,
  ts INTEGER NOT NULL,
  payload_json TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending',  -- pending / sending / sent / failed
  retry_count INTEGER NOT NULL DEFAULT 0,
  next_retry_at INTEGER NOT NULL DEFAULT 0,
  last_error TEXT,
  created_at INTEGER NOT NULL
);

-- 6. 离线变更同步 Outbox 表
CREATE TABLE IF NOT EXISTS sync_outbox (
  mutation_id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  entity_type TEXT NOT NULL,
  entity_key TEXT NOT NULL,
  operation TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  base_version INTEGER NOT NULL DEFAULT 1,
  status TEXT NOT NULL DEFAULT 'pending',
  retry_count INTEGER NOT NULL DEFAULT 0,
  next_retry_at INTEGER NOT NULL DEFAULT 0,
  last_error TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

-- 7. [v2 Migration] 每日阅读统计汇总表（支撑近 7 日柱状图与连续打卡）
CREATE TABLE IF NOT EXISTS daily_reading_stats (
  user_id TEXT NOT NULL,
  read_date TEXT NOT NULL,
  read_seconds INTEGER NOT NULL DEFAULT 0,
  articles_finished INTEGER NOT NULL DEFAULT 0,
  words_collected INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, read_date)
);

-- 8. [v3 Migration] SQLite FTS5 全文倒排索引虚拟表（BM25 相关度排序，100% 离线毫秒检索）
CREATE VIRTUAL TABLE IF NOT EXISTS articles_fts USING fts5(
  article_id UNINDEXED,
  title,
  subtitle,
  summary,
  body,
  tokenize = 'unicode61'
);

-- 9. [v3 Migration] 用户级离线搜索历史表
CREATE TABLE IF NOT EXISTS search_history (
  user_id TEXT NOT NULL,
  query TEXT NOT NULL,
  searched_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, query)
);

-- 10. [v4 Migration] 智谱 GLM 语境词义缓存表（(word_normalized, context_hash) 主键 0ms 复用）
CREATE TABLE IF NOT EXISTS ai_word_cache (
  word_normalized TEXT NOT NULL,
  context_hash TEXT NOT NULL,
  raw_word TEXT NOT NULL,
  context_sentence TEXT NOT NULL,
  contextual_meaning_zh TEXT NOT NULL,
  contextual_meaning_en TEXT NOT NULL,
  grammar_note TEXT NOT NULL,
  collocations_json TEXT NOT NULL,
  memory_tip TEXT NOT NULL,
  model TEXT NOT NULL,
  source TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (word_normalized, context_hash)
);

-- 11. [v4 Migration] 文章级 AI 摘要、混合 CEFR 难度分级与 3 题阅读理解测验缓存表
CREATE TABLE IF NOT EXISTS article_ai_enrichments (
  article_id TEXT PRIMARY KEY,
  summary_zh TEXT NOT NULL,
  takeaways_json TEXT NOT NULL,
  cefr_level TEXT NOT NULL,
  cefr_rationale TEXT NOT NULL,
  flesch_kincaid_grade REAL NOT NULL,
  quiz_json TEXT NOT NULL,
  model TEXT NOT NULL,
  source TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  FOREIGN KEY (article_id) REFERENCES articles(id) ON DELETE CASCADE
);

-- 12. [v5 Migration] 生词本新增 SM-2 遗忘曲线列 + 段落双语译文持久化缓存表
ALTER TABLE vocabulary ADD COLUMN ease_factor REAL NOT NULL DEFAULT 2.5;
ALTER TABLE vocabulary ADD COLUMN interval_days INTEGER NOT NULL DEFAULT 0;
ALTER TABLE vocabulary ADD COLUMN review_count INTEGER NOT NULL DEFAULT 0;
ALTER TABLE vocabulary ADD COLUMN next_review_at INTEGER NOT NULL DEFAULT 0;
ALTER TABLE vocabulary ADD COLUMN last_reviewed_at INTEGER;

CREATE TABLE IF NOT EXISTS paragraph_translations (
  article_id TEXT NOT NULL,
  paragraph_index INTEGER NOT NULL,
  translation_zh TEXT NOT NULL,
  source TEXT NOT NULL,
  model TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (article_id, paragraph_index),
  FOREIGN KEY (article_id) REFERENCES articles(id) ON DELETE CASCADE
);
```

### 2. 索引设计与版本迁移策略
- **核心索引**：
  - `idx_articles_cat_diff (category, difficulty, published_at DESC)`：加速分类+难度筛选与分页排序。
  - `idx_progress_user_updated (user_id, updated_at DESC)` & `idx_progress_completed (user_id, is_completed, completed_at DESC)`：加速最近阅读与完读统计。
  - `idx_vocab_user_active (user_id, is_deleted, created_at DESC)` & `idx_vocab_due_review (user_id, is_deleted, next_review_at)`：加速生词本有效词条与 SM-2 到期复习队列查询。
  - `idx_events_queue (status, next_retry_at, ts)` & `idx_events_name_ts (event_name, ts DESC)`：加速队列扫描与漏斗/趋势分析查询。
  - `idx_search_history_recent (user_id, searched_at DESC)` + `articles_fts` FTS5 倒排索引：加速历史检索记录与标题/正文全文检索。
  - `idx_ai_word_cache_created (created_at DESC)`：支撑 AI 语境释义缓存淘汰与统计。
- **迁移策略**：采用有序增量迁移脚本（`v1 → v2 → v3 → v4 → v5`），自动重建 FTS5 索引并兼容 iOS / Android / HarmonyOS `RdbStore`；在 [database_migration_test.dart](app/test/database_migration_test.dart) 中实测了从 `v1` 建库写数据后无损升级至 `v5`。

---

## 五、动效与交互清单（3.2 全部 4 项实现）

| 动效项 | 所在页面 | 实现方案 | 关键参数 | 性能取舍与不丢帧验证 |
| --- | --- | --- | --- | --- |
| **1. 共享元素转场 + 手势右滑取消回弹与底层视差** | 文章列表 ↔ 文章详情 | 自定义 `InteractiveHeroPageRoute` + `RouteParallaxUnderlay` + 封面/标题双 `Hero`（`articleTitleHeroShuttle` 基于 `TextStyle.lerp` 平滑插值字号/行高/色值；`HeroMode` 隔离离屏 Tab 防残影）+ 跟手横滑 `AnimationController.unbounded` + 底层页面 1:1 缩放/位移视差与松手惯性滑出衔接 | 转场 `400ms / 340ms easeOutCubic`；拖拽缩放 `1.0→0.935`、底层页面视差 `0.96→1.0 / -14px→0`、圆角 `0→28dp`；提交阈值 `dx ≥ 30%` 或 `vx ≥ 700px/s`；取消回弹 `SpringSimulation(mass: 1, stiffness: 420, damping: 32)` | `RepaintBoundary` 隔离详情子树；静默态保持节点拓扑稳定避免页面重建闪烁；仅使用合成层 `Transform` / `Opacity` |
| **2. 内容入场动效** | 文章列表、文章详情首屏 | 列表：首屏前 7 张卡片 `_StaggerEntranceCard` 错峰渐入位移；正文：`_contentIntroCtrl` 淡入+微位移浮现 | 列表：错峰 `45ms/项`、`380ms`、`Offset(0, 0.08)→0`、`Curves.easeOutQuart`；正文：延迟 `90ms`、`340ms`、`Offset(0, 0.045)→0` | 仅对当前筛选首次入场的可见项播放并缓存已播 ID，滚动复用不重复触发，杜绝快速滑屏抖动 |
| **3. 状态与进度动效** | 列表卡片、文章详情底部、完读弹窗 | 列表：自绘 `CustomPainter` 环形进度 (`AnimatedProgressRing`)；详情底部：浮动胶囊进度条 (`TweenAnimationBuilder`)；完读：单控制器 Canvas 54 粒子彩带 + `PathMetric` 矢量对勾 + 打卡光环 (`ArticleCelebrationOverlay`) | 进度条 `220ms easeOutCubic`；进度环 `360ms easeOutCubic`；粒子重力 `460px/s²` + 空气阻力指数衰减、`2400ms` | 自绘 Canvas 替代重型动画 JSON，内存与解析开销极低；粒子层包裹独立 `RepaintBoundary` |
| **4. 微交互反馈** | 词典弹层、分类栏、底部导航、列表加载 | ① 收藏按钮：`BounceBookmarkButton` 四段 `TweenSequence` 弹跳 + Canvas 放射星环脉冲；② 分类/底部 Tab：`AnimatedPositioned` 弹性滑块；③ 骨架屏：自绘 `ShaderMask` 线性扫光 (`LexiShimmer`) | 弹跳 `1.0→0.72→1.32→0.94→1.0` (`380ms`)；滑块 `300ms Curves.easeOutBack`；Shimmer `1350ms` 循环 | 纯 GPU Shader 与合成层变换；所有交互配合轻/中/重 `HapticFeedback` 触觉反馈 |
| **加分：跳回原文脉冲高亮 & 3D 闪卡翻面 & 跟随系统深色模式** | 生词本 / 闪卡 / 全局主题 | `Scrollable.ensureVisible` 精准定位目标段 + 琥珀脉冲框；`VocabFlashcardScreen` Y 轴透视 `0.0012` 3D 翻面；`ReaderThemeMode.system` 随系统亮暗实时切换并同步状态栏图标 | 滚动 `480ms`；3D 翻面 `420ms easeInOutCubic`；主题渐变 `280ms` | 零外部动画库；状态栏图标通过 `AnnotatedRegion<SystemUiOverlayStyle>` 自动适配深浅背景 |

> **如何验证不丢帧与实测帧率证据**：
> 1. App 内置 [performance_monitor.dart](app/lib/core/analytics/performance_monitor.dart)，通过 `SchedulerBinding.instance.addTimingsCallback` 持续采样最近 180 帧的 `buildDuration`、`rasterDuration` 与 `build + raster` 真实帧工作耗时（对照 60Hz `16.67ms` / 120Hz `8.33ms` 预算）及冷启动耗时，进入「调试面板」即可实时查看。
> 2. **iPhone 17 Pro 模拟器（iOS 26.4 · Debug 模式 + 同步 H.264 录屏负载）实测结果**（见下方截图 [`docs/06_debug_panel_fps.png`](docs/06_debug_panel_fps.png)）：
>    - **估算帧率**：`60.0 fps`
>    - **Build P95**：`4.8 ms` · **Raster P95**：`1.3 ms` · **P95 帧工作总耗时**：`6.3 ms`（低于 120Hz `8.33ms` 预算）
>    - **掉帧率 (`>16.67ms`)**：`2.8%` · **冷启动首帧耗时**：`273 ms`
> 3. 真机验收可通过 `flutter run --profile` 配合 Flutter DevTools Performance Timeline 进一步验证 AOT 编译下的 120fps 表现。

### 关键热点性能优化实测（Before → After）

在 [perf_benchmark_test.dart](app/test/perf_benchmark_test.dart) 与本地磁盘 SQLite 服务端基准测试中，对阅读渲染、埋点写入、SQLite 查询与服务端批处理进行了专项优化：

| 热点链路 | 优化前 | 优化后 | 提升倍数 | 核心手段 |
| --- | --- | --- | --- | --- |
| **阅读器滚动帧重建** | 每帧全页 `setState` 重建全部段落 + 350 个 `LongPressGestureRecognizer` | 滚动期 **0 次段落重建 / 0 次正则分词** | **>100×** UI 分配减少 | `ValueNotifier` 隔离底部进度条 + 预分词 + 懒加载 `SliverList.builder` + 段落级手势识别器复用 |
| **埋点 `track()` 200 次调用** | `884 ms`（`4.42 ms/evt`） | UI 调用 **`26.7 ms`**（`0.13 ms/evt`），单事务持久化总耗时 **`34 ms`** | **33×**（UI）/ **26×**（持久化） | 内存写缓冲 + O(1) 增量计数与去重 + 单次 WAL `Batch` 事务落库，消除每次写库 3× SQL + 50× JSON 解析 |
| **冷启动重复种子校验 ×100** | `117 ms` | **`1.58 ms`**（首次并行初始化 + `SharedPreferences` 版本快路径） | **74×** | `Future.wait` 并行打开 Prefs & SQLite + 版本标记短路 |
| **相邻文章查询 ×200** | `144 ms`（全表解析 24 篇正文 JSON） | **`27 ms`**（冷启动 1 次 + 199 次 O(1) 命中） | **5.3×**（稳态 >300×） | 不可变文章目录索引缓存 + `PRAGMA mmap_size=64MB / cache_size=16MB` |
| **洞察看板聚合 ×50** | `135 ms`（5 条串行 SQL + 2 次全表扫） | **`20 ms`**（4 条并行 + 单遍条件聚合 + 版本号缓存） | **6.8×**（稳态 >300×） | 合并漏斗与离线命中率为单遍 `CASE WHEN` 扫描 + `dataRevision` 精准失效缓存 |
| **Node 后端 500 条批量埋点（磁盘 SQLite）** | `174.9 ms`（`2,858 evt/s`） | **`19.8 ms`**（`25,213 evt/s`） | **8.8×** | 启动预编译全部 `PreparedStatement` + `BEGIN IMMEDIATE` 单事务提交 |

---

## 六、数据埋点与分析方案（核心加分项）

### 1. 事件模型与公共参数
所有事件统一携带不可变公共参数信封（[analytics_service.dart](app/lib/core/analytics/analytics_service.dart)）：
`event_id` (UUIDv4 幂等键) · `event_name` · `device_id` · `user_id` · `session_id` · `app_version` · `platform` · `network_type` · `ts` (UTC ms)

### 2. 埋点位置清单（16 类事件，强 Schema 校验）

| 事件名 (`event_name`) | 触发时机 | 必填业务参数 | 选填业务参数 |
| --- | --- | --- | --- |
| `app_open` | 冷启动首帧 / 切后台超时恢复 | `launch_type` (`cold`/`warm`) | `cold_start_ms`, `restored_session` |
| `page_view` | 主 Tab 页面切换 | `page_name` | `referrer_page`, `tab_index` |
| `article_list_expose` | 列表卡片满足有效曝光口径 | `article_id`, `category`, `difficulty`, `position`, `visible_ratio`, `dwell_ms` | `list_session_id` |
| `category_switch` | 切换分类或难度筛选 | `from_category`, `to_category` | `difficulty_filter`, `result_count` |
| `article_open` | 打开文章详情页 | `article_id`, `category`, `difficulty`, `source`, `is_offline_hit` | `resume_percent`, `target_paragraph` |
| `read_duration` | 有效阅读心跳/切后台/退出结算 | `article_id`, `duration_ms`, `max_scroll_depth`, `current_depth` | `theme`, `font_size`, `is_foreground`, `exit_reason` |
| `word_lookup` | 长按英文单词查词/命中短语 | `article_id`, `word`, `paragraph_index`, `dict_source` | `matched_lemma`, `is_offline_hit`, `phrase_match` |
| `word_collect` | 收藏或移除生词/短语 | `article_id`, `word`, `action` (`collect`/`remove`) | `vocab_total_count`, `paragraph_index` |
| `article_finish` | 滚动 ≥95% 或点击完成打卡 | `article_id`, `total_read_seconds`, `word_collected_count` | `streak_days`, `completion_trigger` |
| `article_share` | 分享/复制文章摘录 | `article_id`, `share_channel` | `quote_length` |
| `offline_cache_hit` | 离线态命中本地 SQLite 文章 | `resource_type`, `article_id`, `network_status` | `query_ms` |
| `ai_inference` | GLM 语境精讲、段落翻译或文章摘要/分级/测验推理（含缓存命中） | `feature`, `model`, `source`, `cache_hit`, `latency_ms` | `total_tokens`, `fallback_used`, `article_id` |
| `quiz_submit` | 提交 3 题阅读理解测验 | `article_id`, `difficulty`, `score`, `total_questions`, `passed`, `duration_ms` | `source`, `cefr_level` |
| `vocab_review` | SM-2 闪卡提交记忆评分 | `word`, `rating`, `review_count` | `interval_days`, `new_interval_days`, `ease_factor`, `response_ms`, `article_id` |
| `tts_listen` | 结束离线逐段听书朗读会话 | `article_id` | `paragraphs_played`, `speed_rate`, `duration_ms`, `paragraph_index` |
| `paragraph_translate` | 展开段内中英双语译文（含 SQLite 缓存命中） | `article_id`, `paragraph_index`, `source`, `cache_hit` | `latency_ms`, `model` |

### 3. 三大严谨统计口径（[analytics_rules.dart](app/lib/core/analytics/analytics_rules.dart)）
1. **会话切分规则 (`SessionSplitter`)**：冷启动、账号切换，或 App 退至后台超过 **30 秒**后再回到前台时轮换新 `session_id`；30 秒内切回沿用原会话。
2. **有效阅读时长口径 (`ReadingDwellMeter`)**：仅在「App 前台 `resumed`」且「阅读页可见」且「距上次交互未超过 **60 秒**空闲超时」时累计时长；单次结算 **≥ 3 秒**才计入有效阅读时长并上报，过滤误点秒退与锁屏挂机噪声。
3. **列表有效曝光口径 (`ImpressionEvaluator`)**：基于 `RenderBox` 视口交叉比例计算，卡片可见面积 **≥ 50%** 且连续停留 **≥ 500ms** 触发一次 `article_list_expose`，同一 `list_session_id` 下同一 `article_id` 自动去重。

### 4. 上报链路与可验证方式
- **上报与容量保护策略**：异步写本地 SQLite `analytics_events`（不阻塞 UI，非活跃 Tab 自动暂停曝光计时器）→ 满 **10 条** 或 **15 秒** 定时批量上报 → 失败按 **2s → 4s → 8s → 16s → 32s（±20% jitter，最多 5 次）** 指数退避重试 → 离线自动缓存不消耗重试次数，冷启动自动执行 **30 天已送达清理 + 5000 条待上报 FIFO 上限裁剪**与补报，`dispose()` 兜底刷盘不丢未落库缓冲 → 接收端基于 `event_id` 幂等去重。
- **可验证入口**：
  1. **App 内「阅读洞察」看板**：直接展示近 7 日阅读时长分布柱状图、曝光→打开→完读漏斗与离线命中率。
  2. **App 内「埋点与离线调试面板」**：查看待上报/已送达/失败队列计数、Token 存储介质与增量同步游标、最近批次上报回执、每条事件完整 JSON，支持 **「实时执行 3 条分析 SQL 报表（本地 SQLite）」** 表格直出，并提供「模拟飞行模式」「模拟服务端 503 故障」「一键批量上报」。
  3. **SQL 分析查询**（[analytics/queries.sql](analytics/queries.sql) & [analytics/run_analytics.mjs](analytics/run_analytics.mjs)）：

#### 示例分析输出（`node analytics/run_analytics.mjs --demo`）

**Query 1：近 7 日每日有效阅读时长分布 & 日活跃会话数**

| read_date | active_sessions | read_heartbeats | total_read_minutes | avg_segment_seconds |
| --- | --- | --- | --- | --- |
| 2026-12-03 | 1 | 1 | 3.58 | 215 |
| 2026-12-04 | 1 | 1 | 2.25 | 135 |
| 2026-12-05 | 1 | 1 | 5.67 | 340 |
| 2026-12-06 | 1 | 1 | 4.75 | 285 |
| 2026-12-07 | 1 | 1 | 3.17 | 190 |

**Query 2：文章「列表有效曝光 → 文章打开 → 完成精读」转化漏斗（按分类下钻）**

| category | exposed_articles | opened_articles | finished_articles | open_ctr_pct | finish_rate_pct |
| --- | --- | --- | --- | --- | --- |
| tech | 2 | 2 | 1 | 100 | 50 |
| daily | 2 | 1 | 0 | 50 | 0 |
| business | 2 | 1 | 1 | 50 | 100 |
| culture | 1 | 1 | 1 | 100 | 100 |

**Query 3：离线缓存命中率 & 不同难度文章取词密度与完读关联分析**

| difficulty | total_opens | offline_hit_pct | avg_lookups_per_open | finished_articles |
| --- | --- | --- | --- | --- |
| A2 | 1 | 100 | 0 | 0 |
| B1 | 1 | 100 | 1 | 1 |
| B2 | 3 | 100 | 1 | 2 |

---

## 七、可选本地同步后端接口清单

实现位于 [server/src/index.mjs](server/src/index.mjs)（Node.js 22+ 原生 `http` + `node:sqlite`）：

| 路径 | 方法 | 核心入参 | 核心出参 |
| --- | --- | --- | --- |
| `/api/health` | `GET` | — | `{ status, service, events_stored, ts }` |
| `/api/auth/register` | `POST` | `{ email, password, display_name }` | `{ user, token, expires_at }` |
| `/api/auth/login` | `POST` | `{ email, password }` | `{ user, token, expires_at }` |
| `/api/sync/push` | `POST` | Header `Authorization: Bearer <jwt>` + `{ user_id, reading_progress[], vocabulary[] }`（401 未登录 / 403 防越权） | `{ ok, processed_progress, processed_vocabulary, conflicts_resolved, server_ts }` |
| `/api/sync/pull` | `GET` | Header `Authorization: Bearer <jwt>` + `?user_id=...&since=...`（401 未登录 / 403 防越权） | `{ user_id, reading_progress[], vocabulary[], server_ts }` |
| `/api/analytics/batch` | `POST` | `{ events[] }` | `{ ok, accepted, duplicates, accepted_ids[], duplicate_ids[] }` |
| `/api/analytics/summary` | `GET` | — | `{ events_by_name[] }` |
| `/api/ai/status` | `GET` | — | `{ provider: 'zhipu_glm', configured, model, endpoint }` |
| `/api/ai/word-explain` | `POST` | Header `Authorization: Bearer <jwt>` + `{ word, context_sentence, article_title }` | `{ ok, model, cache_hit, total_tokens, data }`（SQLite `ai_cache` 共享缓存） |
| `/api/ai/analyze-article` | `POST` | Header `Authorization: Bearer <jwt>` + `{ article_id, title, paragraphs[], baseline_cefr, baseline_fk_grade }` | `{ ok, model, cache_hit, total_tokens, data: { summary_zh, takeaways, cefr_level, cefr_rationale, quiz[] } }` |
| `/api/ai/translate-paragraph` | `POST` | Header `Authorization: Bearer <jwt>` + `{ article_id, article_title, paragraph_index, paragraph }` | `{ ok, model, cache_hit, total_tokens, data: { translation_zh } }`（SQLite `ai_cache` 共享缓存） |

### 智谱 GLM AI 接入与零 Key 离线降级说明
- **推荐启动方式（Node BFF 代理模式）**：
  ```bash
  ZHIPU_API_KEY=<你的智谱API_Key> ZHIPU_MODEL=glm-4-flash node server/src/index.mjs
  ```
- **免后端单机调试模式**：进入 App 调试面板「智谱 GLM AI 引擎配置」，选择模型（`glm-4-flash` / `glm-4.5-flash` / `glm-4-air` / `glm-4-plus`）并填入个人 Key（加密写入本机 iOS Keychain / Android Private Vault，绝不入库 Git），点击「测试 GLM 连通性」即可直连 `https://open.bigmodel.cn/api/paas/v4/chat/completions`。
- **离线 / 未配置 Key 兜底**：自动切换至端侧 0ms `ReadabilityGrader`（Flesch-Kincaid + 长难词密度）与 `OfflineAiFallbackGenerator`，查词语境精讲、文章摘要分级、3 题带证据段落定位测验以及「粘贴导入自定义英文文章」全部保持 100% 离线可用、零报错。

---

## 八、打包、签名与上架思路

### 1. iOS (App Store / TestFlight)
1. **证书与描述文件**：在 Apple Developer Portal 注册 App ID (`com.lexiread.app`)，配置 Distribution 证书与 App Store Provisioning Profile；生产 CI 中使用 Fastlane `match` 或 App Store Connect API Key（`.p8`）统一管理签名，避免把证书提交进 Git。
2. **隐私与合规**：补齐 `PrivacyInfo.xcprivacy`（声明 `UserDefaults` 与磁盘时间戳 API 用途）、移除 `NSAllowsLocalNetworking` 调试配置（生产全量走 HTTPS/TLS 1.3）。
3. **构建与分发**：执行 `flutter build ipa --release --obfuscate --split-debug-info=build/symbols`，通过 `xcrun altool` / `fastlane pilot` 上传 TestFlight 灰度验收，收集 Crash 符号表后提交 App Store 审核。

### 2. Android (Google Play / 国内应用商店)
1. **签名管理**：通过 `keytool` 生成 Upload Keystore（`.jks`），密钥路径与密码注入环境变量或 `android/key.properties`（已列入 `.gitignore`），在 `app/build.gradle.kts` 配置 `signingConfigs.release` 与 R8 混淆压缩（`isMinifyEnabled = true`, `isShrinkResources = true`）。
2. **产物格式**：Google Play 产出 AAB（`flutter build appbundle --release --obfuscate --split-debug-info=build/symbols`）并启用 Play App Signing；国内渠道（华为/小米/应用宝等）产出分 ABI APK（`flutter build apk --split-per-abi`），按需接入渠道标识与隐私合规弹窗初始化延迟。

### 3. HarmonyOS / OpenHarmony (`.hap`)
仓库已内置完整的 HarmonyOS Stage 模型工程（[app/ohos/](app/ohos/)），包含：
- **原生 ArkTS 通道**（[EntryAbility.ets](app/ohos/entry/src/main/ets/entryability/EntryAbility.ets)）：`com.lexiread/secure_storage`（`@kit.ArkData` 私有偏好仓）与 `com.lexiread/tts`（`@kit.CoreSpeechKit` 三级英文 TTS 兜底：优先 `en-US` Laura `person: 8` → 离线缺失语音包时后台静默 `downloadVoice` 并即时降级预装双语 `zh-CN` 音色），与 iOS/Android 能力对齐。
- **鸿蒙适配插件覆盖**（[pubspec_overrides.ohos.yaml](app/ohos/pubspec_overrides.ohos.yaml)）：三项鸿蒙插件均锁死到不可变 40 位 commit SHA（`sqflite_ohos`、`shared_preferences_ohos`、`connectivity_plus`），仅在编鸿蒙包时临时注入并在退出时自动清理，不污染 iOS/Android/CI。
- **真机签名**：使用 DevEco Studio 打开 `app/ohos` → `File -> Project Structure -> Signing Configs` 勾选 `Automatically generate signature`（或配置华为 AGC Release 证书），即可产出已签名 `entry-default-signed.hap` 并安装至鸿蒙真机/上架华为应用市场。

### 4. 三端统一一键打包与 SDK 版本治理
- **单一版本真源（[tool/sdk_versions.env](tool/sdk_versions.env)）**：统一锁定标准 Flutter (`3.44.4`)、OpenHarmony-SIG Flutter Tag (`3.44.9+ohos-1.0.0`)、共享 Dart 3.12.x 约束（`app/pubspec.yaml` 中 `">=3.12.2 <3.13.0"`）以及 CI 的 Java/Node 版本，本地脚本与 GitHub Actions CI 同源读取，杜绝双 SDK 漂移。
- **持久化隔离缓存**：SDK、隔离 XDG 配置与国内 Gradle 镜像 init 脚本均缓存在 `~/.cache/lexiread/sdks/`，不修改全局 `~/.config/flutter`、`~/.gradle` 与用户签名证书；Android 端无法直连 Google Maven 时自动启用阿里云 + Flutter-CN 镜像。
- **一键打包 Android + iOS + 鸿蒙**（[build_all.sh](app/scripts/build_all.sh)）：
  ```bash
  cd app
  # 一键产出 Android (.apk) + iOS (.ipa) + HarmonyOS (.hap) 及 dist/SHA256SUMS.txt
  ./scripts/build_all.sh --strict-sdk

  # 常用参数示例
  ./scripts/build_all.sh --mode debug                    # 打三端 Debug 包
  ./scripts/build_all.sh --platforms android,ohos        # 只打指定平台
  ./scripts/build_all.sh --signed --check                # 先跑全量测试，iOS 走 Xcode 签名 IPA
  ```
  所有产物与校验和统一输出到仓库根目录 `dist/`（已列入 `.gitignore`）：
  - `dist/LexiRead-<version>-android-release.apk`
  - `dist/LexiRead-<version>-ios-release-unsigned.ipa`（传 `--signed` 时输出 `-signed.ipa`）
  - `dist/LexiRead-<version>-ohos-arm64-release-unsigned.hap`（DevEco 已配签名时自动输出 `-signed.hap`）
  - `dist/SHA256SUMS.txt`

### 5. CI/CD 工程化
仓库已集成 [.github/workflows/ci.yml](.github/workflows/ci.yml)（3 个并行 Job，Actions v5，全部同源读取 [tool/sdk_versions.env](tool/sdk_versions.env)），在每次 `push` / `pull_request` 自动执行：
- **Flutter Lint, Format & Tests**：版本清单读取 + 校验 3 个鸿蒙插件均为 40 位不可变 commit SHA + Dart 格式检查 (`dart format --set-exit-if-changed`) + 静态分析 (`flutter analyze --fatal-warnings`) + 全量单元/Widget/性能基准测试 (`flutter test`)
- **Android Debug APK Build**：按版本清单安装 Java + Flutter 真实编译 Android Kotlin 原生通道与 Gradle Debug APK (`flutter build apk --debug`)，保证双端可构建
- **Optional Node Sync Server & SQL Analytics**：Node 后端 JWT 鉴权/防越权/同步冲突/幂等集成测试 (`node --test`) + SQL 报表脚本验活。

---

## 九、演示素材（iPhone 17 Pro 模拟器实采）

### 1. 动效演示录屏（15.8s · 60fps H.264）
- 视频文件：[`docs/lexiread_demo_motion.mp4`](docs/lexiread_demo_motion.mp4)（2.4 MB）
- 完整演示：弹性分类滑块与列表 Stagger 入场 → 列表卡片到详情页封面/标题共享元素 Hero 转场 → **右滑手势中途取消物理弹簧回弹** → 长按单词离线查词与收藏按钮形变弹跳 → 护眼暖黄主题切换 → 滚动至文末自动触发自绘 Canvas 54 粒子彩带与对勾庆祝 → 右滑越过阈值 Hero 飞回列表。

### 2. 核心页面实机/模拟器截图（6 张）

| 1. 飞行模式离线文章列表 | 2. 阅读位置恢复 + 长按离线取词 | 3. 护眼主题 + Canvas 读完庆祝 |
| :---: | :---: | :---: |
| ![飞行模式离线文章列表](docs/01_article_list_offline.png) | ![长按离线取词](docs/02_reader_word_lookup.png) | ![读完粒子庆祝](docs/03_celebration_streak.png) |

| 4. 生词本 + 跳回原文出处 | 5. 阅读洞察看板（7日时长与漏斗） | 6. 埋点队列、离线开关与实时帧率证据 |
| :---: | :---: | :---: |
| ![生词本](docs/04_vocabulary_book.png) | ![阅读洞察看板](docs/05_insights_dashboard.png) | ![埋点与帧率面板](docs/06_debug_panel_fps.png) |

---

## 十、已知缺陷与后续优化思路

1. **云端同步后端持久化安全与词级同步**：当前可选 Node 同步后端已支持 JWT 鉴权、防越权隔离、LWW/单调合并及 GLM BFF 缓存；生产部署时应将 `JWT_SECRET` 与 `PASSWORD_SALT` 迁移至环境变量/KMS，密码散列升级为 `scrypt`/`Argon2id`，并将 `vocabulary` 的 SM-2 复习进度字段纳入双端同步合并。
2. **离线词库规模化与词级跟读高亮**：当前已内置 1,617 条精选词典（含 75 条常用习语短语）支持语境短语识别与整段离线听书高亮；后续可按需挂载压缩后的 ECDICT 分片 SQLite 词库，并接入原生 TTS `willSpeakRangeOfSpeechString` / `UtteranceProgressListener` 回调实现词级卡拉 OK 同步高亮。
3. **大规模分页游标与多设备推送**：当前已实现基于 `since` 时间戳游标的增量拉取与段落级 `SliverList.builder` 懒加载；面对海量生词/文章历史时，服务端可进一步演进为基于单调 `seq_id` 的分页游标拉取与 WebSocket/SSE 实时失效推送。
