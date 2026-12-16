// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  KitsView.swift
//  claudeBlast
//
//  Settings → Boards and Vocabulary → Kits, and the `.blasterkit` import
//  sheet (docs/design-localization-packs.md).
//

import SwiftUI
import SwiftData

/// The installed kits, with what each brought and what depends on it.
struct KitsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(TileImageResolver.self) private var resolver
    @Query(sort: \Kit.name) private var kits: [Kit]

    @State private var toUninstall: Kit?
    @State private var uninstallSummary = ""
    @State private var error: String?

    var body: some View {
        List {
            if kits.isEmpty {
                Section {
                    Text("No kits installed.")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("A language kit brings a language's labels, pictures, sounds and boards. A look kit brings pictures for one look. Open a .blasterkit file to install one.")
                }
            }
            ForEach(kits) { kit in
                Section {
                    kitRows(kit)
                    Button("Uninstall", role: .destructive) { confirmUninstall(kit) }
                } header: {
                    Text(kit.name.isEmpty ? kit.kitID : kit.name)
                }
            }
        }
        .navigationTitle("Kits")
        .alert(toUninstall.map { "Uninstall \u{201C}\($0.name)\u{201D}?" } ?? "",
               isPresented: Binding(get: { toUninstall != nil }, set: { if !$0 { toUninstall = nil } }),
               presenting: toUninstall) { kit in
            Button("Uninstall", role: .destructive) { uninstall(kit) }
            Button("Cancel", role: .cancel) { toUninstall = nil }
        } message: { _ in
            Text(uninstallSummary)
        }
        .alert("Could Not Uninstall", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private func kitRows(_ kit: Kit) -> some View {
        LabeledContent("Kind", value: kit.kind == .language ? "Language" : "Look")
        LabeledContent("Version", value: kit.version)
        if !kit.language.isEmpty {
            LabeledContent("Language", value: BoardLanguage.displayName(kit.language))
        }
        if !kit.look.isEmpty {
            LabeledContent("Look", value: BoardLanguage.lookName(kit.look))
        }
        if !kit.extends.isEmpty {
            LabeledContent("Builds On", value: kitName(kit.extends))
        }
        if kit.kind == .language {
            let labels = KitLabels.decoded(kit)
            LabeledContent("Labels", value: "\(labels.words.count)")
            if !kit.reviewed {
                Text("Placeholder labels, not yet reviewed by a native speaker.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        let dependents = KitInstaller.dependents(of: kit.kitID, context: modelContext)
        if !dependents.boards.isEmpty {
            LabeledContent("Boards Using It", value: dependents.boards.map(\.name).joined(separator: ", "))
        }
    }

    private func kitName(_ kitID: String) -> String {
        kits.first { $0.kitID == kitID }.map(\.name) ?? "\(kitID) (not installed)"
    }

    private func confirmUninstall(_ kit: Kit) {
        let (boards, rows) = KitInstaller.uninstallPlan(kit.kitID, context: modelContext)
        let dependents = KitInstaller.dependents(of: kit.kitID, context: modelContext)
        var lines: [String] = []
        if !boards.isEmpty {
            lines.append("Removes its board\(boards.count == 1 ? "" : "s"): \(boards.map(\.name).joined(separator: ", ")).")
        }
        if !rows.isEmpty { lines.append("Removes \(rows.summary).") }
        if !dependents.boards.isEmpty {
            let n = dependents.boards.count
            lines.append("\(n) board\(n == 1 ? " depends" : "s depend") on it and will not work correctly: \(dependents.boards.map(\.name).joined(separator: ", ")). Their labels go back to English, pictures to universal, and sound to speech.")
        }
        if !dependents.kits.isEmpty {
            lines.append("Built on by: \(dependents.kits.map(\.name).joined(separator: ", ")).")
        }
        uninstallSummary = lines.joined(separator: "\n\n")
        toUninstall = kit
    }

    private func uninstall(_ kit: Kit) {
        do {
            try KitInstaller.uninstall(kit.kitID, context: modelContext)
            resolver.invalidateSyncedArt()
        } catch {
            self.error = error.localizedDescription
        }
        toUninstall = nil
    }
}

/// Confirm-before-install for a `.blasterkit` file.
struct KitImportSheet: View {
    let url: URL
    let onDismiss: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(TileImageResolver.self) private var resolver

    @State private var file: ExportableKit?
    @State private var standing: KitInstaller.Standing = .new
    @State private var error: String?
    @State private var result: KitInstaller.Result?

    var body: some View {
        NavigationStack {
            Group {
                if let error {
                    ContentUnavailableView("Could Not Install", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else if let result {
                    resultView(result)
                } else if let file {
                    preview(file)
                } else {
                    ProgressView("Loading kit…")
                }
            }
            .navigationTitle("Install Kit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? "Cancel" : "Done") { onDismiss() }
                }
                if let file, result == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(actionTitle) { install(file) }
                            .disabled(isOlder)
                    }
                }
            }
        }
        .task { load() }
    }

    private var isOlder: Bool {
        if case .older = standing { return true }
        return false
    }

    private var actionTitle: String {
        switch standing {
        case .new: "Install"
        case .update: "Update"
        case .same: "Reinstall"
        case .older: "Install"
        }
    }

    @ViewBuilder
    private func preview(_ file: ExportableKit) -> some View {
        let manifest = file.kit
        let tiles = file.tiles ?? []
        let pictures = tiles.reduce(0) { $0 + ($1.art?.count ?? 0) }
        let sounds = tiles.reduce(0) { $0 + ($1.audio?.count ?? 0) }
        List {
            switch standing {
            case .update(let from):
                Section { Label("Updates version \(from) to \(manifest.version).", systemImage: "arrow.up.circle") }
            case .same:
                Section { Label("This version is already installed. Reinstalling repairs it.", systemImage: "info.circle") }
            case .older(let installed):
                Section { Label("Version \(installed) is already installed, newer than this file.", systemImage: "exclamationmark.triangle") }
            case .new:
                EmptyView()
            }
            Section {
                LabeledContent("Kit", value: manifest.name)
                LabeledContent("Kind", value: manifest.kind == KitKind.look.rawValue ? "Look" : "Language")
                LabeledContent("Version", value: manifest.version)
                if let language = manifest.language, !language.isEmpty {
                    LabeledContent("Language", value: BoardLanguage.displayName(language))
                }
                if let look = manifest.look, !look.isEmpty {
                    LabeledContent("Look", value: BoardLanguage.lookName(look))
                }
                if let author = manifest.authorName, !author.isEmpty {
                    LabeledContent("From", value: author)
                }
            } footer: {
                if manifest.reviewed != true, manifest.kind == KitKind.language.rawValue {
                    Text("Placeholder labels, not yet reviewed by a native speaker.")
                }
            }
            Section("Brings") {
                if let labels = file.labels, !labels.isEmpty { LabeledContent("Labels", value: "\(labels.count)") }
                if pictures > 0 { LabeledContent("Pictures", value: "\(pictures)") }
                if sounds > 0 { LabeledContent("Sounds", value: "\(sounds)") }
                ForEach(file.boards ?? [], id: \.name) { board in
                    LabeledContent("Board", value: board.name)
                }
            }
        }
    }

    @ViewBuilder
    private func resultView(_ result: KitInstaller.Result) -> some View {
        List {
            Section {
                LabeledContent("Kit", value: result.kit.name)
                if result.newWords > 0 { LabeledContent("New words", value: "\(result.newWords)") }
                if result.pictures > 0 { LabeledContent("Pictures", value: "\(result.pictures)") }
                if result.sounds > 0 { LabeledContent("Sounds", value: "\(result.sounds)") }
                ForEach(result.boards, id: \.id) { board in
                    LabeledContent("Board", value: board.name)
                }
                if !result.removed.isEmpty {
                    LabeledContent("Removed", value: result.removed.summary)
                }
            } header: {
                Text(result.wasUpdate ? "Kit updated" : "Kit installed")
            } footer: {
                Text("Find it under Settings → Boards and Vocabulary → Kits. A board uses its labels when the board is in the kit's language and lists the kit.")
            }
        }
    }

    private func load() {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let decoded = try KitInstaller.decode(Data(contentsOf: url))
            standing = KitInstaller.standing(decoded, context: modelContext)
            file = decoded
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func install(_ file: ExportableKit) {
        do {
            result = try KitInstaller.install(file, context: modelContext)
            resolver.invalidateSyncedArt()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
