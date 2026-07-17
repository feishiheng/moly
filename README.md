# Moly

Moly 是一个本地优先的 iPhone 滚动规划工具。它维护一个活跃目标和一个可执行、可验证的当前行动；用户只需在需要时主动调用 AI 规划。

当前代码版本是 `1.0.0`。长期产品边界见 [PRODUCT_SPEC.md](PRODUCT_SPEC.md)，V1 的具体契约见 [V1_SPEC.md](V1_SPEC.md)。

## 已实现

- 首次启动验证 DeepSeek API Key，并保存到仅限本机解锁访问的 Keychain
- DeepSeek 目标澄清、计划创建与修订、下一行动选择、反馈处理和完成判断
- 结构化 JSON 响应、本地契约校验、一次修复重试和过期响应拦截
- 一个活跃目标、2 至 5 个短视野里程碑和一个当前行动
- 单指令首页；目标、阶段、预计时间、证据、理由、假设和引用按需查看
- 结果记录后立即进入安静状态，不自动请求或展示下一行动
- 尚未开始的延期、执行中暂停、恢复位置和一次性本地提醒
- 卡点反馈与来源行动完整保留
- 想法箱、目标暂停与恢复、行动记录和计划历史
- 全量 JSON 导出与空状态恢复、当前目标 Markdown 导出和永久删除
- App 图标长按捕获想法
- 原子 JSON 本地保存；损坏或矛盾数据不会覆盖原文件
- 深色模式、Dynamic Type、VoiceOver 标签和减少动态效果兼容

## 技术范围

- SwiftUI
- Foundation `URLSession` / `Codable`
- Security Keychain Services
- UserNotifications
- iOS 17+
- 零第三方依赖
- 无 Moly 服务器、账号、遥测、广告或云同步

## 本地环境

本机 fish 配置需要提供：

```fish
set -gx MOLY_DEVELOPMENT_TEAM <Apple Developer Team ID>
set -gx MOLY_BUNDLE_ID <Bundle Identifier>
set -gx MOLY_DEVICE_ID <iPhone Device ID>
```

构建并安装真机：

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

运行离线测试：

```bash
xcodebuild \
  -project Moly.xcodeproj \
  -scheme Moly \
  -destination 'platform=iOS Simulator,name=<Simulator Name>' \
  CODE_SIGNING_ALLOWED=NO \
  test
```

真实 DeepSeek 请求只在用户提交目标、回答问题、确认方向或主动规划时发出，不进入普通测试。

## 本地数据

规划状态保存在：

```text
Application Support/Moly/moly-state-v3.json
```

API Key 不进入该文件、导出、通知或日志。V1 使用新的通用 schema；首次切换会移除旧开发数据文件并从空状态开始。
