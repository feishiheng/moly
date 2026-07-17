# AGENTS.md

面向 AI 编码代理的项目说明。阅读本文件即可了解 Moly 的结构、构建方式与不可违反的约束。

## 项目概述

Moly 是一个本地优先的 iPhone 滚动规划工具（iOS 17+，仅 iPhone）：维护一个活跃目标和一个可执行、可验证的当前行动，用户只在需要时显式调用 AI（DeepSeek）规划。无账号、无服务器、无云同步、无遥测、无广告。当前版本 `1.0.0`。

权威规格文档（改动前先读）：

- [PRODUCT_SPEC.md](PRODUCT_SPEC.md)：长期产品不变量，不绑定具体 AI 提供商。
- [V1_SPEC.md](V1_SPEC.md)：V1 的具体实现契约与发布条件。DeepSeek 外部接口核对日期为 2026-07-16；外部接口变化不得通过放宽本地规划规则来兼容。
- [README.md](README.md)：已实现功能清单与本机构建步骤。

## 技术栈

- Swift 5 + SwiftUI，Xcode 工程（非 SwiftPM），无 Info.plist 文件（由 `INFOPLIST_KEY_*` 构建设置生成）。
- 零第三方依赖，也不要新增。网络只用 Foundation `URLSession` / `Codable`；Key 存储用 Security Keychain Services；提醒用 UserNotifications。
- 并发模型：持久化与网络依赖用 `actor` 隔离，UI 状态集中在 `@MainActor` 的 `AppStore`。

## 仓库结构

```text
Moly/
  MolyApp.swift    入口与 UIApplicationDelegate：注册"捕获想法"图标快捷操作，
                   通过 Notification.Name("moly.capture-idea") 转发给根视图
  Models.swift     全部领域模型（Goal/PlanHorizon/Milestone/PlannedAction/Evidence/
                   PlanningRevision/InboxIdea/Reminder 等）、AppSnapshot（本地状态根，
                   schemaVersion = 3，含 validated() 不变量校验）、PlannerEnvelope
                   （AI 响应信封 schema v1）及各操作的请求上下文结构
  DeepSeek.swift   KeychainAPIKeyStore（Keychain 存取）、DeepSeekClient（/models 验证
                   与 /chat/completions）、DeepSeekPlanner（AIPlanner 实现，含一次
                   修复重试）、系统提示词、DeepSeekError 错误映射
  AppStore.swift   @MainActor 状态中枢 AppStore、JSONSnapshotRepository（原子 JSON
                   持久化）、LocalReminderScheduler（本地通知）、规划引擎
                   （runPlanning / apply / commit）
  Views.swift      全部 SwiftUI 视图与 MolyTheme 视觉体系；AppRootView 是根界面状态机
  Assets.xcassets  AppIcon：单张 1024×1024 无 alpha PNG（路径单点概念），
                   由 design/app-icon.swift 生成
MolyTests/
  AppStoreTests.swift  离线 XCTest：内存假仓库、KeyStore/Validator/Reminder/Planner
                       桩与 TestClock
Moly.xcodeproj/    共享 scheme 为 Moly；签名与 Bundle ID 来自环境变量
design/            app-icon.swift：应用图标生成脚本
                   （swift design/app-icon.swift <输出.png>），改动后重新生成并替换 PNG
build/             本地构建产物（已 gitignore）
```

`AppStore` 通过协议注入全部外部依赖（`SnapshotRepository`、`ReminderScheduling`、`APIKeyStoring`、`APIKeyValidating`、`AIPlanner`），测试因此可以完全离线。

## 架构要点（改动必须保持）

### 提交管线

所有状态变更只能走 `AppStore.commit`（`Moly/AppStore.swift`）：

1. 复制当前 `snapshot` 为候选；2. 应用 mutation；3. `contextVersion += 1`；
4. `normalize(now:)`（到期的延期行动自动回到 ready）；5. `validated()` 全量校验；
6. 原子写入磁盘；7. 替换 `@Published` snapshot 并 reconcile 提醒。

