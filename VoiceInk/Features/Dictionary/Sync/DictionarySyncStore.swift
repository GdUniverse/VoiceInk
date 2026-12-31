// SwiftData 与同步值类型之间的边界。每轮在后台创建短生命周期上下文，
// 限定查询和写入为词汇及替换规则，保留未改行的对象标识和其他存储内容。
import Foundation
import SwiftData

struct DictionarySyncStore {
    let container: ModelContainer

    /// 独立读取已提交的数据，排序后用于比较预览、提交前状态和中断现场。
    func snapshot() throws -> DictionarySyncContent {
        try Rows(context: ModelContext(container)).content
    }

    /// 文件读取期间用户可能继续编辑。当前内容与合并输入不符时放弃此次写入。
    func apply(_ content: DictionarySyncContent, expecting previous: DictionarySyncContent) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let rows = try Rows(context: context)
        guard rows.content == previous else { throw DictionarySyncIssue.changed }
        // 将所有差异放在一个 SwiftData 保存中。失败时丢弃私有上下文，不回滚界面中别的操作。
        rows.updateVocabulary(content.vocabulary, in: context)
        rows.updateReplacements(content.replacements, in: context)
        if context.hasChanges { try context.save() }
    }

    /// 模型实例只在发起查询的执行器上使用。后台任务与界面间仅传递值副本。
    private struct Rows {
        let words: [VocabularyWord]
        let rules: [WordReplacement]

        init(context: ModelContext) throws {
            words = try context.fetch(FetchDescriptor<VocabularyWord>(
                sortBy: [SortDescriptor(\.word), SortDescriptor(\.dateAdded)]
            ))
            rules = try context.fetch(FetchDescriptor<WordReplacement>()).sorted {
                $0.id.uuidString < $1.id.uuidString
            }
        }

        var content: DictionarySyncContent {
            DictionarySyncContent(
                vocabulary: words.map { .init(word: $0.word, dateAdded: $0.dateAdded) },
                replacements: rules.map {
                    .init(id: $0.id, originalText: $0.originalText, replacementText: $0.replacementText,
                          dateAdded: $0.dateAdded, isEnabled: $0.isEnabled)
                }
            )
        }

        /// 同一规范词保留已有行，仅变更拼写和日期。按组取出可兼容旧库中的重复行。
        func updateVocabulary(_ target: [DictionarySyncContent.Word], in context: ModelContext) {
            var remaining = Dictionary(grouping: words) { DictionaryMerge.wordKey($0.word) }
            for item in target {
                let key = DictionaryMerge.wordKey(item.word)
                if let word = remaining[key]?.popLast() {
                    if word.word != item.word { word.word = item.word }
                    if word.dateAdded != item.dateAdded { word.dateAdded = item.dateAdded }
                } else {
                    context.insert(VocabularyWord(word: item.word, dateAdded: item.dateAdded))
                }
            }
            for group in remaining.values {
                for word in group { context.delete(word) }
            }
        }

        /// 规则使用原有 UUID，而非触发词作为行标识，避免编辑、多触发词合并后反复创建对象。
        func updateReplacements(_ target: [DictionarySyncContent.Replacement], in context: ModelContext) {
            var remaining = Dictionary(grouping: rules, by: \.id)
            for item in target {
                let rule: WordReplacement
                if let existing = remaining[item.id]?.popLast() {
                    rule = existing
                } else {
                    rule = WordReplacement(originalText: item.originalText, replacementText: item.replacementText,
                                           dateAdded: item.dateAdded)
                    rule.id = item.id
                    context.insert(rule)
                }
                if rule.originalText != item.originalText { rule.originalText = item.originalText }
                if rule.replacementText != item.replacementText { rule.replacementText = item.replacementText }
                if rule.dateAdded != item.dateAdded { rule.dateAdded = item.dateAdded }
                if rule.isEnabled != item.isEnabled { rule.isEnabled = item.isEnabled }
            }
            for group in remaining.values {
                for rule in group { context.delete(rule) }
            }
        }
    }
}
