# Moly V1 规范

状态：已实现，待真实 Key 真机流程验收  
平台：iPhone，iOS 17+  
定位：供单个用户长期使用的、本地优先的 AI 滚动规划工具

DeepSeek 外部接口核对日期：2026-07-16。实现和发布前必须再次核对官方模型、参数与错误码；外部接口变化不能通过放宽本地规划规则来兼容。

本文件定义 V1 的具体实现和发布条件。长期产品不变量见 [PRODUCT_SPEC.md](PRODUCT_SPEC.md)。

## 1. V1 结果

用户首次启动只配置一个 DeepSeek API Key，然后输入一个真实目标。Moly 使用 DeepSeek 完成目标澄清、短阶段规划、下一行动生成、反馈处理和完成判断。

V1 不包含任何示例目标、本地模板、实验说明或使用指标。正常产品状态中不得出现 `rustc_codegen_gcc`、GitHub issue 专用阶段或领域专用证据规则。

## 2. V1 用户路径

```text
输入 DeepSeek API Key
    ↓
验证并安全保存
    ↓
输入真实意图
    ↓
最多三个单问题澄清
    ↓
检查目标理解、成功标准、约束和短阶段骨架
    ↓
确认方向
    ↓
生成第一个行动
    ↓
进入单指令首页
```

失败时必须保留已经输入的内容，并允许原地重试或取消。

## 3. DeepSeek 接入

### 3.1 连接方式

- iPhone 直接请求 DeepSeek 官方 API，不建设 Moly 中转服务器。
- OpenAI 兼容 Base URL：`https://api.deepseek.com`。
- Chat Completion 路径：`/chat/completions`。
- 鉴权：`Authorization: Bearer <API_KEY>`。
- Key 验证：调用 `/models`，确认凭证有效且目标模型可用。
- 网络层只使用 Foundation `URLSession` 和 `Codable`。
- 不引入 OpenAI 兼容 SDK 或第三方网络依赖。

### 3.2 模型策略

V1 固定使用：

- `model`: `deepseek-v4-pro`
- `thinking.type`: `enabled`
- `reasoning_effort`: `high`
- `stream`: `false`
- `response_format.type`: `json_object`

用户不选择模型、端点、temperature 或提示词。模型 ID 和参数只存在于 `DeepSeekProvider`，不进入领域模型。

模型停用或接口契约变化时，Moly 明确提示需要更新应用；不得静默切换到低质量模型。

### 3.3 结构化规划接口

V1 不实现开放聊天或 Agent 循环。AI 层提供五个窄操作：

```swift
protocol AIPlanner {
    func clarifyGoal(_ context: GoalClarificationContext) async throws -> ClarificationDecision
    func createOrRevisePlan(_ context: PlanRevisionContext) async throws -> PlanDecision
    func chooseNextAction(_ context: NextActionContext) async throws -> ActionDecision
    func handleFeedback(_ context: FeedbackContext) async throws -> FeedbackDecision
    func assessCompletion(_ context: CompletionContext) async throws -> CompletionDecision
}
```

协议名称可以按代码库风格调整，但职责不得合并成一个任意聊天入口。

各操作的允许输入与结果：

| 操作 | 最小输入 | 允许的决定 |
| --- | --- | --- |
| `clarifyGoal` | 原始意图、已有回答、显式偏好 | `askQuestion`、`proposePlan`、`cannotPlan` |
| `createOrRevisePlan` | 完整目标契约、当前计划、用户纠正 | `askQuestion`、`proposePlan`、`revisePlan`、`cannotPlan` |
| `chooseNextAction` | 当前目标、计划、相关摘要、待处理证据 | `askQuestion`、`proposeAction`、`horizonComplete`、`goalCompleteCandidate`、`cannotPlan` |
| `handleFeedback` | 当前行动、来源行动、卡点或暂停反馈 | `askQuestion`、`proposeAction`、`revisePlan`、`cannotPlan` |
| `assessCompletion` | 成功标准、阶段状态、相关证据 | `askQuestion`、`horizonComplete`、`goalCompleteCandidate`、`cannotPlan` |

`clarifyGoal` 在信息已经充分时必须直接返回完整目标契约和计划提案，不能为了内部接口分层再自动发起第二次请求。

### 3.4 输出契约

每个响应必须包含：

- `schemaVersion`
- `operation`
- `decision`
- `rationale`
- `assumptions`
- `missingInformation`
- `changes`
- 对应操作的结构化 payload

统一响应信封：