任何一步失败都丢弃候选，原状态与磁盘文件不变。`persistenceBlocked` 时拒绝一切写入，绝不覆盖损坏文件。写操作通过 `saveWaiters` 串行化。

### 规划请求两阶段提交

`runPlanning` 先把 `PendingPlanningOperation`（含请求 ID 与 `contextVersion`）原子保存，再发网络请求；`apply` 只在请求 ID、`contextVersion`、线程操作类型全部匹配时才应用响应——过期响应、取消、失败都不改变状态。App 被杀后下次启动只提供"继续/放弃"（`InterruptedPlanningView`），不自动重发。

### AI 层契约

- `AIPlanner` 只有五个窄操作：`clarifyGoal` / `createOrRevisePlan` / `chooseNextAction` / `handleFeedback` / `assessCompletion`，不得合并成开放聊天入口。
- 模型 ID 与参数只存在于 `DeepSeekClient`：`deepseek-v4-pro`、thinking enabled、`reasoning_effort: high`、`stream: false`、`response_format: json_object`、`max_tokens: 4096`。
- 每次显式用户操作最多自动重试一次（契约/解码失败用修复提示重试；`500/503`/网络错误短暂等待后重试；`401` 走重新配置；`429` 停止自动请求）。
- 响应必须通过 `PlannerEnvelope.validated(for:)`：schemaVersion 为 1、operation 匹配、decision 在该操作允许集合内、计划 2–5 个里程碑、行动 5–15 分钟且指令单行不超过 120 字符（提示词另要求不超过 60 个汉字）。
- 澄清每轮最多三个问题，超过转为 `cannotPlan` 边界（见 `apply` 中 `askQuestion` 分支）。
- 所有付费 AI 请求只能由显式用户动作触发；启动、进前台、通知、安静状态、定时任务都禁止自动调用。提交证据只落盘，不调 AI。

### 根界面状态机

`AppRootView`（`Moly/Views.swift`）只根据已保存的领域状态选择唯一页面，顺序为：未加载 → 数据阻塞 → 缺 Key 且无离线数据 → 规划中 → 待处理操作中断 → 待回答问题 → 待确认计划 → 规划边界 → 草稿/无目标（目标输入）→ 当前行动（ready 单指令首页 / deferred·paused 恢复页）→ 安静状态。不要用 View 本地布尔值推断业务状态。

### 持久化

状态文件为 `Application Support/Moly/moly-state-v3.json`（schema v3），原子写入并启用 `.completeFileProtection`；加载时若发现旧的 `moly-state-v1.json` 直接删除并从空状态开始（V1 不为开发原型提供迁移）。导出为带 schemaVersion 的完整 JSON 或当前目标 Markdown；恢复只允许在空数据状态进行，先完整解码加校验再保存。

## 构建与运行

本机环境（fish shell）需要先提供：

```fish
set -gx MOLY_DEVELOPMENT_TEAM <Apple Developer Team ID>
set -gx MOLY_BUNDLE_ID <Bundle Identifier>
set -gx MOLY_DEVICE_ID <iPhone Device ID>
```

`DEVELOPMENT_TEAM` 与 `PRODUCT_BUNDLE_IDENTIFIER` 在 `project.pbxproj` 中直接引用这些环境变量。真机构建、安装、启动：

```bash
xcodebuild \
  -project Moly.xcodeproj \
  -scheme Moly \
  -configuration Debug \
  -destination "id=$MOLY_DEVICE_ID" \
  -derivedDataPath build/DerivedData \
  -allowProvisioningUpdates \
  build

xcrun devicectl device install app \
  --device "$MOLY_DEVICE_ID" \
  build/DerivedData/Build/Products/Debug-iphoneos/Moly.app

xcrun devicectl device process launch \
  --device "$MOLY_DEVICE_ID" \
  --terminate-existing \
  "$MOLY_BUNDLE_ID"
```

