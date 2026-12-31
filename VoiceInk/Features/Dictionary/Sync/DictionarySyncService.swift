// 词典文件同步入口。持久化容器准备好后由应用调用 start，设置界面只操作此对象。
// 默认停用，确认预览后才记住目录。主线程负责可观察状态与事件调度，后台负责文件和数据库。
import AppKit
import Combine
import Foundation
import SwiftData

@MainActor
final class DictionarySyncService: ObservableObject {
    static let shared = DictionarySyncService(
        stateDirectory: AppDirectories.data.appendingPathComponent("Dictionary Sync", isDirectory: true),
        defaults: .standard
    )

    @Published private(set) var isAvailable = false
    @Published private(set) var isEnabled = false
    @Published private(set) var isBusy = false
    @Published private(set) var folder: URL?
    @Published private(set) var preview: DictionarySyncPreview?
    @Published private(set) var conflicts: [DictionarySyncConflict] = []
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var errorMessage: String?

    private enum Key {
        static let selection = "VoiceInkDictionarySyncLocation"
        static let devices = "VoiceInkDictionarySyncDirectoryIDs"
        static let success = "VoiceInkDictionarySyncLastSuccess"
    }

    private let stateDirectory: URL
    private let defaults: UserDefaults
    private weak var container: ModelContainer?
    private var worker: DictionarySyncWorker?
    private var selection: DictionarySyncLocation?
    private var presenter: DictionaryFolderPresenter?
    private var observers = Set<AnyCancellable>()
    private var debounce: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var needsRefresh = false

    init(stateDirectory: URL, defaults: UserDefaults) {
        self.stateDirectory = stateDirectory
        self.defaults = defaults
    }

    deinit {
        operation?.cancel()
        debounce?.cancel()
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
    }

    /// 在启动时的词典清理完成后调用一次。空的内存回退库不能参与合并，否则可能传播错误删除。
    func start(container: ModelContainer) {
        guard worker == nil, !container.configurations.contains(where: \.isStoredInMemoryOnly) else { return }
        worker = DictionarySyncWorker(container: container, stateDirectory: stateDirectory)
        isAvailable = true
        self.container = container
        guard let data = defaults.data(forKey: Key.selection) else { return }
        do {
            let location = try JSONDecoder().decode(DictionarySyncLocation.self, from: data)
            activate(location)
            lastSuccess = defaults.object(forKey: Key.success) as? Date
            schedule()
        } catch {
            errorMessage = DictionarySyncIssue.localState.localizedDescription
        }
    }

    /// 选择目录后仍保留原有配置，取消或预览失败不会切换目录。
    func preview(folder: URL) async {
        await perform { worker in
            self.preview = nil
            let devices = self.defaults.dictionary(forKey: Key.devices) as? [String: String] ?? [:]
            let deviceID = devices[folder.standardizedFileURL.path].flatMap(UUID.init(uuidString:)) ?? UUID()
            let summary = try await worker.preview(folder: folder, deviceID: deviceID)
            try Task.checkCancellation()
            self.preview = summary
        }
    }

    func cancelPreview() {
        preview = nil
        if isEnabled { schedule() }
    }

    func confirm() async {
        guard let preview else { return }
        await perform { worker in
            defer { self.preview = nil }
            // 切换时，若进程在新词典入库与保存新目录之间退出，不能让下次启动把新内容发往旧目录。
            // 暂停旧目录的自动恢复；确认校验或入库失败时继续沿用原选择。主动停用时不恢复。
            let switching = self.isEnabled && self.selection?.deviceID != preview.location.deviceID
            let previous = switching ? self.defaults.data(forKey: Key.selection) : nil
            if previous != nil { self.defaults.removeObject(forKey: Key.selection) }
            let publicationFailure: Error?
            do {
                try await worker.confirm(preview)
                publicationFailure = nil
            } catch let failure as DictionaryPublicationError {
                // 用户已确认且词典已落库。即使补传待办，也必须切换到新目录，避免写回旧目录。
                publicationFailure = failure.cause
            } catch {
                if let previous, !Task.isCancelled { self.defaults.set(previous, forKey: Key.selection) }
                throw error
            }
            try Task.checkCancellation()
            let location = preview.location
            var devices = self.defaults.dictionary(forKey: Key.devices) as? [String: String] ?? [:]
            devices[location.folder.path] = location.deviceID.uuidString
            self.defaults.set(devices, forKey: Key.devices)
            self.defaults.set(try JSONEncoder().encode(location), forKey: Key.selection)
            self.activate(location)
            if let publicationFailure {
                self.conflicts = preview.result.conflicts
                self.lastSuccess = nil
                self.defaults.removeObject(forKey: Key.success)
                throw publicationFailure
            }
            self.succeeded(preview.result.conflicts)
        }
    }

