// 在隔离目录和独立 SwiftData 容器模拟两台设备，验证文件协议、停用及重启行为。
import Foundation
import SwiftData
import Testing
// 访问应用内词典同步服务和持久化模型，覆盖实际合并流程。
@testable import VoiceInk

@MainActor
struct DictionarySyncTests {
    /// 测试使用临时真实文件，避免接触应用目录、偏好和用户的同步文件。
    private final class Device {
        let id = UUID().uuidString
        let defaults: UserDefaults
        let container: ModelContainer
        let state: URL

        init(_ root: URL) throws {
            defaults = try #require(UserDefaults(suiteName: id))
            state = root.appendingPathComponent(id)
            let configuration = ModelConfiguration(url: root.appendingPathComponent(id + ".store"), cloudKitDatabase: .none)
            container = try ModelContainer(for: VocabularyWord.self, WordReplacement.self, configurations: configuration)
        }

        @MainActor func session() -> DictionarySyncService {
            let service = DictionarySyncService(stateDirectory: state, defaults: defaults)
            service.start(container: container)
            return service
        }

        func words() throws -> [String] {
            try ModelContext(container).fetch(FetchDescriptor<VocabularyWord>()).map(\.word).sorted()
        }

        func add(_ word: String) throws {
            let context = ModelContext(container)
            context.insert(VocabularyWord(word: word))
            try context.save()
        }

        deinit { defaults.removePersistentDomain(forName: id) }
    }

