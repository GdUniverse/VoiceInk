// 用内存中的独立设备、快照和显式日期验证词典同步，不读取用户数据。
import Foundation
import Testing
// 访问应用内部的词典模型、替换规则及纯合并函数。
@testable import VoiceInk

struct DictionaryMergeTests {
    private typealias Content = DictionarySyncContent
    private let a = UUID()
    private let b = UUID()
    private let day = Date(timeIntervalSince1970: 42)
    private let empty = Content(vocabulary: [], replacements: [])

    /// 构造带指定拼写和替换内容的本地投影。
    private func data(_ words: [String], _ rules: [(String, String)]) -> Content {
        Content(
            vocabulary: words.map { .init(word: $0, dateAdded: day) },
            replacements: rules.map {
                .init(id: UUID(), originalText: $0.0, replacementText: $0.1, dateAdded: day, isEnabled: false)
            }
        )
    }

    @Test func firstMergeNormalizesAndGroupsWithoutRewriting() throws {
        let first = try DictionaryMerge.merge(
            local: data([" café "], [("a, B", "Goal")]), baseline: nil, remote: [], deviceID: a
        )
        let joined = try DictionaryMerge.merge(
            local: data(["cafe\u{301}", "plus"], [("c", "Goal"), ("z", "goal")]),
            baseline: nil, remote: [first.replica], deviceID: b
        )
        #expect(joined.content.vocabulary.map(\.word) == ["café", "plus"])
        #expect(joined.content.replacements.map(\.originalText) == ["a, B, c", "z"])
        #expect(joined.content.replacements.allSatisfy { !$0.isEnabled && $0.dateAdded == day })
        #expect(joined.conflicts.isEmpty)
        let encoded = try JSONEncoder().encode(joined.replica)
        let decoded = try JSONDecoder().decode(DictionaryReplica.self, from: encoded)
        let repeated = try DictionaryMerge.merge(
            local: joined.content, baseline: decoded, remote: [decoded, first.replica], deviceID: b
        )
        #expect(repeated == joined)
    }

    @Test func offlineEditsPropagateDeletionAndIntentionalRecreation() throws {
        let first = try DictionaryMerge.merge(
            local: data(["old"], [("a, b", "X")]), baseline: nil, remote: [], deviceID: a
        )
        let other = try DictionaryMerge.merge(
            local: empty, baseline: nil, remote: [first.replica], deviceID: b
        )
        let changed = try DictionaryMerge.merge(
            local: data([], [("a", "Y")]), baseline: first.replica, remote: [], deviceID: a
        )
        let merged = try DictionaryMerge.merge(
            local: data(["old", "new"], [("a, b", "X")]), baseline: other.replica,
            remote: [changed.replica, first.replica], deviceID: b
        )
        #expect(merged.content.vocabulary.map(\.word) == ["new"])
        #expect(merged.content.replacements.map(\.originalText) == ["a"])
        #expect(merged.content.replacements.first?.replacementText == "Y")
        #expect(merged.conflicts.isEmpty)
        let restored = try DictionaryMerge.merge(
            local: data(["new", "old"], [("a", "Y")]), baseline: merged.replica,
            remote: [other.replica, changed.replica], deviceID: b
        )
        #expect(restored.content.vocabulary.map(\.word) == ["new", "old"])
        #expect(restored.conflicts.isEmpty)
    }