    /// 停止监听和排队中的任务，保留各目录基线与共享文件，供将来显式重新加入。
    func disable() {
        operation?.cancel()
        debounce?.cancel()
        needsRefresh = false
        observers.removeAll()
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        presenter = nil
        selection = nil
        folder = nil
        isEnabled = false
        preview = nil
        errorMessage = nil
        lastSuccess = nil
        conflicts = []
        defaults.removeObject(forKey: Key.selection)
        defaults.removeObject(forKey: Key.success)
    }

    func syncNow() async {
        await synchronize(resolving: nil, choosing: nil)
    }

    /// nil 表示确认删除，此处只提交选择，后台会重新读取所有版本并拒绝已过期的选择。
    func resolve(_ conflict: DictionarySyncConflict, choosing candidate: DictionarySyncCandidate?) async {
        await synchronize(resolving: conflict, choosing: candidate)
    }

    private func synchronize(resolving conflict: DictionarySyncConflict?, choosing candidate: DictionarySyncCandidate?) async {
        guard let selection, preview == nil else { return }
        await perform { worker in
            let conflicts = try await worker.sync(selection, resolving: conflict, choosing: candidate)
            try Task.checkCancellation()
            self.succeeded(conflicts)
        }
    }

    private func activate(_ location: DictionarySyncLocation) {
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        selection = location
        folder = location.folder
        isEnabled = true
        if observers.isEmpty, let container { observeChanges(container: container) }
        let watcher = DictionaryFolderPresenter(directory: location.directory) { [weak self] in
            Task { @MainActor in self?.schedule() }
        }
        presenter = watcher
        NSFileCoordinator.addFilePresenter(watcher)
    }

    private func succeeded(_ updatedConflicts: [DictionarySyncConflict]) {
        conflicts = updatedConflicts
        lastSuccess = Date()
        defaults.set(lastSuccess, forKey: Key.success)
        errorMessage = nil
    }

    /// 保证同一时间只有一个界面操作；其间收到的目录和数据库事件合并为一次后续检查。
    private func perform(_ body: @escaping @MainActor (DictionarySyncWorker) async throws -> Void) async {
        guard let worker, !isBusy else { return }
        isBusy = true
        errorMessage = nil
        let task = Task {
            do {
                try await body(worker)
            } catch {
                guard !Task.isCancelled else { return }
                let cause = (error as? DictionaryPublicationError)?.cause ?? error
                if cause is DictionarySyncIssue || cause is DictionaryMergeError {
                    self.errorMessage = cause.localizedDescription
                } else {
                    self.errorMessage = DictionarySyncIssue.storage.localizedDescription
                }
            }
        }
        operation = task
        await task.value
        operation = nil
        isBusy = false
        if needsRefresh {
            needsRefresh = false
            if errorMessage == nil { schedule() }
        }
    }

    /// 短时成批保存与文件提供者回调合并处理，五分钟的补扫覆盖未产生通知的云盘变化。
    private func schedule() {
        guard isEnabled, preview == nil else { return }
        if isBusy {
            needsRefresh = true
            return
        }
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            await self?.syncNow()
        }
    }

    private func observeChanges(container: ModelContainer) {
        let saves = NotificationCenter.default.publisher(for: ModelContext.didSave)
            .filter { notification in
                guard let context = notification.object as? ModelContext, context.container === container else {
                    return false
                }
                let keys: [ModelContext.NotificationKey] = [.insertedIdentifiers, .updatedIdentifiers, .deletedIdentifiers]
                let changes = keys.compactMap { notification.userInfo?[$0.rawValue] as? [PersistentIdentifier] }
                // 较早系统若未提供标识列表，仍检查本库；没有词典差异时不会写回或再次保存。
                return changes.isEmpty || changes.joined().contains {
                    $0.entityName == "VocabularyWord" || $0.entityName == "WordReplacement"
                }
            }
            .map { _ in () }
        let active = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).map { _ in () }
        let wake = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).map { _ in () }
        let timer = Timer.publish(every: 300, on: .main, in: .common).autoconnect().map { _ in () }
        Publishers.Merge4(saves, active, wake, timer)
            .sink { [weak self] in
                Task { @MainActor in self?.schedule() }
            }
            .store(in: &observers)
    }
}

/// 文件回调只排队，不在协调器的回调队列内访问文件，避免读写互相等待。
private final class DictionaryFolderPresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let changed: @Sendable () -> Void

    init(directory: URL, changed: @escaping @Sendable () -> Void) {
        self.presentedItemURL = directory
        self.changed = changed
        super.init()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    func presentedItemDidChange() { changed() }
    func presentedSubitemDidAppear(at url: URL) { changed() }
    func presentedSubitemDidChange(at url: URL) { changed() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { changed() }
    func presentedItemDidMove(to newURL: URL) { changed() }

    func accommodatePresentedItemDeletion(completionHandler: @escaping (Error?) -> Void) {
        completionHandler(nil)
        changed()
    }
}
