// 仅用于 fork 的本地构建。先核对包内更新配置，再按录音、文件和历史任务
// 的实时状态决定是否交还安装控制权。等待只在内存中生效，不保存跨启动任务。
#if FORK_BUILD && LOCAL_BUILD
import Combine
import Foundation

enum ForkUpdatePolicy {
    static let feedURL = "https://github.com/GdUniverse/VoiceInk/releases/latest/download/appcast.xml"

    /// 防止打包时漏换上游更新源或遗漏安全开关。实际签名由 Sparkle 验证。
    static func accepts(_ info: [String: Any]) -> Bool {
        guard info["SUFeedURL"] as? String == feedURL,
              let key = info["SUPublicEDKey"] as? String,
              Data(base64Encoded: key)?.count == 32 else { return false }

        return info["SUVerifyUpdateBeforeExtraction"] as? Bool == true
            && info["SURequireSignedFeed"] as? Bool == true
            && info["SURequireFeedBundleIdentifier"] as? Bool == true
            && info["SUSignedFeedFailureExpirationInterval"] as? Int == 0
            && info["SUAllowsKeyRotationBeforeExtraction"] as? Bool == false
            && info["SUAllowsPackageUpdates"] as? Bool == false
            && info["SUEnableInstallerLauncherService"] as? Bool == false
    }

    /// 手动检查始终可用。后台检查执行前重新读取用户偏好，覆盖刚关闭开关的情况。
    static func allowsCheck(manual: Bool, automatic: Bool) -> Bool {
        manual || automatic
    }
}

/// Sparkle 的检查和下载无需占用任务资源，只推迟会触发退出或重启的安装阶段。
@MainActor
final class UpdateRelaunchGuard {
    static let shared = UpdateRelaunchGuard()

    @Published private(set) var waitingForIdle = false
    private var activeSession = false
    private var historyTasks = 0
    private var installing = false
    private var continuation: (() -> Void)?

    func setActivity(recording: RecordingState, assistantBusy: Bool, processingQueue: Bool) {
        activeSession = recording != .idle || assistantBusy || processingQueue
        resumeIfIdle()
    }

    /// 历史窗口和快捷键可同时发起任务，须等最后一个任务完成写入。
    func beginHistoryTask() {
        historyTasks += 1
    }

    func endHistoryTask() {
        historyTasks -= 1
        resumeIfIdle()
    }

    /// 返回 true 时由本对象持有安装回调，返回 false 时由 Sparkle 直接继续。
    func postponeIfBusy(_ action: @escaping () -> Void) -> Bool {
        guard activeSession || historyTasks > 0 else { return false }
        continuation = action
        waitingForIdle = true
        return true
    }

    func willInstall() {
        installing = true
    }

    /// 安装器发出退出请求前可能又开始录音。仅在主动更新阶段延迟该请求，
    /// 不干预普通退出或等待用户自行退出的后台更新。
    func postponeUpdateExit(_ action: @escaping () -> Void) -> Bool {
        installing && postponeIfBusy(action)
    }

    func cancel() {
        installing = false
        continuation = nil
        waitingForIdle = false
    }

    private func resumeIfIdle() {
        guard !activeSession, historyTasks == 0, let action = continuation else { return }
        // 开始安装后可能同步回调退出流程，先解除引用以防重入。
        continuation = nil
        waitingForIdle = false
        action()
    }
}
#endif
