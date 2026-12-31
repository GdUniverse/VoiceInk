// 设置中的同步入口。先用系统选择器预览，再由用户确认合并。界面只持有预览和决议输入，
// 数据读写、重新打开目录及错误恢复由 DictionarySyncService 负责。
#if FORK_BUILD && LOCAL_BUILD
import AppKit
import SwiftUI

struct DictionarySyncSection: View {
    @ObservedObject private var sync = DictionarySyncService.shared
    @State private var reviewing = false

    var body: some View {
        SettingsSection(
            "Dictionary Sync",
            footer: "Only words and replacement rules are shared. Turning sync off keeps both copies."
        ) {
            Toggle("Sync with a Folder", isOn: Binding(
                get: { sync.isEnabled },
                set: { enabled in
                    if enabled { chooseFolder() } else { sync.disable() }
                }
            ))
            .disabled(!sync.isAvailable)
            .searchAnchor(.dictionarySync)

            if !sync.isAvailable {
                Text("Sync requires persistent storage.").foregroundStyle(.secondary)
            }
            if sync.isEnabled {
                LabeledContent("Sync Folder") {
                    if let folder = sync.folder {
                        Button(folder.lastPathComponent) { NSWorkspace.shared.open(folder) }
                            .help(folder.path)
                    }
                    Button("Change Folder…", action: chooseFolder).disabled(sync.isBusy)
                }

                LabeledContent("Last Folder Sync") {
                    if let date = sync.lastSuccess {
                        Text(date.formatted()).foregroundStyle(.secondary)
                    } else {
                        Text("Pending")
                    }
                    Button("Sync Now") { Task { await sync.syncNow() } }.disabled(sync.isBusy)
                }
                if !sync.conflicts.isEmpty {
                    Button("Review Conflicts…") { reviewing = true }.disabled(sync.isBusy)
                }
            }
            if sync.isBusy {
                ProgressView("Syncing…").controlSize(.small)
            }
            if let message = sync.errorMessage {
                Text(message).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .sheet(isPresented: Binding(
            get: { sync.preview != nil },
            set: { if !$0 && !sync.isBusy { sync.cancelPreview() } }
        )) {
            if let summary = sync.preview {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Merge Dictionaries").font(.headline)
                    Text(summary.folder.path).textSelection(.enabled)
                    Text("Your current dictionary will be shared as readable JSON in this folder. Use a folder you trust.")
                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                        GridRow { Text("On This Mac"); Text(summary.local, format: .number) }
                        GridRow { Text("In Folder"); Text(summary.remote, format: .number) }
                        GridRow { Text("New on This Mac"); Text(summary.added, format: .number) }
                        GridRow { Text("Duplicates"); Text(summary.duplicates, format: .number) }
                        GridRow { Text("Conflicts"); Text(summary.conflicts, format: .number) }
                    }
                    if summary.conflicts > 0 {
                        Text("Conflicting versions are kept for review.").foregroundStyle(.secondary)
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") { sync.cancelPreview() }.keyboardShortcut(.cancelAction)
                        Button("Merge") { Task { await sync.confirm() } }.keyboardShortcut(.defaultAction)
                    }.disabled(sync.isBusy)
                }
                .padding(24).frame(width: 440).interactiveDismissDisabled(sync.isBusy)
            }
        }
        .sheet(isPresented: $reviewing) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Resolve Conflicts").font(.headline)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(sync.conflicts) { conflict in
                            DictionaryConflictRow(sync: sync, conflict: conflict)
                            Divider()
                        }
                    }
                }
                if let message = sync.errorMessage { Text(message).foregroundStyle(.red) }
                HStack { Spacer(); Button("Done") { reviewing = false }.keyboardShortcut(.cancelAction) }
            }
            .padding(24).frame(width: 530, height: 420)
            .onChange(of: sync.conflicts) { _, items in if items.isEmpty { reviewing = false } }
        }
    }

    /// 使用用户选择的父目录，取消面板时继续沿用原设置。
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = sync.folder
        panel.begin { result in
            guard result == .OK, let folder = panel.url else { return }
            Task { await sync.preview(folder: folder) }
        }
    }
}

/// 决议针对预览时的候选版本，过期时由合并器拒绝，防止覆盖刚到达的改动。
private struct DictionaryConflictRow: View {
    @ObservedObject var sync: DictionarySyncService
    let conflict: DictionarySyncConflict
    @State private var edit = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(conflict.source).font(.headline).textSelection(.enabled)
            if conflict.isCycle { Text("That replacement would create a loop between existing rules") }
            ForEach(conflict.candidates.filter { !$0.isDeleted }) { item in
                Button(item.destination.map { item.source + " → " + $0 } ?? item.source) {
                    choose(item)
                }
            }
            HStack {
                TextField(conflict.isVocabulary ? "Spelling" : "Replacement", text: $edit)
                Button("Apply") {
                    choose(DictionarySyncCandidate(
                        source: conflict.isVocabulary ? edit : conflict.source,
                        destination: conflict.isVocabulary ? nil : edit, isDeleted: false
                    ))
                }.disabled(edit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Delete", role: .destructive) { choose(nil) }
            }
        }.disabled(sync.isBusy)
    }

    private func choose(_ candidate: DictionarySyncCandidate?) {
        Task { await sync.resolve(conflict, choosing: candidate) }
    }
}
#endif
