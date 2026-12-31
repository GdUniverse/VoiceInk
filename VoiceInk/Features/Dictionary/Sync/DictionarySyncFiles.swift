// 同步目录的访问边界。书签定位用户选择的父目录，专用子目录中只替换本机的 JSON。
// 读取冲突副本并交给合并器，不改写其他设备文件或文件提供者保留的冲突版本。
import Foundation

/// 仅显示可操作的失败原因，不在错误文本中暴露词典、目录或系统内部错误。
enum DictionarySyncIssue: LocalizedError {
    case unavailable, notDownloaded, invalidFile, changed, localState, storage

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return String(localized: "The sync folder is unavailable. Check access or choose the folder again.")
        case .notDownloaded:
            return String(localized: "Dictionary files are still downloading. Wait for the folder to finish syncing.")
        case .invalidFile:
            return String(localized: "A dictionary file is incomplete or damaged. Check the sync folder before retrying.")
        case .changed:
            return String(localized: "The dictionary changed during sync. Refresh the preview or sync again.")
        case .localState:
            return String(localized: "The local sync record is unavailable. Disable sync and preview the folder again.")
        case .storage:
            return String(localized: "Could not save dictionary changes. Check available space and folder permissions.")
        }
    }
}

/// 书签和设备标识仅保存在本机。同一安装对每个选定目录使用独立身份。
struct DictionarySyncLocation: Codable, Sendable {
    let folder: URL
    let bookmark: Data
    let deviceID: UUID

    init(folder: URL, deviceID: UUID) throws {
        self.folder = folder.standardizedFileURL.resolvingSymlinksInPath()
        self.deviceID = deviceID
        guard self.folder.isFileURL,
              try self.folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        else { throw DictionarySyncIssue.unavailable }
        // LOCAL_BUILD 非沙盒，不申请需额外 entitlement 的应用级安全作用域。
        bookmark = try self.folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                                relativeTo: nil)
    }

    var directory: URL { folder.appendingPathComponent("VoiceInk Dictionary", isDirectory: true) }
    var filename: String { deviceID.uuidString + ".json" }

    /// 禁止静默挂载、在失效书签下新建目录或跟随用户未知的重定向。
    func withAccess<T>(_ action: () throws -> T) throws -> T {
        var stale = false
        let resolved: URL
        do {
            resolved = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                               relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            throw DictionarySyncIssue.unavailable
        }
        let scoped = resolved.startAccessingSecurityScopedResource()
        defer { if scoped { resolved.stopAccessingSecurityScopedResource() } }
        guard !stale, resolved.standardizedFileURL.resolvingSymlinksInPath().path == folder.path,
              FileManager.default.isReadableFile(atPath: folder.path),
              FileManager.default.isWritableFile(atPath: folder.path)
        else { throw DictionarySyncIssue.unavailable }
        return try action()
    }
}

/// 协调整个子目录。预览只读，确认或同步在写协调区内重新检查所有副本，避免读写间隔遗漏变化。
struct DictionarySyncFiles {
    let location: DictionarySyncLocation
    private let manager = FileManager.default

    /// 以文件名区分同一作者的多个提供者副本，有冲突版本时也保留各自内容。
    typealias Copies = [String: DictionaryReplica]

    func read(allowMissing: Bool) throws -> Copies {
        if try !directoryExists() {
            guard allowMissing else { throw DictionarySyncIssue.unavailable }
            return [:]
        }
        return try coordinate(writing: false) { try load(directory: $0) }
    }

    /// 仅首次确认允许创建专用子目录，父目录失联时绝不递归重建。
    func write(_ replica: DictionaryReplica, expecting copies: Copies, allowCreation: Bool) throws {
        if try !directoryExists() {
            guard allowCreation && copies.isEmpty else { throw DictionarySyncIssue.unavailable }
            try manager.createDirectory(at: location.directory, withIntermediateDirectories: false)
        }
        guard manager.isWritableFile(atPath: location.directory.path) else { throw DictionarySyncIssue.unavailable }
        try coordinate(writing: true) { directory in
            let latest = try load(directory: directory)
            guard latest == copies else { throw DictionarySyncIssue.changed }
            guard latest[location.filename] != replica else { return }
            try Task.checkCancellation()
            let target = directory.appendingPathComponent(location.filename)
            let data = try JSONEncoder().encode(replica)
            try data.write(to: target, options: .atomic)
        }
    }

    /// 只将真正不存在的子目录视为首次使用，拒绝符号链接和被占位的目录。
    private func directoryExists() throws -> Bool {
        do {
            let attributes = try manager.attributesOfItem(atPath: location.directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw DictionarySyncIssue.unavailable
            }
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        }
    }

    private func coordinate<T>(writing: Bool, action: (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?
        var result: Result<T, Error>?
        // 同步协调调用在返回前完成访问闭包，协调失败时不会进入访问闭包。
        if writing {
            coordinator.coordinate(writingItemAt: location.directory, options: .forMerging, error: &error) { url in
                result = Result { try action(url) }
            }
        } else {
            coordinator.coordinate(readingItemAt: location.directory, options: .withoutChanges, error: &error) { url in
                result = Result { try action(url) }
            }
        }
        guard error == nil, let result else { throw DictionarySyncIssue.unavailable }
        return try result.get()
    }

    private func load(directory: URL) throws -> Copies {
        guard directory.resolvingSymlinksInPath().path == location.directory.path else {
            throw DictionarySyncIssue.unavailable
        }
        let entries = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var copies: Copies = [:]
        for file in entries {
            let name = file.lastPathComponent
            if name == ".DS_Store" { continue }
            // iCloud 旧式占位文件的实际名称为 .<name>.icloud，新式由下载状态标识。
            if file.pathExtension.lowercased() == "icloud" {
                throw DictionarySyncIssue.notDownloaded
            }
            guard file.pathExtension.lowercased() == "json" else {
                throw DictionarySyncIssue.invalidFile
            }
            let copy = try decode(file)
            if name == location.filename, copy.deviceID != location.deviceID {
                throw DictionarySyncIssue.invalidFile
            }
            copies[name] = copy
            // iCloud 的未决版本可能没有出现在目录列表中，不能直接用当前版本覆盖。
            for (index, version) in (NSFileVersion.unresolvedConflictVersionsOfItem(at: file) ?? []).enumerated() {
                guard version.hasLocalContents else { throw DictionarySyncIssue.notDownloaded }
                copies["\(name)/\(index)"] = try decode(version.url)
            }
        }
        return copies
    }

    private func decode(_ file: URL) throws -> DictionaryReplica {
        let properties = try file.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey
        ])
        if let status = properties.ubiquitousItemDownloadingStatus, status != .current {
            try manager.startDownloadingUbiquitousItem(at: file)
            throw DictionarySyncIssue.notDownloaded
        }
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
            throw DictionarySyncIssue.invalidFile
        }
        let data = try Data(contentsOf: file)
        do {
            return try JSONDecoder().decode(DictionaryReplica.self, from: data)
        } catch {
            throw DictionarySyncIssue.invalidFile
        }
    }
}