```json
{
  "schemaVersion": 1,
  "operation": "chooseNextAction",
  "decision": "proposeAction",
  "rationale": "当前阶段最需要先获得一个可观察入口。",
  "assumptions": [],
  "missingInformation": [],
  "changes": [],
  "payload": {
    "action": {}
  }
}
```

示例只规定信封形状；具体行动字段由本地 Codable schema 定义，提示词中必须提供同版本 JSON 示例。

`decision` 只能取：

- `askQuestion`
- `proposePlan`
- `proposeAction`
- `revisePlan`
- `horizonComplete`
- `goalCompleteCandidate`
- `cannotPlan`

Moly 不显示或持久化 DeepSeek 的 `reasoning_content`。用户只看到最终决定、简短理由、明确假设和计划变更。

### 3.5 本地验证

AI 响应只有同时通过以下检查才能提交：

- HTTP 和 API 响应成功。
- `finish_reason` 必须为 `stop`；`length`、`content_filter`、`tool_calls` 和资源不足都不能提交。
- content 非空且能解码为当前 JSON schema。
- 操作类型与发出的请求一致。
- 所有 ID 引用属于当前目标和计划版本。
- 计划包含 2 至 5 个有效里程碑。
- 行动只有一个结果，并提供证据要求。
- 行动预计时间位于 5 至 15 分钟。
- 行动指令满足长度和内容约束。
- 响应不会创建第二个活跃目标或第二个当前行动。
- 响应不要求 Moly 执行外部操作。

失败时不得部分应用响应。

### 3.6 行动指令约束

- 使用一个直接、可执行的祈使句。
- 只包含一个结果，不捆绑多个任务。
- 包含明确对象和停止位置。
- 中文目标长度不超过约 60 个字，最多两句。
- 不重复预计时间、理由或证据说明。
- 不输出 Markdown、编号列表或鼓励性前言。

超长、抽象或包含多个行动时，Moly 使用修复提示自动重试一次。

### 3.7 重试与错误

每次显式用户操作最多自动重试一次：

- 空内容、JSON 解码失败或本地契约失败：使用修复提示重试一次。
- 临时网络错误、`500` 或 `503`：短暂等待后重试一次。
- `401`：提示 Key 无效，进入重新配置流程。
- `402`：提示 DeepSeek 余额不足。
- `429`：停止自动请求，允许稍后手动重试。
- `400` 或 `422`：视为客户端契约错误，不自动重试。

第二次失败后保留原状态和用户输入。不得后台循环重试。

### 3.8 请求生命周期

所有 AI 操作使用两阶段提交：

1. 原子保存用户输入、操作类型、请求 ID 和上下文版本。
2. 发起 DeepSeek 请求。
3. 验证响应仍对应同一请求和上下文版本。
4. 验证完整候选状态。
5. 原子保存候选状态并清除待处理操作。

App 被终止、请求取消或网络失败时保留待处理操作。下次启动只提供继续或放弃，不自动重新请求。

同一时刻最多一个规划请求。过期响应不得覆盖更新后的状态。

### 3.9 请求触发边界

允许触发 AI 请求的显式操作：

- 提交新目标。
- 回答澄清问题。
- 确认重新规划。
- 主动选择规划下一步。
- 提交卡点或规划纠正。
- 请求判断阶段或目标完成。

禁止在启动、进入前台、收到通知、安静状态或定时任务中自动调用 AI。

提交完成证据不立即调用 DeepSeek。证据先本地保存；用户下次主动规划时，用一次请求处理证据并选择下一行动。

## 4. API Key

- 首次启动显示一个安全输入框和连接按钮。
- 提供前往 DeepSeek 官方页面获取 Key 的次要入口。
- Key 通过 `/models` 验证后保存。
- 使用 Keychain generic password item。
- 可访问性设置为 `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`。
- 不同步到 iCloud Keychain。
- 不写入 AppSnapshot、UserDefaults、日志、备份或通知。
- 设置页只显示已连接、重新配置和删除 Key。
- 不展示模型名、token、请求次数、缓存或费用。
- 删除 Key 不删除规划数据，只暂停新的 AI 规划。

## 5. 发送给 DeepSeek 的上下文

每次构造一个可序列化、可检查的 `PlanningContext`。

只发送：

- 当前目标与成功标准。
- 当前目标的硬约束和显式全局规划约束。
- 当前计划版本和相关里程碑。
- 当前行动或被暂停的来源行动。
- 与本次决策相关的证据、卡点、恢复位置和用户纠正。
- 已完成阶段的简短摘要。

