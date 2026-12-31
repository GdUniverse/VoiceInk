// 由 Sparkle 管理偏好、调度和更新窗口。仅 fork 构建启用自有签名源，
// 等待录音和转录任务结束再允许安装器请求重启。
import Combine
import Foundation
import Sparkle
import SwiftUI
import os

@MainActor
final class UpdaterViewModel: NSObject, ObservableObject, SPUUpdaterDelegate {
    private enum DefaultsKey {
        static let legacyAutomaticChecks = "VoiceInkChecksForUpdatesOnLaunch"
        static let legacyInteractedVersions = "VoiceInkInteractedUpdateVersions"
        static let legacyAvailableUpdate = "VoiceInkAvailableUpdate"
    }

    private let defaults = UserDefaults.standard
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "updates")
    private var subscriptions = Set<AnyCancellable>()
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: false,
        updaterDelegate: self,
        userDriverDelegate: nil
    )

    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = false

    #if FORK_BUILD && LOCAL_BUILD
    @Published private(set) var automaticallyDownloadsUpdates = false
    @Published private(set) var waitingForIdle = false
    #endif

    /// 普通本地构建不连接上游更新源。fork 的构建配置不完整时也禁止更新。
    nonisolated static let isSupported: Bool = {
        #if FORK_BUILD && LOCAL_BUILD
            return ForkUpdatePolicy.accepts(Bundle.main.infoDictionary ?? [:])
        #elseif LOCAL_BUILD
            return false
        #else
            return true
        #endif
    }()

    override init() {
        super.init()

        guard Self.isSupported else {
            // The updater is never created, so neither scheduled nor manual checks can run.
            #if FORK_BUILD && LOCAL_BUILD
            logger.error("Updater disabled reason=invalid-fork-configuration")
            #else
            logger.notice("Updater disabled reason=local-build")
            #endif
            return
        }

        let updater = updaterController.updater

        // The Dashboard-only implementation kept its own preference and forced
        // Sparkle's preference off. Migrate the user's actual choice before
        // starting Sparkle, then let Sparkle own the preference and schedule.
        if let legacyPreference = defaults.object(forKey: DefaultsKey.legacyAutomaticChecks) as? Bool {
            updater.automaticallyChecksForUpdates = legacyPreference
            defaults.removeObject(forKey: DefaultsKey.legacyAutomaticChecks)
        }
        // Remove state left by the previous custom update reminders.
        defaults.removeObject(forKey: DefaultsKey.legacyInteractedVersions)
        defaults.removeObject(forKey: DefaultsKey.legacyAvailableUpdate)

        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates

        updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .sink { [weak self] enabled in
                guard let self else { return }
                self.automaticallyChecksForUpdates = enabled
                self.logger.notice("Automatic update checks enabled=\(enabled, privacy: .public)")
            }
            .store(in: &subscriptions)

        #if FORK_BUILD && LOCAL_BUILD
        // 仅观察 Sparkle 的实际值；关闭检查时保留下载偏好，重新开启后由框架恢复。
        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .assign(to: &$automaticallyDownloadsUpdates)
        UpdateRelaunchGuard.shared.$waitingForIdle.assign(to: &$waitingForIdle)
        #endif
        updaterController.startUpdater()
    }

    func setAutomaticallyChecksForUpdates(_ value: Bool) {
        guard Self.isSupported, automaticallyChecksForUpdates != value else { return }
        updaterController.updater.automaticallyChecksForUpdates = value
    }

    #if FORK_BUILD && LOCAL_BUILD
    func setAutomaticallyDownloadsUpdates(_ value: Bool) {
        guard Self.isSupported, automaticallyChecksForUpdates, automaticallyDownloadsUpdates != value else { return }
        updaterController.updater.automaticallyDownloadsUpdates = value
    }

    /// 委托的优先级高于旧版本保存在 UserDefaults 中的 SUFeedURL。
    func feedURLString(for updater: SPUUpdater) -> String? {
        ForkUpdatePolicy.feedURL
    }

    /// 观察已有状态而非定时检查。录音、助手回复及文件队列均在主线程更新。
    func observeWork(engine: VoiceInkEngine) {
        guard Self.isSupported else { return }
        Publishers.CombineLatest3(
            engine.$recordingState,
            engine.assistantSession.$phase,
            AudioTranscriptionManager.shared.$isProcessingQueue
        )
        .sink { state, phase, processing in
            UpdateRelaunchGuard.shared.setActivity(
                recording: state,
                assistantBusy: phase == .responding || phase == .sendingFollowUp,
                processingQueue: processing
            )
        }
        .store(in: &subscriptions)
    }

    /// 仅推迟用户请求的安装。后台已下载的更新仍由 Sparkle 在应用正常退出时安装。
    func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        UpdateRelaunchGuard.shared.postponeIfBusy(installHandler)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        UpdateRelaunchGuard.shared.willInstall()
    }
    #endif

    func checkForUpdates() {
        guard canCheckForUpdates else { return }

        // This action also brings an existing update/progress window into focus.
        // Manual checks remain available when automatic checks are off.
        logger.notice("Update check requested source=manual")
        updaterController.checkForUpdates(nil)
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        // Protect every non-manual entry point, including a scheduled check
        // queued just before the user disabled automatic checks.
        #if FORK_BUILD && LOCAL_BUILD
        let allowed = ForkUpdatePolicy.allowsCheck(manual: updateCheck == .updates, automatic: updater.automaticallyChecksForUpdates)
        #else
        let allowed = updateCheck == .updates || updater.automaticallyChecksForUpdates
        #endif
        guard allowed else {
            logger.notice("Update check blocked reason=automatic-checks-disabled")
            throw NSError(
                domain: "com.prakashjoshipax.voiceink.updates",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Automatic update checks are disabled."]
            )
        }
        logger.notice("Update check started kind=\(updateCheck.rawValue, privacy: .public)")
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        logger.notice("Update found build=\(item.versionString, privacy: .public) version=\(item.displayVersionString, privacy: .public)")
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        logger.notice("Update check result=no-update")
    }

    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        logger.notice("Update choice=\(choice.rawValue, privacy: .public) build=\(updateItem.versionString, privacy: .public)")
    }

    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        logger.notice("Update check scheduled delaySeconds=\(Int(delay), privacy: .public)")
    }

    func updaterWillNotScheduleUpdateCheck(_ updater: SPUUpdater) {
        logger.notice("Update scheduler inactive automaticChecks=\(self.automaticallyChecksForUpdates, privacy: .public)")
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: Error?
    ) {
        #if FORK_BUILD && LOCAL_BUILD
        // 结束或取消的更新不能在下次空闲时复用已经失效的安装回调。
        UpdateRelaunchGuard.shared.cancel()
        #endif
        if let error {
            let error = error as NSError
            logger.notice("Update cycle finished kind=\(updateCheck.rawValue, privacy: .public) errorDomain=\(error.domain, privacy: .public) errorCode=\(error.code, privacy: .public)")
        } else {
            logger.notice("Update cycle finished kind=\(updateCheck.rawValue, privacy: .public) result=completed")
        }
    }
}

struct CheckForUpdatesView: View {
    @ObservedObject var updaterViewModel: UpdaterViewModel

    var body: some View {
        Button("Check for Updates…", action: updaterViewModel.checkForUpdates)
            .disabled(!updaterViewModel.canCheckForUpdates)
    }
}
