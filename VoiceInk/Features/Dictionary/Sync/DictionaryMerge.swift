// 词典同步的纯运算。输入本地词典、上次已落库的快照与目录中可见的设备副本，
// 输出需要保存的副本、本地投影和冲突选项。先比较本地变化，再合并远端版本，最后重建行。
// 缺少文件不代表删除，只有相对本地基线消失的键才会生成删除标记。
import Foundation

enum DictionaryMerge {
    private typealias Value = DictionaryReplica.Value
    private typealias Version = DictionaryReplica.Version
    private typealias Entries = [String: [Version]]
    private static let format = 1

    /// 词汇与替换触发词使用相同的空白、Unicode 和大小写规范，命名空间彼此独立。
    static func wordKey(_ word: String) -> String {
        WordReplacementVariants.key(for: word)
    }

    /// 首次加入目录传 nil 基线。旧快照、冲突副本和本机在目录中的文件均作为普通远端输入。
    static func merge(
        local: DictionarySyncContent, baseline: DictionaryReplica?, remote: [DictionaryReplica], deviceID: UUID
    ) throws -> DictionaryMergeResult {
        if let baseline {
            guard baseline.deviceID == deviceID else { throw DictionaryMergeError.invalidData }
            try validate(baseline)
        }
        for replica in remote {
            try validate(replica)
        }

        // 将本地行还原为按键的值。只比较实际生效的投影，避免把折叠冲突、合并行当成新修改。
        let previous = try baseline.map(project)
        let before = try previous.map { try values(in: $0.content) } ?? [:]
        let current = try values(in: local)
        let pending = Set(previous?.conflicts.map(\.id) ?? [])
        var entries = baseline?.entries ?? [:]
        for key in Set(before.keys).union(current.keys) {
            let old = before[key] ?? []
            let new = current[key] ?? []
            guard !sameText(old, new) else { continue }

            let known = entries[key] ?? []
            let received = remote.flatMap { $0.entries[key] ?? [] }
            if baseline == nil && !received.isEmpty && received.allSatisfy({ sameText([$0.value], new) }) {
                // 再次加入已含相同数据的目录时，无需为每条记录制造并发版本。
                continue
            }
            var choices: [Value?] = new.isEmpty ? [nil] : new.map { $0 }
            if pending.contains(key) {
                // 通过普通词典界面编辑不能静默消除用户尚未处理的冲突。
                choices += known.map(\.value)
            }
            let clock = try advance(known, author: deviceID, received: received)
            entries[key] = versions(for: choices, clock: clock)
        }

        // 所有未被因果上更新的版本覆盖的记录都保留，包括删除标记。与文件读取顺序无关。
        for replica in remote {
            for (key, incoming) in replica.entries {
                entries[key] = frontier((entries[key] ?? []) + incoming)
            }
        }
        let own = remote.filter { $0.deviceID == deviceID } + [baseline].compactMap { $0 }
        let generation = own.map(\.generation).max() ?? 0
        if let existing = own.first(where: { $0.generation == generation && $0.entries == entries }) {
            return try project(existing)
        }
        return try project(DictionaryReplica(
            formatVersion: format, deviceID: deviceID, generation: try next(generation), entries: entries
        ))
    }

    /// 读取已保存的基线时也做格式检查，防止未知版本被解释成空词典。
    static func content(of replica: DictionaryReplica) throws -> DictionarySyncContent {
        try validate(replica)
        return try project(replica).content
    }

    /// 决议必须覆盖用户看到的全部版本。nil 或删除候选均生成可传播的删除标记。
    static func resolve(
        _ conflict: DictionarySyncConflict, choosing choice: DictionarySyncCandidate?, in replica: DictionaryReplica
    ) throws -> DictionaryMergeResult {
        try validate(replica)
        let prior = try project(replica)
        guard prior.conflicts.contains(conflict),
              let known = replica.entries[conflict.id] else {
            throw DictionaryMergeError.staleChoice
        }
        var chosen: Value?
        if let choice {
            if let version = known.first(where: { candidate($0.value, key: conflict.id) == choice }) {
                chosen = version.value
            } else {
                chosen = try editedValue(choice, for: conflict)
            }
        }
        // 新边可能排在既有边之前。先在现有有效图上检查，避免决议导致另一条规则失效。
        if let chosen, let target = chosen.destination, WordReplacementVariants.wouldCreateCycle(
            newSources: [(source: chosen.source, destination: target)],
            in: prior.content.replacements.map { ($0.originalText, $0.replacementText) }
        ) {
            throw DictionaryMergeError.cycle
        }
        var entries = replica.entries
        let clock = try advance(known, author: replica.deviceID, received: [])
        entries[conflict.id] = versions(for: [chosen], clock: clock)
        let result = try project(DictionaryReplica(
            formatVersion: format, deviceID: replica.deviceID,
            generation: try next(replica.generation), entries: entries
        ))
        if result.conflicts.contains(where: { $0.id == conflict.id && $0.isCycle }) {
            throw DictionaryMergeError.cycle
        }
        return result
    }

