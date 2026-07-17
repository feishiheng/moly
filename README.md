<div align="center">

# Moly

**一个本地优先的 iPhone 滚动规划工具**

维护一个活跃目标和一个可执行、可验证的当前行动。
AI（DeepSeek）只在用户显式需要时被调用，其余时间完全离线。

![iOS](https://img.shields.io/badge/iOS-17%2B-000000?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-0A84FF)
![Dependencies](https://img.shields.io/badge/dependencies-0-34C759)
![Version](https://img.shields.io/badge/version-1.0.0-8E8E93)

</div>

## 功能

**AI 规划（DeepSeek，按需调用）**

- 首次启动验证 API Key，存入仅限本机解锁访问的 Keychain
- 目标澄清、计划创建与修订、下一行动选择、反馈处理、完成判断
- 结构化 JSON 响应、本地契约校验、一次修复重试、过期响应拦截

**滚动执行**

- 一个活跃目标、2–5 个短视野里程碑、一个当前行动
- 单指令首页；目标、阶段、预计时间、证据、理由、假设按需查看
- 记录结果后立即进入安静状态，不自动请求或展示下一行动
- 尚未开始的延期、执行中暂停、恢复位置、一次性本地提醒
- 卡点反馈与来源行动完整保留
- 想法箱（App 图标长按捕获）、目标暂停与恢复、行动记录与计划历史

**数据主权**

- 原子 JSON 本地持久化，损坏或矛盾数据绝不覆盖原文件
- 全量 JSON 导出与空状态恢复、当前目标 Markdown 导出、永久删除
- 深色模式、Dynamic Type、VoiceOver 标签、减少动态效果兼容

## 技术栈

- SwiftUI · Foundation `URLSession` / `Codable`
- Security Keychain Services · UserNotifications
- iOS 17+，仅 iPhone
- 零第三方依赖
- 无服务器、无账号、无遥测、无广告、无云同步

## 构建与运行

本机 shell 需要先提供签名与设备信息：

```fish
set -gx MOLY_DEVELOPMENT_TEAM <Apple Developer Team ID>
set -gx MOLY_BUNDLE_ID <Bundle Identifier>
set -gx MOLY_DEVICE_ID <iPhone Device ID>
```

构建并安装到真机：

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

## 测试

自动化测试完全离线，真实 DeepSeek 请求只在用户提交目标、回答问题、确认方向或主动规划时发出，永不进入测试：

```bash
xcodebuild \
  -project Moly.xcodeproj \
  -scheme Moly \
  -destination 'platform=iOS Simulator,name=<Simulator Name>' \
  CODE_SIGNING_ALLOWED=NO \
  test
```

## 数据与隐私

规划状态保存在本机：

```text
Application Support/Moly/moly-state-v3.json
```

API Key 只存 Keychain，不进入状态文件、导出、通知或日志。发给 DeepSeek 的只是本次决定的最小上下文，网络目的地只有 `https://api.deepseek.com`。V1 使用新的通用 schema；首次切换会移除旧开发数据文件并从空状态开始。

## 文档

- [PRODUCT_SPEC.md](PRODUCT_SPEC.md) — 长期产品不变量
- [V1_SPEC.md](V1_SPEC.md) — V1 实现契约与发布条件
- [AGENTS.md](AGENTS.md) — 面向 AI 编码代理的项目说明
