# Moly

Moly 是一个完全本地的 iPhone 原型。它不做任务列表，只在首页呈现一个可以立即开始、完成标准清楚的行动。

当前版本是 `0.1.0`，用于验证一个问题：**每次只面对一件足够小的事，是否能降低启动和中断恢复的成本？**

产品边界见 [MVP_SPEC.md](MVP_SPEC.md)。

## 已实现

- 预置 `rustc_codegen_gcc` 唯一主线和一个 5 分钟行动
- 首页只显示一个行动
- `完成 / 现在不合适 / 卡住`
- 第一次延期后稍后恢复；第二次必须改写或冻结
- 行动详情、完成标准、恢复提示与材料链接
- 捕获想法后默认进入冻结箱，不改变当前主线
- 完成时留下最小证据；选择 issue 时必须是具体链接，之后进入安静的休息状态
- 预置主线沿可验证结果依次推进：选 issue、读描述、留下疑问、找到源码入口；模板到此明确停止
- 诚实标注的离线模板建议，可编辑、接受或冻结
- 原子 JSON 本地保存；兼容早期草稿，损坏文件不会被静默覆盖
- 本地通知，锁屏文案不包含行动正文
- 核心状态与冷启动测试

## 技术范围

- SwiftUI
- Foundation
- UserNotifications
- iOS 17+
- 零第三方依赖
- 无服务器、账号、网络请求或 AI API

## 在 macOS 上运行

1. 用能够识别你当前 iPhone 系统版本的 Xcode 打开 `Moly.xcodeproj`。
2. 设置本机环境变量 `MOLY_DEVELOPMENT_TEAM` 和 `MOLY_BUNDLE_ID`。
3. 选择 `Moly` target，在 **Signing & Capabilities** 中确认你的开发团队和 Bundle Identifier。
4. 选择 iPhone 模拟器或你的真机并运行。

命令行真机部署需要本机提供：

```fish
set -gx MOLY_DEVELOPMENT_TEAM <你的 Apple Developer Team ID>
set -gx MOLY_BUNDLE_ID <你的唯一 Bundle Identifier>
set -gx MOLY_DEVICE_ID <你的 iPhone 设备 ID>
```

构建并安装：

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

运行测试：

```bash
xcodebuild \
  -project Moly.xcodeproj \
  -scheme Moly \
  -destination 'platform=iOS Simulator,name=<你的模拟器名称>' \
  test
```

也可以在 Xcode 中按 `Command-U`。

首次选择延期或主动开启每日提醒时，系统会请求通知权限。拒绝权限不会影响其他功能。

## 本地数据

完整状态保存在应用沙盒的：

```text
Application Support/Moly/moly-state-v1.json
```

写入使用原子替换。若文件无法解码，App 会停止覆盖并提示错误。原型阶段如需重新体验预置状态，可以从设备删除 App 后重新安装。

## 目前不做

- 真实 AI 拆解
- Screen Time 强制拦截
- 桌面伴侣与跨设备同步
- 多目标并行和任务仪表盘
- 打卡、积分或连续天数

先使用 7 天。若它没有降低“我现在该做什么”的判断负担，应修改行动大小和交互，而不是增加功能。

## 验证限制

本仓库是在 Linux 环境生成的；这里没有 Swift 工具链、Xcode 或 iOS SDK，因此无法在当前机器完成编译和模拟器测试。工程文件已按标准 Xcode project 结构生成，最终编译与签名需要在 macOS/Xcode 上完成。
