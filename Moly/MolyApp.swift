import SwiftUI
import UIKit

extension Notification.Name {
    static let molyCaptureIdea = Notification.Name("moly.capture-idea")
}

final class MolyAppDelegate: NSObject, UIApplicationDelegate {
    private let captureShortcutType = "com.moly.capture-idea"

    /// 冷启动经图标快捷操作进入时先落标志；等本地状态加载完成后由根视图消费，
    /// 避免通知早于界面订阅而静默丢失。
    private(set) static var coldStartCaptureRequested = false

    static func consumeColdStartCaptureRequest() -> Bool {
        defer { coldStartCaptureRequested = false }
        return coldStartCaptureRequested
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        application.shortcutItems = [
            UIApplicationShortcutItem(
                type: captureShortcutType,
                localizedTitle: "捕获想法",
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "plus"),
                userInfo: nil
            )
        ]

        if let shortcut = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem,
           shortcut.type == captureShortcutType {
            Self.coldStartCaptureRequested = true
            return false
        }
        return true
    }

    func application(
        _ application: UIApplication,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard shortcutItem.type == captureShortcutType else {
            completionHandler(false)
            return
        }
        NotificationCenter.default.post(name: .molyCaptureIdea, object: nil)
        completionHandler(true)
    }
}

@main
struct MolyApp: App {
    @UIApplicationDelegateAdaptor(MolyAppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environmentObject(store)
                .task {
                    await store.load()
                }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    Task {
                        await store.refreshForForeground()
                    }
                }
        }
    }
}