不发送：

- 无关目标、暂停目标或想法箱。
- 通知设置和设备信息。
- 完整数据库或无关历史。
- 外部引用指向的网页或文件内容。
- API Key 之外的任何凭证。

配置 Key 时一次性说明规划内容会发送给 DeepSeek。用户可以临时预览本次构造的上下文 JSON；预览不是持久诊断日志，也不保留原始提示词、原始响应或思考过程。

## 6. V1 本地数据模型

V1 使用领域无关的新 schema。最低实体集合：

- `Goal`
- `PlanHorizon`
- `Milestone`
- `Action`
- `Evidence`
- `PlanningRevision`
- `PendingPlanningOperation`
- `InboxIdea`
- `PlanningPreferences`
- `Reminder`

不得保留以下领域专用类型或规则：

- `OpenSourceStage`
- GitHub issue 专用 URL 校验
- 通过目标关键词选择模板
- 固定四步开源规划器

V1 不为当前开发原型的预置示例提供产品内迁移。开发安装在切换 V1 schema 时进行一次明确重置；正式 V1 数据从空状态开始。

## 7. 状态与历史

- 最多一个活跃目标和一个当前行动。
- 捕获想法不调用 AI，不改变活跃目标。
- 激活一个想法时，已有活跃目标必须经过确认后原子暂停。
- 暂停目标取消提醒，但完整保留计划、行动和证据。
- 行动历史和证据不按条数截断。
- 已被 AI 使用的证据通过追加 correction 修正。
- 尚未处理的待处理证据可以直接编辑。
- 删除整个目标时才永久删除所属计划、行动和证据。

持久化继续采用版本化 JSON 和原子替换。损坏或不一致的数据必须阻止覆盖原文件。

### 7.1 根界面状态

根界面只根据已保存的领域状态选择页面，不使用分散的 View 本地布尔值推断业务状态。

| 条件 | 根界面 |
| --- | --- |
| 本地状态未加载 | 读取状态 |
| 本地状态损坏或无法持久化 | 数据阻塞 |
| 缺少 API Key 且没有可离线使用的数据 | Key 设置 |
| 没有活跃目标 | 目标输入 |
| 存在待回答问题 | 单问题澄清 |
| 存在待确认计划或方向修订 | 计划确认 |
| 存在进行中的 AI 请求 | 对应流程的等待状态 |
| 当前行动为 `ready` | 单指令首页 |
| 当前行动为 `paused` 或 `deferred` | 恢复或稍后状态 |
| 没有当前行动且没有待确认决定 | 安静状态 |
| 规划器返回能力边界 | 规划边界 |

缺少 Key 但仍有已有数据时，用户可以继续查看、记录、暂停和使用提醒；只有触发新规划时才要求重新配置 Key。

### 7.2 关键状态转换

| 用户动作 | 原状态 | 成功后的状态 |
| --- | --- | --- |
| 保存有效 Key | Key 设置 | 目标输入或原有离线状态 |
| 提交原始意图 | 目标输入 | 单问题澄清或计划确认 |
| 回答澄清问题 | 单问题澄清 | 下一个问题或计划确认 |
| 确认计划 | 计划确认 | 单指令首页 |
| 记录结果 | 单指令首页 | 安静状态，证据待处理 |
| 规划下一步 | 安静状态 | 单问题澄清、单指令首页或规划边界 |
| 提交卡点 | 单指令首页 | 单问题澄清或解阻行动首页 |
| 暂停执行中行动 | 单指令首页 | 恢复状态 |
| 延期尚未开始的行动 | 单指令首页 | 稍后状态 |
| 恢复行动 | 恢复或稍后状态 | 单指令首页 |
| 确认切换目标 | 任意目标状态 | 原目标暂停，新目标进入澄清 |
| 确认目标完成 | 完成候选 | 目标归档并进入无活跃目标状态 |

任何转换只有在候选状态完整验证并保存成功后才允许改变界面。

## 8. 首次使用 UX

### 8.1 Key 设置

首屏不使用营销 Hero、功能轮播或示例。仅展示：

- Moly 名称
- DeepSeek API Key 安全输入框
- 连接按钮
- 一句本机保存与云端推理说明
- 获取 Key 的次要链接

### 8.2 目标输入

Key 验证后显示一个大输入区域：

> 你现在真正想推进什么？

用户只输入原始意图。目标结果、成功标准和约束由 AI 通过后续单问题流程补齐。

### 8.3 澄清