    /// 每例创建独立共享目录，结束时只删除本例创建的路径。
    private func isolated(_ operation: (URL, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Cloud")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await operation(root, folder)
    }

    @Test func previewAndTwoWaySync() async throws {
        try await isolated { root, folder in
            let a = try Device(root)
            let b = try Device(root)
            try a.add("Alpha")
            try b.add("Beta")
            let left = a.session()
            let right = b.session()
            defer { left.disable(); right.disable() }
            #expect(!left.isEnabled)
            await left.preview(folder: folder)
            #expect(left.preview?.local == 1)
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("VoiceInk Dictionary").path))
            await left.confirm()
            #expect(left.isEnabled)
            await right.preview(folder: folder)
            #expect(right.preview?.remote == 1)
            #expect(right.preview?.added == 1)
            #expect(try b.words() == ["Beta"])
            await right.confirm()
            await left.syncNow()
            #expect(left.errorMessage == nil)
            #expect(try a.words() == ["Alpha", "Beta"])
            let context = ModelContext(b.container)
            let entry = try #require(context.fetch(FetchDescriptor<VocabularyWord>()).first { $0.word == "Alpha" })
            context.delete(entry)
            try context.save()
            await right.syncNow()
            await left.syncNow()
            #expect(try a.words() == ["Beta"])
        }
    }

    @Test func disabledDirectoryDoesNotReceiveDeletes() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            try device.add("Preserved")
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            service.disable()
            let context = ModelContext(device.container)
            for word in try context.fetch(FetchDescriptor<VocabularyWord>()) { context.delete(word) }
            try context.save()
            await service.syncNow()
            #expect(try device.words().isEmpty)
            await service.preview(folder: folder)
            #expect(service.preview?.added == 1)
            await service.confirm()
            #expect(try device.words() == ["Preserved"])
        }
    }

    @Test func malformedReplicaBlocksPublication() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            let directory = folder.appendingPathComponent("VoiceInk Dictionary")
            let ownFile = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "json" })
            let before = try Data(contentsOf: ownFile)
            try Data("{".utf8).write(to: directory.appendingPathComponent("other (conflict).json"))
            try device.add("Local")
            await service.syncNow()
            #expect(service.errorMessage != nil)
            #expect(try device.words() == ["Local"])
            #expect(try Data(contentsOf: ownFile) == before)
        }
    }

    @Test func stalePreviewAndInMemoryFallbackCannotStartSync() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let service = DictionarySyncService(stateDirectory: device.state, defaults: device.defaults)
            let memory = ModelConfiguration(isStoredInMemoryOnly: true)
            service.start(container: try ModelContainer(for: VocabularyWord.self, WordReplacement.self, configurations: memory))
            #expect(!service.isAvailable)
            service.start(container: device.container)
            await service.preview(folder: folder)
            try device.add("New")
            await service.confirm()
            #expect(service.errorMessage != nil)
            #expect(!service.isEnabled)
            #expect(try device.words() == ["New"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
    }

    @Test func restartFinishesInterruptedImportAndPreservesLocalEdits() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            try device.add("Original")
            do {
                let first = device.session()
                await first.preview(folder: folder)
                await first.confirm()
                #expect(first.isEnabled)
            }
            let path = try #require(FileManager.default.contentsOfDirectory(at: device.state, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "json" })
            let previous = try JSONDecoder().decode(DictionarySyncRecord.self, from: Data(contentsOf: path))
            let content = try DictionaryMerge.content(of: previous.replica)
            let remote = DictionarySyncContent(vocabulary: [.init(word: "Other", dateAdded: Date())], replacements: [])
            let addition = try DictionaryMerge.merge(local: remote, baseline: nil, remote: [], deviceID: UUID())
            let result = try DictionaryMerge.merge(local: content, baseline: previous.replica,
                                                   remote: [addition.replica], deviceID: previous.replica.deviceID)
            // 模拟写入待完成记录后立即退出，数据库保持旧内容。
            let pending = DictionarySyncRecord(replica: result.replica, pendingBefore: content)
            try JSONEncoder().encode(pending).write(to: path, options: .atomic)
            let resumed = device.session()
            defer { resumed.disable() }
            #expect(resumed.isEnabled)
            await resumed.syncNow()
            #expect(try device.words() == ["Original", "Other"])
            #expect(try JSONDecoder().decode(DictionarySyncRecord.self, from: Data(contentsOf: path)).pendingBefore == nil)
            try JSONEncoder().encode(pending).write(to: path, options: .atomic)
            try device.add("Later")
            await resumed.syncNow()
            #expect(try device.words() == ["Later", "Original", "Other"])
        }
    }

    @Test func conflictCopyCanBeResolvedWithoutEditingTheOtherFile() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let context = device.container.mainContext
            let rule = WordReplacement(originalText: "a", replacementText: "X")
            context.insert(rule)
            try context.save()
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            let directory = folder.appendingPathComponent("VoiceInk Dictionary")
            let file = directory.appendingPathComponent("remote (conflict copy).json")
            let remote = DictionarySyncContent(vocabulary: [], replacements: [
                .init(id: UUID(), originalText: "A", replacementText: "Y", dateAdded: Date(), isEnabled: true)
            ])
            let copy = try DictionaryMerge.merge(local: remote, baseline: nil, remote: [], deviceID: UUID())
            let bytes = try JSONEncoder().encode(copy.replica)
            try bytes.write(to: file)
            await service.syncNow()
            let conflict = try #require(service.conflicts.first)
            let choice = try #require(conflict.candidates.first { $0.destination == "Y" })
            await service.resolve(conflict, choosing: choice)
            #expect(service.conflicts.isEmpty)
            #expect(try Data(contentsOf: file) == bytes)
            #expect(try context.fetch(FetchDescriptor<WordReplacement>()).map(\.replacementText) == ["Y"])
            #expect(try ModelContext(device.container).fetch(FetchDescriptor<WordReplacement>()).map(\.replacementText) == ["Y"])
        }
    }

    @Test func missingFolderAndPlaceholderNeverPublish() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            let directory = folder.appendingPathComponent("VoiceInk Dictionary")
            let placeholder = directory.appendingPathComponent(".queued.json.icloud")
            try Data().write(to: placeholder)
            try device.add("Local")
            await service.syncNow()
            #expect(service.errorMessage == DictionarySyncIssue.notDownloaded.localizedDescription)
            try FileManager.default.moveItem(at: directory, to: root.appendingPathComponent("Moved"))
            await service.syncNow()
            #expect(service.errorMessage != nil)
            #expect(!FileManager.default.fileExists(atPath: directory.path))
            #expect(try device.words() == ["Local"])
        }
    }

    @Test func savesAutomaticallyPublishAndUnchangedSyncKeepsFile() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            let directory = folder.appendingPathComponent("VoiceInk Dictionary")
            let file = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "json" })
            let original = try Data(contentsOf: file)
            try device.add("Automatic")
            // didSave 异步合并，等到实际文件改变或超时，避免依赖固定运行速度。
            let deadline = ContinuousClock.now + .seconds(8)
            while try Data(contentsOf: file) == original && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(try Data(contentsOf: file) != original)
            let updated = try file.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            await service.syncNow()
            let repeated = try file.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            #expect(updated?.isEqual(repeated) == true)
        }
    }

    @Test func unchangedRowsKeepIdentityAndRemoteChangesReachOpenContext() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let context = device.container.mainContext
            let word = VocabularyWord(word: "Stable")
            let rule = WordReplacement(originalText: "from", replacementText: "old")
            context.insert(word)
            context.insert(rule)
            try context.save()
            let wordID = word.persistentModelID
            let ruleID = rule.persistentModelID
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            let directory = folder.appendingPathComponent("VoiceInk Dictionary")
            let file = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "json" })
            let first = try JSONDecoder().decode(DictionaryReplica.self, from: Data(contentsOf: file))
            let content = DictionarySyncContent(vocabulary: [.init(word: word.word, dateAdded: word.dateAdded)],
                replacements: [.init(id: rule.id, originalText: "from", replacementText: "new",
                                     dateAdded: rule.dateAdded, isEnabled: true)])
            let changed = try DictionaryMerge.merge(local: content, baseline: first, remote: [], deviceID: first.deviceID)
            try JSONEncoder().encode(changed.replica).write(to: file, options: .atomic)
            await service.syncNow()
            #expect(service.errorMessage == nil)
            let reloaded = try #require(context.fetch(FetchDescriptor<WordReplacement>()).first)
            #expect(reloaded.replacementText == "new")
            #expect(reloaded.persistentModelID == ruleID)
            #expect(try context.fetch(FetchDescriptor<VocabularyWord>()).first?.persistentModelID == wordID)
        }
    }

    @Test func folderSwitchKeepsIndependentDeviceAndDeletionHistory() async throws {
        try await isolated { root, folder in
            let directory = folder.appendingPathComponent("VoiceInk Dictionary")
            let other = root.appendingPathComponent("Second")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            let device = try Device(root)
            try device.add("First")
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            let firstFiles = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            await service.preview(folder: other)
            await service.confirm()
            let otherFiles = try FileManager.default.contentsOfDirectory(atPath: other.appendingPathComponent("VoiceInk Dictionary").path)
            #expect(firstFiles != otherFiles)
            let context = ModelContext(device.container)
            for word in try context.fetch(FetchDescriptor<VocabularyWord>()) { context.delete(word) }
            try context.save()
            await service.syncNow()
            await service.preview(folder: folder)
            #expect(service.preview?.added == 1)
            await service.confirm()
            #expect(try device.words() == ["First"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == firstFiles)
        }
    }

    @Test func presenterReceivesExternalWriteAndIgnoresChangesAfterDisable() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let service = device.session()
            await service.preview(folder: folder)
            await service.confirm()
            let location = try DictionarySyncLocation(folder: folder, deviceID: UUID())
            let copied = DictionarySyncContent(vocabulary: [.init(word: "Remote", dateAdded: Date())], replacements: [])
            let replica = try DictionaryMerge.merge(local: copied, baseline: nil, remote: [], deviceID: location.deviceID)
            // 从另一设备协调写入，不触发本机 SwiftData 保存或手动同步。
            try await Task.detached {
                let files = DictionarySyncFiles(location: location)
                let previous = try files.read(allowMissing: false)
                try files.write(replica.replica, expecting: previous, allowCreation: false)
            }.value
            let deadline = ContinuousClock.now + .seconds(8)
            while try device.words().isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(try device.words() == ["Remote"])
            service.disable()
            try device.add("Offline")
            #expect(!service.isEnabled)
            #expect(try device.words() == ["Offline", "Remote"])
        }
    }

    @Test func incompleteTransferAndUnrecognizedVersionBlockWrites() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            let directory = folder.appendingPathComponent("VoiceInk Dictionary")
            let current = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "json" })
            let initial = try Data(contentsOf: current)
            try device.add("Pending")
            let temporary = directory.appendingPathComponent("incoming.json.partial")
            try initial.write(to: temporary)
            await service.syncNow()
            #expect(service.errorMessage != nil)
            #expect(try Data(contentsOf: current) == initial)
            try FileManager.default.removeItem(at: temporary)
            var raw = try #require(JSONSerialization.jsonObject(with: initial) as? [String: Any])
            raw["formatVersion"] = 42
            let future = directory.appendingPathComponent("newer.json")
            try JSONSerialization.data(withJSONObject: raw).write(to: future)
            await service.syncNow()
            #expect(service.errorMessage != nil)
            #expect(try Data(contentsOf: current) == initial)
        }
    }

    @Test func previewDistinguishesEmptyFolderFromPreservedLocalBaseline() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            try device.add("Before")
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            service.disable()
            let shared = folder.appendingPathComponent("VoiceInk Dictionary")
            try FileManager.default.moveItem(at: shared, to: root.appendingPathComponent("Archived"))
            await service.preview(folder: folder)
            #expect(service.preview?.remote == 0)
            #expect(service.preview?.duplicates == 0)
            service.cancelPreview()
            #expect(!service.isEnabled)
            #expect(!FileManager.default.fileExists(atPath: shared.path))
        }
    }

    @Test func failedPublicationRetainsImportedDataAndReplaysSubsequentDeletion() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            let directory = folder.appendingPathComponent("VoiceInk Dictionary")
            let remote = DictionarySyncContent(vocabulary: [.init(word: "Imported", dateAdded: Date())], replacements: [])
            let peer = try DictionaryMerge.merge(local: remote, baseline: nil, remote: [], deviceID: UUID())
            try JSONEncoder().encode(peer.replica).write(to: directory.appendingPathComponent("peer.json"))
            // 允许读取其他设备的内容，但阻止本机发布。解除限制后须识别用户真实删除。
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
            await service.syncNow()
            #expect(service.errorMessage != nil)
            #expect(try device.words() == ["Imported"])
            let context = ModelContext(device.container)
            for word in try context.fetch(FetchDescriptor<VocabularyWord>()) { context.delete(word) }
            try context.save()
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            await service.syncNow()
            #expect(service.errorMessage == nil)
            #expect(try device.words().isEmpty)
            let reader = try Device(root).session()
            await reader.preview(folder: folder)
            #expect(reader.preview?.remote == 0)
        }
    }

    @Test func rejoiningUnchangedFolderDoesNotRewriteBaseline() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let service = device.session()
            defer { service.disable() }
            await service.preview(folder: folder)
            await service.confirm()
            let record = try #require(FileManager.default.contentsOfDirectory(at: device.state, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "json" })
            let prior = try record.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            service.disable()
            await service.preview(folder: folder)
            await service.confirm()
            #expect(service.isEnabled)
            let after = try record.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            #expect(prior?.isEqual(after) == true)
        }
    }

    /// 按正式应用的三库拆分方式，在临时目录实际打开持久容器。禁止连接 CloudKit。
    private func openStores(_ root: URL) throws -> ModelContainer {
        let schema = Schema([Transcription.self, VocabularyWord.self, WordReplacement.self,
                             SessionMetric.self, RecordingOutcome.self])
        let history = ModelConfiguration("default", schema: Schema([Transcription.self]),
                                         url: root.appendingPathComponent("default.store"), cloudKitDatabase: .none)
        let dictionary = ModelConfiguration("dictionary", schema: Schema([VocabularyWord.self, WordReplacement.self]),
                                            url: root.appendingPathComponent("dictionary.store"), cloudKitDatabase: .none)
        let stats = ModelConfiguration("stats", schema: Schema([SessionMetric.self, RecordingOutcome.self]),
                                       url: root.appendingPathComponent("stats.store"), cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: history, dictionary, stats)
    }

    @Test func reopenedPersistentStoresKeepSelectionAndExcludeOtherData() async throws {
        try await isolated { root, folder in
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let state = root.appendingPathComponent("Local")
            let marker = "Synthetic-private-transcript"
            let peer = try Device(root)
            try peer.add("Imported")
            let sender = peer.session()
            await sender.preview(folder: folder)
            await sender.confirm()
            sender.disable()

            // 第一轮从有内容的三库启动，合并另一设备的行，然后释放本轮容器和服务。
            do {
                let initial = try openStores(root)
                let context = initial.mainContext
                let transcript = Transcription(text: marker, duration: 2)
                context.insert(transcript)
                context.insert(RecordingOutcome(transcriptionId: transcript.id, timestamp: Date(), status: .failed))
                context.insert(VocabularyWord(word: "Local"))
                context.insert(WordReplacement(originalText: "short", replacementText: "Long"))
                try context.save()
                let first = DictionarySyncService(stateDirectory: state, defaults: defaults)
                first.start(container: initial)
                await first.preview(folder: folder)
                await first.confirm()
                #expect(first.isEnabled)
            }

            // 第二轮重新构造容器与偏好实例，检查词典、书签以及未参与同步的转录和统计。
            let reopened = try openStores(root)
            let saved = try #require(UserDefaults(suiteName: suite))
            let second = DictionarySyncService(stateDirectory: state, defaults: saved)
            defer { second.disable() }
            second.start(container: reopened)
            #expect(second.isEnabled)
            #expect(second.folder?.path == folder.resolvingSymlinksInPath().path)
            await second.syncNow()
            #expect(second.errorMessage == nil)
            let context = reopened.mainContext
            #expect(try context.fetch(FetchDescriptor<VocabularyWord>()).map(\.word).sorted() == ["Imported", "Local"])
            #expect(try context.fetch(FetchDescriptor<WordReplacement>()).map(\.replacementText) == ["Long"])
            let transcript = try #require(context.fetch(FetchDescriptor<Transcription>()).first)
            #expect(transcript.text == marker)
            #expect(try context.fetch(FetchDescriptor<RecordingOutcome>()).map(\.transcriptionId) == [transcript.id])
            let directory = folder.appendingPathComponent("VoiceInk Dictionary")
            for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                let json = try String(contentsOf: file, encoding: .utf8)
                #expect(!json.contains(marker))
                #expect(!json.contains(transcript.id.uuidString))
            }
        }
    }

    @Test func cancelledSwitchKeepsOldFolderAndConfirmedFailedUploadUsesNewFolder() async throws {
        try await isolated { root, folder in
            let device = try Device(root)
            let other = root.appendingPathComponent("Second")
            let directory = other.appendingPathComponent("VoiceInk Dictionary")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let remote = DictionarySyncContent(vocabulary: [.init(word: "NewFolderOnly", dateAdded: Date())], replacements: [])
            let peer = try DictionaryMerge.merge(local: remote, baseline: nil, remote: [], deviceID: UUID())
            try JSONEncoder().encode(peer.replica).write(to: directory.appendingPathComponent("peer.json"))

            do {
                let service = device.session()
                await service.preview(folder: folder)
                await service.confirm()
                await service.preview(folder: other)
                service.cancelPreview()
                await service.preview(folder: other)
                let unfinished = directory.appendingPathComponent("new.json.partial")
                try Data().write(to: unfinished)
                await service.confirm()
                #expect(service.errorMessage != nil)
                try FileManager.default.removeItem(at: unfinished)
            }
            let prior = folder.appendingPathComponent("VoiceInk Dictionary")
            let original = try #require(FileManager.default.contentsOfDirectory(at: prior, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "json" })
            let bytes = try Data(contentsOf: original)
            do {
                let switching = device.session()
                #expect(switching.folder?.path == folder.resolvingSymlinksInPath().path)
                await switching.preview(folder: other)
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
                defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
                await switching.confirm()
                #expect(switching.errorMessage != nil)
                #expect(switching.lastSuccess == nil)
                #expect(try device.words() == ["NewFolderOnly"])
            }
            let restored = device.session()
            defer { restored.disable() }
            #expect(restored.folder?.path == other.resolvingSymlinksInPath().path)
            await restored.syncNow()
            #expect(restored.errorMessage == nil)
            #expect(restored.lastSuccess != nil)
            #expect(try Data(contentsOf: original) == bytes)
        }
    }
}
