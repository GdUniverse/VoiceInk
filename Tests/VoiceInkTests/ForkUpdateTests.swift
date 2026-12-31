// 用独立配置和任务状态验证 fork 更新策略，不启动 Sparkle 或读取本机更新偏好。
#if FORK_BUILD && LOCAL_BUILD
import Foundation
import Testing
// 直接测试应用的签名配置检查、手动检查例外与安装延期逻辑。
@testable import VoiceInk

struct ForkUpdateTests {
    private var configuration: [String: Any] {
        [
            "SUFeedURL": "https://github.com/GdUniverse/VoiceInk/releases/latest/download/appcast.xml",
            "SUPublicEDKey": Data(repeating: 1, count: 32).base64EncodedString(),
            "SUVerifyUpdateBeforeExtraction": true,
            "SURequireSignedFeed": true,
            "SURequireFeedBundleIdentifier": true,
            "SUSignedFeedFailureExpirationInterval": 0,
            "SUAllowsKeyRotationBeforeExtraction": false,
            "SUAllowsPackageUpdates": false,
            "SUEnableInstallerLauncherService": false,
        ]
    }

    @Test func onlyAcceptsForkFeedWithRequiredSignaturePolicy() {
        #expect(ForkUpdatePolicy.accepts(configuration))
        for key in configuration.keys {
            var incomplete = configuration
            incomplete.removeValue(forKey: key)
            #expect(!ForkUpdatePolicy.accepts(incomplete), "Missing \(key)")
        }
        var changed = configuration
        changed["SUFeedURL"] = "https://beingpax.github.io/VoiceInk/appcast.xml"
        #expect(!ForkUpdatePolicy.accepts(changed))
        changed = configuration
        changed["SUPublicEDKey"] = "invalid"
        #expect(!ForkUpdatePolicy.accepts(changed))
        changed = configuration
        changed["SUSignedFeedFailureExpirationInterval"] = 3600
        #expect(!ForkUpdatePolicy.accepts(changed))
        changed = configuration
        changed["SUAllowsPackageUpdates"] = true
        #expect(!ForkUpdatePolicy.accepts(changed))
    }

    @Test func manualChecksRemainAvailableWhenBackgroundChecksAreOff() {
        #expect(ForkUpdatePolicy.allowsCheck(manual: true, automatic: false))
        #expect(!ForkUpdatePolicy.allowsCheck(manual: false, automatic: false))
        #expect(ForkUpdatePolicy.allowsCheck(manual: false, automatic: true))
    }

    @MainActor
    @Test func waitsForAllOverlappingTasksAndResumesOnlyOnce() {
        let gate = UpdateRelaunchGuard()
        var installs = 0
        gate.setActivity(recording: .recording, assistantBusy: false, processingQueue: false)
        #expect(gate.postponeIfBusy { installs += 1 })
        gate.beginHistoryTask()
        gate.beginHistoryTask()
        gate.setActivity(recording: .transcribing, assistantBusy: true, processingQueue: true)
        gate.setActivity(recording: .idle, assistantBusy: true, processingQueue: true)
        gate.endHistoryTask()
        gate.setActivity(recording: .idle, assistantBusy: false, processingQueue: false)
        #expect(installs == 0)
        gate.endHistoryTask()
        gate.setActivity(recording: .idle, assistantBusy: false, processingQueue: false)
        #expect(installs == 1)
        #expect(!gate.postponeIfBusy { installs += 1 })
        #expect(installs == 1)
    }

    @MainActor
    @Test func everyActiveStateBlocksInstallationAndCancellationDropsTheCallback() {
        let gate = UpdateRelaunchGuard()
        var installs = 0
        for state in [RecordingState.starting, .recording, .transcribing, .enhancing, .busy] {
            gate.setActivity(recording: state, assistantBusy: false, processingQueue: false)
            #expect(gate.postponeIfBusy { installs += 1 })
            gate.cancel()
            gate.setActivity(recording: .idle, assistantBusy: false, processingQueue: false)
        }
        #expect(installs == 0)
        gate.setActivity(recording: .idle, assistantBusy: true, processingQueue: false)
        #expect(gate.postponeIfBusy { installs += 1 })
        gate.setActivity(recording: .idle, assistantBusy: false, processingQueue: true)
        #expect(installs == 0)
        gate.setActivity(recording: .idle, assistantBusy: false, processingQueue: false)
        #expect(installs == 1)
    }

    @MainActor
    @Test func protectsLateWorkOnlyForUpdateRequestedTermination() {
        let gate = UpdateRelaunchGuard()
        var exits = 0
        gate.beginHistoryTask()
        #expect(!gate.postponeUpdateExit { exits += 1 })
        gate.willInstall()
        #expect(gate.postponeUpdateExit { exits += 1 })
        gate.endHistoryTask()
        #expect(exits == 1)
        gate.cancel()
        gate.beginHistoryTask()
        #expect(!gate.postponeUpdateExit { exits += 1 })
        gate.endHistoryTask()
        #expect(exits == 1)
    }
}
#endif
