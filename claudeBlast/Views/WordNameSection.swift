// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  WordNameSection.swift
//  claudeBlast
//

import SwiftData
import SwiftUI

/// Tile Settings' Name and Says (#167).
///
/// Three things a caregiver could mean by "the word" are kept visibly apart:
/// the **word id** (the key, which never changes), the **cell** (which word
/// sits here, changed by Edit Cell), and the **name** (what the word is
/// called, changed here). A name applies everywhere (`TileModel.displayName`)
/// or on this page only (`TileEntry.label`). What the word **says** follows
/// its name unless it is set apart. See `TileModel+Naming.swift`.
struct WordNameSection: View {
    @Bindable var tile: TileModel
    @Bindable var scene: BlasterScene
    let pageKey: String

    @Environment(\.modelContext) private var modelContext

    enum Scope: Hashable { case everywhere, thisPage }

    @State private var nameDraft = ""
    @State private var saysDraft = ""
    @State private var scope: Scope = .everywhere
    @State private var loaded = false

    private var entry: TileEntry? {
        scene.editablePage(pageKey)?.tiles.first { $0.key == tile.key }
    }

    private var placementLabel: String? {
        guard let label = entry?.label, !label.isEmpty else { return nil }
        return label
    }

    var body: some View {
        Section {
            TextField("Name", text: $nameDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(apply)
                .accessibilityLabel("Name")

            Picker("Applies to", selection: $scope) {
                Text("Everywhere").tag(Scope.everywhere)
                Text("This page").tag(Scope.thisPage)
            }
            .pickerStyle(.segmented)
            .onChange(of: scope) { apply() }

            DisclosureGroup("Says") {
                TextField("Same as name", text: $saysDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(apply)
                    .accessibilityLabel("Says")
                Text("What the voice says for this word. Leave it empty to say the name. Use it for a name the voice gets wrong.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Name")
        } footer: {
            Text(footer)
        }
        .onAppear(perform: load)
        .onDisappear(perform: apply)
    }

    private var footer: String {
        let where_ = scope == .everywhere
            ? "Renames the word on every page and board."
            : "Renames it on this page only; elsewhere it is still \u{201C}\(tile.name)\u{201D}."
        return "\(where_) Word id \u{201C}\(tile.key)\u{201D} never changes."
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let placementLabel {
            nameDraft = placementLabel
            scope = .thisPage
        } else {
            nameDraft = tile.name
            scope = .everywhere
        }
        saysDraft = tile.saysFollowsName ? "" : tile.value
    }

    /// Writes the drafts. Called on submit, on a scope change and when the
    /// sheet goes away, so nothing typed is lost and nothing half-typed is
    /// written while the field still has focus.
    private func apply() {
        guard loaded else { return }
        let name = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)

        switch scope {
        case .everywhere:
            if !name.isEmpty, name != tile.name { tile.rename(to: name) }
            if placementLabel != nil { setPlacementLabel(nil) }
        case .thisPage:
            // The word's own name on this page is no label at all.
            let label = (name.isEmpty || name == tile.name) ? nil : name
            if label != placementLabel { setPlacementLabel(label) }
        }

        let before = tile.value
        tile.setSays(saysDraft)
        if tile.value != before {
            TileModel.evictCachedSentences(using: tile.key, in: modelContext)
        }
        try? modelContext.save()
    }

    private func setPlacementLabel(_ label: String?) {
        guard scene.editablePage(pageKey)?.tiles.contains(where: { $0.key == tile.key }) == true
        else { return }
        scene.updatePage(pageKey) { page in
            guard let t = page.tiles.firstIndex(where: { $0.key == tile.key }) else { return }
            page.tiles[t].label = label
        }
    }
}