    /// 用户可修正词汇大小写或替换目标。不能借处理冲突改到别的逻辑键，也不接收外部行 ID。
    private static func editedValue(_ choice: DictionarySyncCandidate, for conflict: DictionarySyncConflict) throws -> Value {
        let source = WordReplacementVariants.destinationKey(for: choice.source)
        guard !choice.isDeleted, wordKey(source) == String(conflict.id.dropFirst(2)),
              let original = conflict.versions.compactMap(\.value).first else {
            throw DictionaryMergeError.invalidData
        }
        let target = choice.destination.map(WordReplacementVariants.destinationKey(for:))
        if conflict.isVocabulary {
            guard target == nil else { throw DictionaryMergeError.invalidData }
        } else {
            guard !source.contains(","), let target, !target.isEmpty else {
                throw DictionaryMergeError.invalidData
            }
        }
        return Value(
            source: source, destination: target, rowID: original.rowID,
            dateAdded: original.dateAdded, isEnabled: original.isEnabled
        )
    }

    // MARK: - 本地数据与同步键

    /// 拆开同一行的多个触发词，使不同设备对其中一个触发词的编辑互不覆盖。
    private static func values(in content: DictionarySyncContent) throws -> [String: [Value]] {
        var result: [String: [Value]] = [:]
        for row in content.vocabulary {
            let source = WordReplacementVariants.destinationKey(for: row.word)
            guard !source.isEmpty else { throw DictionaryMergeError.invalidData }
            result["w:" + wordKey(source), default: []].append(Value(
                source: source, destination: nil, rowID: nil, dateAdded: row.dateAdded, isEnabled: true
            ))
        }
        for row in content.replacements {
            let destination = WordReplacementVariants.destinationKey(for: row.replacementText)
            let sources = WordReplacementVariants.parse(row.originalText)
            guard !sources.isEmpty, !destination.isEmpty else { throw DictionaryMergeError.invalidData }
            for source in sources {
                result["r:" + wordKey(source), default: []].append(Value(
                    source: source, destination: destination, rowID: row.id,
                    dateAdded: row.dateAdded, isEnabled: row.isEnabled
                ))
            }
        }
        return result
    }

    /// 行 ID、插入日期和历史兼容字段不影响词典行为，重建行时也不据此推断用户修改。
    private static func sameText(_ lhs: [Value?], _ rhs: [Value?]) -> Bool {
        Set(lhs.map { candidate($0, key: "").id }) == Set(rhs.map { candidate($0, key: "").id })
    }

    /// 校验文件结构及键值一致性。拒绝残缺的活动记录，禁止将无值解释成隐式删除。
    private static func validate(_ replica: DictionaryReplica) throws {
        guard replica.formatVersion == format else { throw DictionaryMergeError.unsupportedVersion }
        guard replica.generation > 0 else { throw DictionaryMergeError.invalidData }
        for (key, versions) in replica.entries {
            let word = key.hasPrefix("w:")
            let normalized = String(key.dropFirst(2))
            guard word || key.hasPrefix("r:"), !normalized.isEmpty,
                  wordKey(normalized) == normalized, !versions.isEmpty else {
                throw DictionaryMergeError.invalidData
            }
            for version in versions {
                guard !version.clock.isEmpty, version.deleted == (version.value == nil),
                      version.clock.allSatisfy({ UUID(uuidString: $0.key)?.uuidString == $0.key && $0.value > 0 })
                else { throw DictionaryMergeError.invalidData }
                guard let value = version.value else { continue }
                guard wordKey(value.source) == normalized,
                      value.source == WordReplacementVariants.destinationKey(for: value.source),
                      value.dateAdded.timeIntervalSinceReferenceDate.isFinite else {
                    throw DictionaryMergeError.invalidData
                }
                if word {
                    guard value.destination == nil, value.rowID == nil else { throw DictionaryMergeError.invalidData }
                } else {
                    guard let target = value.destination, !target.isEmpty,
                          WordReplacementVariants.destinationKey(for: target) == target,
                          value.rowID != nil, !value.source.contains(",") else {
                        throw DictionaryMergeError.invalidData
                    }
                }
            }
        }
    }

    // MARK: - 每个逻辑键独立的版本向量

    private static func next(_ n: UInt64) throws -> UInt64 {
        guard n < UInt64.max else { throw DictionaryMergeError.invalidData }
        return n + 1
    }

