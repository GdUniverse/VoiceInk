// 同步事务在串行后台执行器内完成。预览不创建目录、不写数据库；用户确认时重新核对输入。
// 本机记录只含这个目录的设备副本以及中断时识别旧数据库所需的临时快照。
import Foundation
import SwiftData

/// 按词汇与替换规则计数。保留两端的输入用于确认时检查过期预览，避免只比较数量。
struct DictionarySyncPreview: Sendable {
    let folder: URL
    let local: Int
    let remote: Int
    let added: Int
    let duplicates: Int
    let conflicts: Int

    let location: DictionarySyncLocation
    fileprivate let before: DictionarySyncContent
    fileprivate let copies: DictionarySyncFiles.Copies
    let result: DictionaryMergeResult
}

/// pendingBefore 用于识别落库前的中断。确认本地保存后发布失败时，仅保留待上传标记，
/// 下次从已应用的投影比较真实修改，避免将用户刚删除的条目还原。
struct DictionarySyncRecord: Codable, Equatable {
    let replica: DictionaryReplica
    let pendingBefore: DictionarySyncContent?
    var uploadPending: Bool?
}

/// 本地已提交但发布未完成。切换目录时不能继续向先前目录发送已导入的内容。
struct DictionaryPublicationError: Error {
    let cause: Error
}

