import Foundation
import AppKit
import Darwin

/// 退出微信：优先使用 Cocoa `NSRunningApplication.terminate()` 优雅退出（无需触发自动化权限弹窗），
/// 必要时回退到强杀（`forceTerminate` + `SIGKILL`），并同步结束小程序/Web 辅助进程，释放文件句柄。
/// 结束的均是当前用户的进程，不需要管理员权限。
enum WeChatQuitter {
    static let appName = "WeChat"
    static let helperBundleIDs = [
        "com.tencent.xinWeChat.WeChatAppEx",
        "com.tencent.xinWeChat.WeChatMacPlugin",
    ]

    /// 优雅退出：优先用 NSRunningApplication.terminate()，不触发 macOS「自动化」授权弹窗。
    static func requestGracefulQuit() {
        for app in NSRunningApplication.runningApplications(
            withBundleIdentifier: WeChatDetector.bundleID
        ) {
            app.terminate()
        }
        for helperID in helperBundleIDs {
            for helper in NSRunningApplication.runningApplications(withBundleIdentifier: helperID) {
                helper.terminate()
            }
        }
    }

    /// 强制结束当前用户的全部微信主进程与辅助进程（无需提权）。
    static func forceKill() {
        let targets = [WeChatDetector.bundleID] + helperBundleIDs
        for id in targets {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                if !app.forceTerminate(), app.processIdentifier > 0 {
                    _ = Darwin.kill(app.processIdentifier, SIGKILL)
                }
            }
        }
    }

    /// 轮询等待微信退出，最多 timeout 秒；返回是否已退出。
    static func waitForExit(
        timeout: TimeInterval,
        pollInterval: TimeInterval = 0.3,
        isRunning: () -> Bool = WeChatDetector.isRunning
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !isRunning() { return true }
            try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
        return !isRunning()
    }

    /// 完整流程：优雅退出 → 等 graceTimeout → 仍运行则强杀 → 再等 forceTimeout。
    /// 依赖全部可注入，单测用假 closure 验证流程分支，不触碰真实微信。
    static func ensureQuit(
        graceTimeout: TimeInterval = 5,
        forceTimeout: TimeInterval = 3,
        isRunning: () -> Bool = WeChatDetector.isRunning,
        graceful: () -> Void = requestGracefulQuit,
        force: () -> Void = forceKill
    ) async -> Bool {
        guard isRunning() else { return true }
        graceful()
        if await waitForExit(timeout: graceTimeout, isRunning: isRunning) { return true }
        force()
        return await waitForExit(timeout: forceTimeout, isRunning: isRunning)
    }
}