没有 CI 与 App Store 发布流程；发布条件见 V1_SPEC.md 第 20 节（含真机端到端验收）。

## 测试

自动化测试完全离线，真实 DeepSeek 请求永不进入测试：

```bash
xcodebuild \
  -project Moly.xcodeproj \
  -scheme Moly \
  -destination 'platform=iOS Simulator,name=<Simulator Name>' \
  CODE_SIGNING_ALLOWED=NO \
  test
```

- 单测试目标 `MolyTests`，XCTest + `@testable import Moly`，测试类标注 `@MainActor`。
- 用 `MemoryRepository`、`KeyStoreStub`、`KeyValidatorStub`、`ReminderSpy`、`PlannerStub`、`TestClock` 替换全部外部依赖；新增涉及 AppStore 的行为应沿用这些桩补测试。
- 现有覆盖：Key 验证与保存顺序、澄清与计划确认、记录结果进入安静状态、证据只在成功后被消费、失败保留待处理操作、三问后转边界、想法捕获不改变活跃目标、延期提醒、暂停恢复位置、卡点解阻引用来源行动、目标暂停/完成归档、并发捕获与加载串行化、损坏 JSON 不被覆盖、契约校验。
- 完整测试策略见 V1_SPEC.md 第 19 节。

## 代码风格约定

- 标识符用英文；用户可见文案、错误描述、提示词、注释一律使用简体中文（与现有代码一致）。
- 模型类型是带 `Codable, Equatable, Sendable` 的值类型 struct；外部资源句柄用 `actor`；跨边界注入用协议。
- 字符串清洗统一用 `String.trimmed`（定义在 `Models.swift`）。
- SwiftUI 视图集中在 `Views.swift`，视觉常量集中在 `MolyTheme`；遵循 V1_SPEC.md 第 9 节的单指令首页布局与中性暖色体系，不加渐变、插画、嵌套卡片、统计或鼓励文案。
- 错误用 `LocalizedError` 枚举给出中文 `errorDescription`，不静默吞错；涉及保存的失败必须保留原数据。

## 安全与隐私红线

- API Key 只存 Keychain（generic password，service `com.moly.deepseek`，`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`，不同步 iCloud）；绝不写入 snapshot、导出、UserDefaults、日志、通知或备份。
- 发给 DeepSeek 的只是本次决定的最小上下文（当前目标、当前计划版本、相关证据等），不发送无关目标、想法箱、通知设置或完整数据库；网络目的地只有 `https://api.deepseek.com`。
- 不保存或展示模型的 `reasoning_content`、原始提示词或原始响应。
- 零遥测、零行为分析、零广告，不接入远程崩溃/日志 SDK。
- AI 不能直接安排提醒、执行外部操作或修改数据；提醒必须用户确认后由本地代码创建（每个当前行动最多一个一次性提醒）。

## 领域不变量（不得违反）

- 任意时刻最多一个 `active` 目标、最多一个当前行动；想法捕获永不改变活跃目标或当前行动。
- 记录结果后立即进入安静状态，不自动请求或展示下一行动。
- 行动/证据历史不按条数静默删除；已被规划器消费的证据只能通过追加 correction 修正。
- 完成必须有证据；`horizonComplete`、`goalCompleteCandidate`、`cannotPlan` 是三种不同边界。
- 暂停目标完整保留计划、行动、证据关系（`GoalArchive`）；目标完成由用户确认，不由 AI 决定。
- 尚未开始的延期与执行中暂停是不同状态：暂停必须留恢复位置；首次延期可选提醒时间，第二次连续延期必须补充新信息（走 `handleFeedback`）。
- 卡点反馈的原行动保留为 `blocked`，解阻行动必须通过 `sourceActionID` 引用来源行动。