actor DictionarySyncWorker {
    private let store: DictionarySyncStore
    private let stateDirectory: URL

    init(container: ModelContainer, stateDirectory: URL) {
        store = DictionarySyncStore(container: container)
        self.stateDirectory = stateDirectory
    }

    /// 再次加入旧目录时，旧基线参与合并但不用于推断删除，避免串入另一目录的删除操作。
    func preview(folder: URL, deviceID: UUID) throws -> DictionarySyncPreview {
        let location: DictionarySyncLocation
        do {
            location = try DictionarySyncLocation(folder: folder, deviceID: deviceID)
        } catch {
            throw DictionarySyncIssue.unavailable
        }
        return try location.withAccess {
            let copies = try DictionarySyncFiles(location: location).read(allowMissing: true)
            let local = try store.snapshot()
            var replicas = Array(copies.values)
            let empty = DictionarySyncContent(vocabulary: [], replacements: [])
            let remote = try DictionaryMerge.merge(local: empty, baseline: nil, remote: replicas, deviceID: UUID())
            // 远端统计只来自目录。旧基线用于保护历史数据，不能当成文件仍在的证据。
            if let record = try load(location, required: false) {
                replicas.append(record.replica)
            }
            let result = try DictionaryMerge.merge(local: local, baseline: nil, remote: replicas, deviceID: deviceID)
            let previous = local.matchingRows
            return DictionarySyncPreview(
                folder: location.folder, local: local.count, remote: remote.content.count,
                added: result.content.matchingRows.subtracting(previous).count,
                duplicates: previous.intersection(remote.content.matchingRows).count,
                conflicts: result.conflicts.count, location: location, before: local, copies: copies, result: result
            )
        }
    }

    /// 只提交用户预览过的合并，目录或数据库发生变化都需要重新预览。
    func confirm(_ preview: DictionarySyncPreview) throws {
        let location = preview.location
        try location.withAccess {
            let files = DictionarySyncFiles(location: location)
            guard try files.read(allowMissing: true) == preview.copies,
                  try store.snapshot() == preview.before else { throw DictionarySyncIssue.changed }
            let record = try load(location, required: false)
            try commit(preview.result, before: preview.before, files: files, copies: preview.copies,
                       prior: record, joining: true)
        }
    }

    /// 手动同步、自动同步和冲突解决共享相同的读写顺序。旧的决议会在最新合并结果上重新校验。
    func sync(_ location: DictionarySyncLocation, resolving conflict: DictionarySyncConflict?,
              choosing candidate: DictionarySyncCandidate?) throws -> [DictionarySyncConflict] {
        try location.withAccess {
            let files = DictionarySyncFiles(location: location)
            guard let record = try load(location, required: true) else { throw DictionarySyncIssue.localState }
            let copies = try files.read(allowMissing: false)
            let current = try store.snapshot()
            var replicas = Array(copies.values)
            var baseline: DictionaryReplica? = record.replica
            var input = current
            if let old = record.pendingBefore {
                let target = try DictionaryMerge.content(of: record.replica)
                if current == old {
                    // 中断发生在数据库保存之前，继续提交目标投影，不能将尚未落库的行当成主动删除。
                    input = target
                } else if !current.sameRows(as: target) {
                    // 中断后用户又编辑了数据，无法安全判断删除来源，按重新加入方式合并。
                    replicas.append(record.replica)
                    baseline = nil
                }
            }
            var result = try DictionaryMerge.merge(local: input, baseline: baseline, remote: replicas,
                                                   deviceID: location.deviceID)
            if let conflict {
                result = try DictionaryMerge.resolve(conflict, choosing: candidate, in: result.replica)
            }
            try commit(result, before: current, files: files, copies: copies, prior: record, joining: false)
            return result.conflicts
        }
    }

    /// 跨文件与 SwiftData 无法共享事务。先记录待提交状态，落库成功后才允许发布，
    /// 发布完成再原子替换基线。只补发缺失文件时不改本地已完成的基线。
    private func commit(_ result: DictionaryMergeResult, before: DictionarySyncContent,
                        files: DictionarySyncFiles, copies: DictionarySyncFiles.Copies,
                        prior: DictionarySyncRecord?, joining: Bool) throws {
        try Task.checkCancellation()
        let path = stateDirectory.appendingPathComponent(files.location.filename)
        let complete = DictionarySyncRecord(replica: result.replica, pendingBefore: nil)
        let saveRows = !before.sameRows(as: result.content)
        let publish = copies[files.location.filename] != result.replica
        guard prior != complete || saveRows || publish else { return }

        if saveRows || prior?.replica != result.replica {
            let pending = DictionarySyncRecord(replica: result.replica, pendingBefore: before)
            if pending != prior {
                try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
                try JSONEncoder().encode(pending).write(to: path, options: .atomic)
            }
        }
        if saveRows {
            try Task.checkCancellation()
            try store.apply(result.content, expecting: before)
        }
        do {
            if publish {
                try Task.checkCancellation()
                try files.write(result.replica, expecting: copies, allowCreation: joining)
            }
            if complete != prior || saveRows {
                try JSONEncoder().encode(complete).write(to: path, options: .atomic)
            }
        } catch {
            // 本地写入已完成。后续用户可能把数据编辑回旧值，此时不能再用旧快照推断是否已落库。
            if saveRows || prior?.replica != result.replica || prior?.pendingBefore != nil {
                var pending = complete
                pending.uploadPending = true
                do {
                    try JSONEncoder().encode(pending).write(to: path, options: .atomic)
                } catch {
                    throw DictionaryPublicationError(cause: DictionarySyncIssue.localState)
                }
            }
            throw DictionaryPublicationError(cause: error)
        }
    }

    private func load(_ location: DictionarySyncLocation, required: Bool) throws -> DictionarySyncRecord? {
        let path = stateDirectory.appendingPathComponent(location.filename)
        do {
            let record = try JSONDecoder().decode(DictionarySyncRecord.self, from: Data(contentsOf: path))
            guard record.replica.deviceID == location.deviceID else { throw DictionarySyncIssue.localState }
            return record
        } catch CocoaError.fileReadNoSuchFile where !required {
            return nil
        } catch {
            throw DictionarySyncIssue.localState
        }
    }
}

private extension DictionarySyncContent {
    var count: Int { vocabulary.count + replacements.count }

    /// 同一行跨设备可能拥有不同 UUID、日期或触发词顺序，预览只按可见内容判断重复。
    var matchingRows: Set<[String]> {
        let words = vocabulary.map { ["word", DictionaryMerge.wordKey($0.word)] }
        let rules = replacements.map { item in
            let sources = WordReplacementVariants.parse(item.originalText).map(WordReplacementVariants.key).sorted()
            return ["rule", item.replacementText] + sources
        }
        return Set(words + rules)
    }

    /// 存储层与投影层排序不同，恢复时还需核对日期和行标识。
    func sameRows(as other: Self) -> Bool {
        guard vocabulary.count == other.vocabulary.count,
              replacements.count == other.replacements.count else { return false }
        let words = other.vocabulary.sorted { $0.word < $1.word }
        let rules = other.replacements.sorted { $0.id.uuidString < $1.id.uuidString }
        return vocabulary.sorted { $0.word < $1.word } == words && replacements == rules
    }
}