    /// 只合并本机确实见过的因果历史。恢复旧基线后如果同一作者已发布更新，
    /// 本次未同步的编辑需要独立计数，避免冒充已经见过另一个设备副本的变更。
    private static func advance(
        _ versions: [Version], author: UUID, received: [Version]
    ) throws -> [String: UInt64] {
        var clock: [String: UInt64] = [:]
        for version in versions {
            clock.merge(version.clock, uniquingKeysWith: max)
        }
        let device = author.uuidString
        let forked = received.contains { $0.clock[device, default: 0] > clock[device, default: 0] }
        let writer = forked ? UUID().uuidString : device
        clock[writer] = try next(clock[writer, default: 0])
        return clock
    }

    /// 对等值并发版本只在界面上去重，保留各自的向量，避免虚构从未发生的因果关系。
    private static func frontier(_ versions: [Version]) -> [Version] {
        var kept: [Version] = []
        for version in versions {
            if kept.contains(where: { $0 == version || $0.supersedes(version) }) { continue }
            kept.removeAll { version.supersedes($0) }
            kept.append(version)
        }
        return kept.sorted { a, b in
            let left = candidate(a.value, key: "").id
            let right = candidate(b.value, key: "").id
            if left != right { return left < right }
            if a.clock != b.clock { return a.ordering < b.ordering }
            let first = a.value?.rowID?.uuidString ?? ""
            let second = b.value?.rowID?.uuidString ?? ""
            if first != second { return first < second }
            if a.value?.isEnabled != b.value?.isEnabled { return a.value?.isEnabled == true }
            return (a.value?.dateAdded ?? .distantPast) < (b.value?.dateAdded ?? .distantPast)
        }
    }

    private static func versions(for values: [Value?], clock: [String: UInt64]) -> [Version] {
        frontier(values.map { Version(clock: clock, deleted: $0 == nil, value: $0) })
    }

    private static func candidate(_ value: Value?, key: String) -> DictionarySyncCandidate {
        DictionarySyncCandidate(
            source: value?.source ?? String(key.dropFirst(2)),
            destination: value?.destination, isDeleted: value == nil
        )
    }

    // MARK: - 重建可用词典

    /// 按稳定顺序选择当前有效值。并发删改暂不生效；构成环的最后一条边也只出现在冲突列表中。
    private static func project(_ replica: DictionaryReplica) throws -> DictionaryMergeResult {
        var words: [DictionarySyncContent.Word] = []
        var targets: [String: [Value]] = [:]
        var conflicts: [DictionarySyncConflict] = []
        var detector = WordReplacementVariants.CycleDetector(records: [])
        for key in replica.entries.keys.sorted() {
            guard let versions = replica.entries[key], let first = versions.first else {
                throw DictionaryMergeError.invalidData
            }
            var seen = Set<String>()
            let choices = versions.map { candidate($0.value, key: key) }.filter { seen.insert($0.id).inserted }
            var cycle = false
            if !versions.contains(where: \.deleted), let value = first.value {
                if let target = value.destination {
                    if detector.insertIfAcyclic(source: value.source, destination: target) {
                        targets[target, default: []].append(value)
                    } else {
                        cycle = true
                    }
                } else {
                    words.append(.init(word: value.source, dateAdded: value.dateAdded))
                }
            }
            if choices.count > 1 || cycle {
                conflicts.append(DictionarySyncConflict(
                    id: key, source: first.value?.source ?? String(key.dropFirst(2)),
                    isVocabulary: key.hasPrefix("w:"), isCycle: cycle, candidates: choices, versions: versions
                ))
            }
        }
        let content = DictionarySyncContent(vocabulary: words, replacements: try groupedRows(targets))
        return DictionaryMergeResult(replica: replica, content: content, conflicts: conflicts)
    }

    /// 按保留大小写的目标重组行。并发拆分同一行可能让多个目标共享原 UUID，
    /// 优先沿用未占用的现有 ID，只为确实重复的行分配稳定且不同的后缀。
    private static func groupedRows(_ targets: [String: [Value]]) throws -> [DictionarySyncContent.Replacement] {
        var used = Set<UUID>()
        var rows: [DictionarySyncContent.Replacement] = []
        for target in targets.keys.sorted() {
            guard let values = targets[target], let first = values.first, let original = first.rowID else {
                throw DictionaryMergeError.invalidData
            }
            let row = values.first(where: { $0.rowID.map { !used.contains($0) } == true }) ?? first
            var id = row.rowID ?? original
            var suffix = 0
            while used.contains(id) {
                let text = String(original.uuidString.prefix(24)) + String(format: "%012llX", Int64(suffix))
                guard let available = UUID(uuidString: text) else { throw DictionaryMergeError.invalidData }
                id = available
                suffix += 1
            }
            used.insert(id)
            rows.append(.init(
                id: id, originalText: WordReplacementVariants.serialize(values.map(\.source)),
                replacementText: target, dateAdded: row.dateAdded, isEnabled: row.isEnabled
            ))
        }
        return rows
    }
}