- 一次只显示一个问题。
- 优先使用少量明确选项；需要具体事实时使用自由文本。
- 每轮最多三个问题。
- 用户可以保存为想法并退出。

### 8.4 计划确认

确认页展示：

- Moly 对目标的理解
- 可观察成功标准
- 硬约束与重要假设
- 2 至 5 个阶段方向
- 本次规划理由

用户可以确认，或只指出一处错误并请求修订。阶段不能作为任务列表点击或提前激活。

## 9. 当前行动首页

### 9.1 内容

除导航和操作控件外，视觉主体只有一句行动指令。

首页不显示：

- 行动标题与说明的双层文本
- 目标名称
- 当前阶段
- 预计时间
- 完成标准
- 证据标签
- 为什么现在做
- 外部材料卡片
- 状态徽章
- 鼓励或解释文案

以上信息统一放入右上角详情 Sheet。

### 9.2 布局

- 顶部约 10%：左侧菜单、右侧详情，使用标准图标和标准触控尺寸，不加装饰性圆形底座。
- 中部约 65%：无卡片的行动指令，左对齐，限制最大阅读宽度，视觉中心略高于屏幕中心。
- 底部约 25%：固定操作区，与正文之间使用细分隔线和轻微材质变化。
- `记录结果` 是唯一带文字的主按钮。
- `稍后` 与 `卡住` 使用熟悉图标，并提供 VoiceOver 名称和 Tooltip/辅助说明。
- 标准字体尺寸下页面不滚动；超大辅助字体时正文区域可以滚动。

### 9.3 视觉体系

- 行动指令使用大号系统衬线字体。
- 导航、详情和控件使用系统无衬线字体。
- 使用中性暖白背景和接近黑色的正文。
- 主操作使用克制深绿色，延期使用中性灰，卡点使用低饱和警示色。
- 不使用渐变、装饰球体、插画、嵌套卡片或大面积单色变体。
- 支持浅色和深色模式、Dynamic Type、VoiceOver、提高对比度和减少动态效果。

### 9.4 详情 Sheet

统一展示：

- 证据要求
- 预计时间
- 所属目标与当前阶段
- 为什么现在做
- AI 理由、假设与计划变更
- 外部引用
- 暂停恢复位置

用户可以微调当前行动，或进入规划纠正流程。

## 10. 结果、稍后与卡住

### 10.1 记录结果

- Sheet 首先展示当前证据要求。
- `summary` 必填。
- `references` 可添加 URL、文件路径、提交哈希或其他外部标识。
- App 只验证结构，不声称验证外部事实。
- 提交后立即保存、取消行动提醒并进入安静状态。

### 10.2 稍后

先区分：

- 尚未开始
- 已经开始但被打断

尚未开始时选择明确提醒时间。第二次连续延期必须补充时间、场景或规划信息。

执行中暂停必须留下一句恢复位置，可以选择一次提醒；它不增加连续延期次数。

### 10.3 卡住

- 只问“什么阻止了你继续？”
- 用户提交一句自由文本。
- DeepSeek 对卡点分类，并生成解阻行动或提出一个必要问题。
- 原行动暂停并保留，解阻行动引用来源行动。
- 不要求用户先选择固定分类。

## 11. 安静状态

- 中部只显示一句安静回执。
- 不显示统计、连续天数、鼓励语、下一行动预览或庆祝动画。
- 底部只保留 `规划下一步` 主按钮。
- 用户可以显式设置一次“回来规划”提醒。
- 安静状态不自动调用 AI，也不自动生成下一行动。

## 12. 想法箱与目标切换

- 首页不显示捕获按钮。
- 菜单提供“捕获想法”。
- App 图标长按提供“捕获想法”快捷操作。
- 捕获只保存原始文本，不调用 AI。
- 从想法开始规划时，如果存在活跃目标，必须先确认将其暂停。
- 切换时目标、当前行动和提醒一起原子迁移。

## 13. 提醒

- AI 可以返回一个提醒建议和理由，但不能直接安排。
- 用户确认或修改后才创建本地通知。
- 每个当前行动最多一个一次性提醒。
- V1 不提供默认每日重复提醒。
- 行动完成、暂停目标、替换行动或切换目标时取消对应提醒。
- 安静状态只支持用户显式创建的一次规划提醒。
- 锁屏正文默认不显示目标或行动内容。
- 点击通知直接回到对应行动或规划状态。
- 拒绝通知权限不影响规划、记录和数据访问。

## 14. 离线与不可用状态

离线或 DeepSeek 不可用时：

