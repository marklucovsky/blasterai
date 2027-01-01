// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  RecordingsImportSheet.swift
//  claudeBlast
//
//  Confirm-before-adding for a `.blastersounds` file. Adds takes to words;
//  never touches a board. docs/design-recorded-audio.md §15.
//

import SwiftUI
import SwiftData

struct RecordingsImportSheet: View {
    let url: URL
    let onDismiss: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(SentenceEngine.self) private var engine
    @Query private var scenes: [BlasterScene]
    @Query private var kits: [Kit]

    @State private var file: RecordingsFile.Contents?
    @State private var plan: RecordingsImport?
    @State private var usesFile = false
    @State private var added: Int?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let error {
                    ContentUnavailableView("Could Not Open", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else if let added {
                    ContentUnavailableView {
                        Label(added == 0 ? "Recordings Updated" : added == 1 ? "1 Recording Added" : "\(added) Recordings Added",
                              systemImage: "checkmark.circle")
                    } description: {
                        Text("Tap a word on the board to hear it. To change what a word plays, use Record This Page in Tools.")
                    }
                } else if let file, let plan {
                    preview(file, plan)
                } else {
                    ProgressView("Loading recordings…")
                }
            }
            .navigationTitle("Recordings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(added == nil && canAdd ? "Cancel" : "Done") { onDismiss() }
                }
                if added == nil, canAdd, let plan {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(plan.fresh.isEmpty ? "Use These" : "Add") { added = plan.apply(useFile: usesFile) }
                    }
                }
            }
        }
        .task { await load() }
    }

    private var canAdd: Bool {
        guard let plan else { return false }
        return !plan.fresh.isEmpty || (usesFile && plan.keeping > 0)
    }

    private func preview(_ file: RecordingsFile.Contents, _ plan: RecordingsImport) -> some View {
        List {
            Section {
                LabeledContent("File", value: file.manifest.title)
                let people = Set(file.recordings.compactMap(\.entry.recordedBy)).sorted()
                if !people.isEmpty { LabeledContent("Recorded by", value: people.formatted(.list(type: .and))) }
                LabeledContent("Saved", value: file.manifest.saved.formatted(date: .abbreviated, time: .shortened))
            }
            Section {
                LabeledContent("New", value: plan.fresh.count, format: .number)
                if !plan.held.isEmpty { LabeledContent("Already here", value: plan.held.count, format: .number) }
                if !plan.unknown.isEmpty {
                    LabeledContent("Words not on this device", value: plan.unknown.count, format: .number)
                }
                if file.unreadable > 0 { LabeledContent("Couldn't be read", value: file.unreadable, format: .number) }
            } footer: {
                if !plan.unknown.isEmpty {
                    Text("Left out: \(plan.unknown.prefix(8).formatted(.list(type: .and)))\(plan.unknown.count > 8 ? "…" : ""). Add the board that has them, then open this file again.")
                }
            }
            if plan.keeping > 0 {
                Section {
                    Toggle("Use the recordings in this file", isOn: $usesFile)
                } footer: {
                    Text(plan.keeping == 1 ? "1 word plays something else now, and keeps it unless this is on. Nothing is deleted either way."
                         : "\(plan.keeping) words play something else now, and keep it unless this is on. Nothing is deleted either way.")
                }
            }
            if !plan.fresh.isEmpty {
                Section {
                    ForEach(Array(plan.fresh.enumerated()), id: \.offset) { _, recording in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(recording.entry.label)
                                Text(recording.entry.recorded.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { engine.preview(recording.data) } label: {
                                Image(systemName: "play.circle").font(.title2)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Play \(recording.entry.label)")
                        }
                    }
                } header: {
                    Text("New Recordings")
                } footer: {
                    Text(heard(plan.fresh))
                }
            }
        }
    }

    /// Where the new ones will be heard, a line per voice.
    private func heard(_ recordings: [SavedRecording]) -> String {
        var seen = Set<String>()
        return recordings.map(\.entry).filter { seen.insert("\($0.language)\u{1}\($0.voice)").inserted }.map { entry in
            guard !entry.voice.isEmpty else {
                return RecordingVoice(language: BoardLanguage.clipLanguage(entry.language), voice: "", origin: .universal).heard
            }
            let boards = scenes.filter { $0.speakingVoice(kits: kits) == entry.voice }
                .map { BlasterScene.copyRoot(of: $0.name) }.sorted()
            return boards.isEmpty
                ? String(localized: "Recorded for the voice \(entry.voice), which no board here uses yet. Kept, and heard once one does.",
                         comment: "Under recordings about to be added: where they will play.")
                : String(localized: "Heard on \(boards.formatted(.list(type: .and))).",
                         comment: "Under recordings about to be added: where they will play. The placeholder is a list of boards.")
        }.joined(separator: "\n")
    }

    private func load() async {
        guard file == nil, error == nil else { return }
        let url = url
        do {
            let contents = try await Task.detached {
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   size > BlasterSoundsFormat.maxFileSize { throw RecordingsFileError.tooLarge }
                return try RecordingsFile.read(Data(contentsOf: url))
            }.value
            plan = RecordingsImport(contents.recordings, context: modelContext)
            file = contents
        } catch {
            self.error = error.localizedDescription
        }
    }
}
