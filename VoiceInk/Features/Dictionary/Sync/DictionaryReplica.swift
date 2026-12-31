// 词典迁移和文件同步的值类型。读写边界只允许词汇、替换规则及其合并元数据。
// DictionarySyncContent 对应本地行，DictionaryReplica 对应设备 JSON，最后是界面使用的候选项。
import Foundation

/// SwiftData 与纯合并逻辑间传递的不可变副本，不跨线程传递持久化对象。
struct DictionarySyncContent: Codable, Equatable, Sendable {
    struct Word: Codable, Equatable, Sendable {
        let word: String
        let dateAdded: Date
    }

    struct Replacement: Codable, Equatable, Sendable {
        let id: UUID
        let originalText: String
        let replacementText: String
        let dateAdded: Date
        let isEnabled: Bool
    }

    let vocabulary: [Word]
    let replacements: [Replacement]
}

/// 每台设备各自写入一份。generation 只在本设备内递增，合并不同设备时逐键比较 clock。
struct DictionaryReplica: Codable, Equatable, Sendable {
    let formatVersion: Int
    let deviceID: UUID
    let generation: UInt64
    let entries: [String: [Version]]

    /// 一个词或一个触发词。行标识和日期仅用于重建本地记录，不决定同步胜负。
    struct Value: Codable, Equatable, Sendable {
        let source: String
        let destination: String?
        let rowID: UUID?
        let dateAdded: Date
        let isEnabled: Bool
    }

    /// 删除状态显式编码，缺少 value 的不完整对象不能被误用作删除指令。
    struct Version: Codable, Equatable, Sendable {
        let clock: [String: UInt64]
        let deleted: Bool
        let value: Value?

        /// 严格因果关系。相同计数但内容不同的冲突副本仍应保留。
        func supersedes(_ other: Version) -> Bool {
            clock != other.clock && other.clock.allSatisfy { clock[$0.key, default: 0] >= $0.value }
        }

        /// 排序仅保证各设备看到相同的候选顺序，不依赖字典枚举顺序或设备时间。
        var ordering: String {
            clock.keys.sorted().map { "\($0):\(clock[$0, default: 0])" }.joined(separator: ",")
        }
    }
}

/// 供界面选择的一个可见拼写、替换目标或删除项。
struct DictionarySyncCandidate: Identifiable, Codable, Equatable, Sendable {
    let source: String
    let destination: String?
    let isDeleted: Bool

    /// 来源长度消除“来源 + 目标”拼接时的歧义，删除状态是独立选项。
    var id: String {
        isDeleted ? "deleted" : "\(source.utf8.count):\(source)\(destination ?? "")"
    }
}

/// 保留冲突产生时的版本，以便拒绝在用户做选择期间已经过期的决议。
struct DictionarySyncConflict: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let source: String
    let isVocabulary: Bool
    let isCycle: Bool
    let candidates: [DictionarySyncCandidate]
    let versions: [DictionaryReplica.Version]
}

struct DictionaryMergeResult: Codable, Equatable, Sendable {
    let replica: DictionaryReplica
    let content: DictionarySyncContent
    let conflicts: [DictionarySyncConflict]
}

/// 错误只说明状态，不记录用户的词典内容。
enum DictionaryMergeError: LocalizedError {
    case invalidData
    case unsupportedVersion
    case staleChoice
    case cycle

    var errorDescription: String? {
        switch self {
        case .invalidData:
            return String(localized: "The dictionary sync data is invalid.")
        case .unsupportedVersion:
            return String(localized: "This dictionary sync format is not supported.")
        case .staleChoice:
            return String(localized: "The dictionary conflict has changed. Sync again before choosing.")
        case .cycle:
            return String(localized: "That replacement would create a loop between existing rules")
        }
    }
}
