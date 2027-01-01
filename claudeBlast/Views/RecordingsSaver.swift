// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  RecordingsSaver.swift
//  claudeBlast
//
//  Save Recordings: makes the `.blastersounds` file and hands it to the share
//  sheet. docs/design-recorded-audio.md §15.
//

import SwiftUI
import SwiftData

@MainActor
@Observable
final class RecordingsSaver {
    var sharing: ExportedFile?
    var error: String?
    private(set) var isWorking = false
    private var work: Task<Void, Never>?

    /// `title` names the file: "Phrases recordings".
    func save(_ recordings: [SavedRecording], title: String) {
        guard !isWorking else { return }
        isWorking = true
        work = Task {
            defer { isWorking = false }
            do {
                // Off the main thread: a whole board is tens of megabytes.
                let making = Task.detached { try RecordingsFile.archive(recordings, title: title) }
                let data = try await withTaskCancellationHandler { try await making.value } onCancel: { making.cancel() }
                let name = title.sanitizedFilename
                sharing = try ExportedFile.write(data, named: "\(name.isEmpty ? "Recordings" : name).\(BlasterSoundsFormat.fileExtension)")
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func cancel() { work?.cancel() }
}

extension View {
    /// The share sheet and the alert for `saver`.
    func savesRecordings(_ saver: RecordingsSaver) -> some View {
        self
            .sheet(item: Binding(get: { saver.sharing }, set: { saver.sharing = $0 })) { ActivityView(items: [$0.url]) }
            .alert("Save Recordings", isPresented: Binding(get: { saver.error != nil }, set: { if !$0 { saver.error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saver.error ?? "")
            }
            .onDisappear { saver.cancel() }
    }
}

/// Settings' Save All Recordings: everything recorded on this device, on any
/// board or none. Shown once there is something to save.
struct SaveAllRecordingsRow: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var takes: [TileAudioVariant]
    @State private var saver = RecordingsSaver()

    init() {
        let prefix = TileAudioVariant.takePrefix
        _takes = Query(filter: #Predicate { $0.voiceKey.starts(with: prefix) })
    }

    var body: some View {
        if !takes.isEmpty {
            Button { saver.save(SavedRecording.all(context: modelContext), title: "All recordings") } label: {
                HStack {
                    Text("Save All Recordings…")
                    Spacer()
                    if saver.isWorking { ProgressView() } else {
                        Text(takes.count, format: .number).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(saver.isWorking)
            .savesRecordings(saver)
        }
    }
}