    @Test func concurrentRuleChoicesConvergeAndResolutionSupersedesBoth() throws {
        let first = try DictionaryMerge.merge(
            local: data([], [("a", "X")]), baseline: nil, remote: [], deviceID: a
        )
        let second = try DictionaryMerge.merge(
            local: data([], [("A", "Y")]), baseline: nil, remote: [], deviceID: b
        )
        let left = try DictionaryMerge.merge(
            local: first.content, baseline: first.replica, remote: [second.replica], deviceID: a
        )
        let right = try DictionaryMerge.merge(
            local: second.content, baseline: second.replica, remote: [first.replica], deviceID: b
        )
        #expect(left.content == right.content)
        #expect(left.conflicts == right.conflicts)
        let conflict = try #require(left.conflicts.first)
        #expect(conflict.candidates.count == 2)
        let selected = try #require(conflict.candidates.first { $0.destination == "Y" })
        let resolved = try DictionaryMerge.resolve(conflict, choosing: selected, in: left.replica)
        let final = try DictionaryMerge.merge(
            local: right.content, baseline: right.replica, remote: [resolved.replica, first.replica], deviceID: b
        )
        #expect(final.content.replacements.first?.replacementText == "Y")
        #expect(final.conflicts.isEmpty)
        #expect(throws: (any Error).self) {
            try DictionaryMerge.resolve(conflict, choosing: selected, in: final.replica)
        }
    }

    @Test func concurrentDeletionAndEditStayInactiveUntilResolved() throws {
        let original = try DictionaryMerge.merge(
            local: data([], [("a", "X")]), baseline: nil, remote: [], deviceID: a
        )
        let other = try DictionaryMerge.merge(
            local: empty, baseline: nil, remote: [original.replica], deviceID: b
        )
        let deleted = try DictionaryMerge.merge(
            local: empty, baseline: original.replica, remote: [], deviceID: a
        )
        let conflict = try DictionaryMerge.merge(
            local: data([], [("a", "Y")]), baseline: other.replica, remote: [deleted.replica], deviceID: b
        )
        #expect(conflict.content == empty)
        let item = try #require(conflict.conflicts.first)
        #expect(item.candidates.contains { $0.isDeleted })
        let keptDeleted = try DictionaryMerge.resolve(item, choosing: nil, in: conflict.replica)
        let readAgain = try DictionaryMerge.merge(
            local: empty, baseline: keptDeleted.replica, remote: [other.replica, conflict.replica], deviceID: b
        )
        #expect(readAgain == keptDeleted)
        #expect(readAgain.conflicts.isEmpty)
    }

    @Test func cycleCreatedAcrossDevicesDoesNotActivate() throws {
        let first = try DictionaryMerge.merge(
            local: data([], [("first", "second")]), baseline: nil, remote: [], deviceID: a
        )
        let second = try DictionaryMerge.merge(
            local: data([], [("second", "first")]), baseline: nil, remote: [first.replica], deviceID: b
        )
        #expect(second.content.replacements.count == 1)
        let cycle = try #require(second.conflicts.first)
        #expect(cycle.isCycle)
        let resolved = try DictionaryMerge.resolve(cycle, choosing: nil, in: second.replica)
        #expect(resolved.conflicts.isEmpty)
    }

    @Test func futureFormatIsRejectedAndNewerWriterIsNotOverwritten() throws {
        let first = try DictionaryMerge.merge(
            local: data(["old"], []), baseline: nil, remote: [], deviceID: a
        )
        let advanced = try DictionaryMerge.merge(
            local: data(["old", "new"], []), baseline: first.replica, remote: [], deviceID: a
        )
        let merged = try DictionaryMerge.merge(
            local: first.content, baseline: first.replica, remote: [advanced.replica], deviceID: a
        )
        #expect(merged.replica.generation >= advanced.replica.generation)
        #expect(merged.content == advanced.content)
        let encoded = try JSONEncoder().encode(first.replica)
        var fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        fields["formatVersion"] = 2
        let malformed = try JSONSerialization.data(withJSONObject: fields)
        #expect(throws: (any Error).self) {
            let remote = try JSONDecoder().decode(DictionaryReplica.self, from: malformed)
            _ = try DictionaryMerge.merge(local: empty, baseline: nil, remote: [remote], deviceID: b)
        }
    }

    @Test func staleCopyAndTimeSkewCannotSilentlyOverrideChangedRule() throws {
        let original = try DictionaryMerge.merge(
            local: data([], [("a", "X")]), baseline: nil, remote: [], deviceID: a
        )
        let new = try DictionaryMerge.merge(
            local: data([], [("a", "Y")]), baseline: original.replica, remote: [], deviceID: a
        )
        let local = Content(vocabulary: [], replacements: [
            .init(id: UUID(), originalText: "a", replacementText: "Z", dateAdded: .distantFuture, isEnabled: true)
        ])
        let recovered = try DictionaryMerge.merge(
            local: local, baseline: original.replica, remote: [new.replica, original.replica], deviceID: a
        )
        let conflict = try #require(recovered.conflicts.first)
        #expect(Set(conflict.candidates.compactMap(\.destination)) == ["Y", "Z"])
        let repeated = try DictionaryMerge.merge(
            local: recovered.content, baseline: recovered.replica,
            remote: [original.replica, new.replica, recovered.replica], deviceID: a
        )
        #expect(repeated == recovered)
    }

    @Test func staleVocabularyDoesNotReappearWhenRejoiningAfterDeletion() throws {
        let old = try DictionaryMerge.merge(local: data(["old"], []), baseline: nil, remote: [], deviceID: a)
        let deleted = try DictionaryMerge.merge(local: empty, baseline: old.replica, remote: [], deviceID: a)
        let rejoined = try DictionaryMerge.merge(
            local: old.content, baseline: nil, remote: [deleted.replica, old.replica], deviceID: b
        )
        #expect(rejoined.content.vocabulary.isEmpty)
        let conflict = try #require(rejoined.conflicts.first)
        #expect(conflict.isVocabulary)
        #expect(conflict.candidates.contains { $0.isDeleted })
        let restored = try #require(conflict.candidates.first { !$0.isDeleted })
        let resolved = try DictionaryMerge.resolve(conflict, choosing: restored, in: rejoined.replica)
        let other = try DictionaryMerge.merge(
            local: empty, baseline: deleted.replica, remote: [resolved.replica, old.replica], deviceID: a
        )
        #expect(other.content == old.content)
        #expect(other.conflicts.isEmpty)
    }

    @Test func reversedDeliveryConvergesAndLegacyDuplicatesAreRetained() throws {
        let local = Content(vocabulary: [
            .init(word: "é", dateAdded: .distantFuture), .init(word: " e\u{301} ", dateAdded: day)
        ], replacements: data([], [("dup", "Y"), ("dup", "X")]).replacements)
        let first = try DictionaryMerge.merge(local: local, baseline: nil, remote: [], deviceID: a)
        #expect(first.content.vocabulary.map(\.dateAdded) == [day])
        #expect(first.conflicts.count == 1)
        #expect(first.conflicts.first?.candidates.count == 2)
        let second = try DictionaryMerge.merge(
            local: data([], [("dup", "Z")]), baseline: nil, remote: [], deviceID: b
        )
        let third = UUID()
        let forward = try DictionaryMerge.merge(
            local: empty, baseline: nil, remote: [first.replica, second.replica], deviceID: third
        )
        let reversed = try DictionaryMerge.merge(
            local: empty, baseline: nil, remote: [second.replica, first.replica, second.replica], deviceID: third
        )
        #expect(forward == reversed)
        #expect(forward.conflicts.first?.candidates.count == 3)
    }

    @Test func malformedActiveRecordDoesNotBecomeTombstone() throws {
        let record = DictionaryReplica.Version(clock: [a.uuidString: 1], deleted: false, value: nil)
        let broken = DictionaryReplica(formatVersion: 1, deviceID: a, generation: 1, entries: ["w:x": [record]])
        #expect(throws: DictionaryMergeError.invalidData) {
            try DictionaryMerge.merge(local: data(["x"], []), baseline: nil, remote: [broken], deviceID: b)
        }
    }

    @Test func oneRuleCanSplitAfterConcurrentEditsWithoutDuplicatingItsID() throws {
        let row = UUID()
        func branch(_ source: String, _ target: String) -> Content {
            Content(vocabulary: [], replacements: [
                .init(id: row, originalText: source, replacementText: target, dateAdded: day, isEnabled: true)
            ])
        }
        let left = try DictionaryMerge.merge(local: branch("a", "x"), baseline: nil, remote: [], deviceID: a)
        let right = try DictionaryMerge.merge(
            local: branch("b", "y"), baseline: nil, remote: [left.replica], deviceID: b
        )
        #expect(Set(right.content.replacements.map(\.id)).count == 2)
        let next = try DictionaryMerge.merge(
            local: right.content, baseline: right.replica, remote: [left.replica], deviceID: b
        )
        #expect(next == right)
    }

    @Test func editedConflictPreservesIdentityAndRejectsInvalidChoices() throws {
        let original = try DictionaryMerge.merge(
            local: data(["Swift"], [("a", "X"), ("b", "a")]), baseline: nil, remote: [], deviceID: a
        )
        let result = try DictionaryMerge.merge(
            local: data(["swift"], [("a", "Y")]), baseline: nil, remote: [original.replica], deviceID: b
        )
        let word = try #require(result.conflicts.first { $0.isVocabulary })
        let rule = try #require(result.conflicts.first { !$0.isVocabulary })
        let misspelled = DictionarySyncCandidate(source: "different", destination: nil, isDeleted: false)
        #expect(throws: DictionaryMergeError.invalidData) {
            try DictionaryMerge.resolve(word, choosing: misspelled, in: result.replica)
        }
        let edited = DictionarySyncCandidate(source: " SWIFT ", destination: nil, isDeleted: false)
        let fixed = try DictionaryMerge.resolve(word, choosing: edited, in: result.replica)
        #expect(fixed.content.vocabulary.map(\.word) == ["SWIFT"])
        let loop = DictionarySyncCandidate(source: "a", destination: "b", isDeleted: false)
        #expect(throws: DictionaryMergeError.cycle) {
            try DictionaryMerge.resolve(rule, choosing: loop, in: fixed.replica)
        }
        let blank = DictionarySyncCandidate(source: "a", destination: " ", isDeleted: false)
        #expect(throws: DictionaryMergeError.invalidData) {
            try DictionaryMerge.resolve(rule, choosing: blank, in: fixed.replica)
        }
        let valid = DictionarySyncCandidate(source: "a", destination: " Z ", isDeleted: false)
        let resolved = try DictionaryMerge.resolve(rule, choosing: valid, in: fixed.replica)
        #expect(resolved.conflicts.isEmpty)
        let replay = try DictionaryMerge.merge(
            local: original.content, baseline: original.replica, remote: [result.replica, resolved.replica], deviceID: a
        )
        #expect(replay.content == resolved.content)
        #expect(replay.content.replacements.contains { $0.originalText == "a" && $0.replacementText == "Z" })
    }
}