- 可以查看目标、计划、当前行动、详情和历史。
- 可以提交证据、暂停位置、延期和卡点。
- 可以使用已经安排的本地提醒。
- 新规划、下一行动和重新规划保持待处理。
- 不启用本地模板或泛化行动作为降级。
- 网络恢复后由用户显式继续待处理请求。

## 15. 导出与恢复

V1 提供：

- 单个目标导出为人类可读 Markdown。
- 全量状态导出为带 schemaVersion 的 JSON。
- 从有效 JSON 恢复到空数据状态。

导出不得包含 API Key、原始思考、原始提示词、网络日志或诊断信息。

恢复流程必须先完整解码、迁移和验证。任何失败都不能覆盖当前状态。V1 不实现自动合并、账号或云同步。

## 16. 设置

设置页只包含：

- DeepSeek 已连接、重新配置和删除 Key
- 通知权限状态
- 显式全局规划约束
- 数据导出、恢复和永久删除
- 隐私与发送数据说明

不显示模型设置、token、费用、请求次数、缓存、实验指标或行为统计。

## 17. 隐私与诊断

- 零遥测、零行为分析、零广告。
- 不接入远程崩溃或日志 SDK。
- 本地诊断不得包含 Key、目标正文、证据或请求内容。
- 不构建隐式跨目标画像。
- 用户明确确认的全局约束可查看、编辑和删除。
- 网络目的地只包括 DeepSeek 官方 API，以及用户主动交给系统打开的外部引用。

## 18. 不做

- 本地模板规划器
- 示例目标与实验流程
- 开放聊天或自主 Agent
- DeepSeek Tool Calls 和外部工具执行
- 多个活跃目标或多个当前行动
- 手工新建独立任务
- 日历读取、写入和 timeboxing
- 自动网页或文件抓取
- 二进制附件保存
- 默认每日提醒
- 模型、端点或提示词配置
- token 和费用界面
- 云同步、账号、团队和社交
- 游戏化、连续天数和行为追踪

## 19. 测试策略

自动化测试完全离线：

- 使用假 `AIPlanner` 和假 `DeepSeekClient`。
- 覆盖五类规划操作和所有决定类型。
- 覆盖空内容、非法 JSON、未知 schema、超长行动、无证据行动和矛盾状态。
- 覆盖取消、超时、重复响应、过期上下文和并发用户操作。
- 覆盖 Keychain 添加、替换、读取和删除的错误映射。
- 覆盖离线记录、待处理操作和冷启动恢复。
- 覆盖暂停、第二次延期、解阻分支和目标切换。
- 覆盖导出、空状态恢复、损坏文件和原子写入失败。
- UI 测试覆盖首次使用、单指令首页、详情 Sheet 和 Dynamic Type。

真实 DeepSeek 只用于显式手工集成验证，不进入普通测试或 CI。

## 20. V1 发布条件

V1 只有在以下条件全部满足时才算完成：

- 首次启动从 Key 配置顺利进入真实目标输入。
- 真实 DeepSeek 能完成澄清、计划确认和首个行动生成。
- 五个结构化规划接口均有离线契约测试。
- AI 失败、取消或过期响应不会破坏本地状态。
- 首页在常见 iPhone 尺寸与辅助字体下保持单指令焦点且无重叠。
- 证据、暂停、延期、卡点解阻、计划纠正和目标切换可完整闭环。
- 想法、暂停目标、历史和提醒保持正确归属。
- Key 只存在于 Keychain，备份不包含秘密。
- 离线时已有行动、记录与提醒继续工作。
- Markdown 导出与 JSON 恢复通过验证。
- 全部自动化测试通过。
- 在真机完成一次端到端流程：配置 Key、澄清目标、确认计划、生成行动、记录结果、再次规划。

## 21. 外部接口参考

- [DeepSeek API 快速开始](https://api-docs.deepseek.com/)
- [DeepSeek Chat Completion](https://api-docs.deepseek.com/api/create-chat-completion)
- [DeepSeek JSON Output](https://api-docs.deepseek.com/guides/json_mode)
- [DeepSeek Thinking Mode](https://api-docs.deepseek.com/guides/thinking_mode)
- [DeepSeek 模型与价格](https://api-docs.deepseek.com/quick_start/pricing/)
- [DeepSeek 错误码](https://api-docs.deepseek.com/quick_start/error_codes)
- [Apple Keychain Services](https://developer.apple.com/documentation/security/keychain-services)
- [Apple Keychain 可访问性](https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility)
