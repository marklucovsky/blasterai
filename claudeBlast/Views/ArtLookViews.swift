// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  ArtLookViews.swift
//  claudeBlast
//
//  Choosing the picture look a cell or a page draws from, and choosing a
//  picture by look. docs/design-language-art.md.
//

import SwiftData
import SwiftUI

/// Where an inherited look comes from, for the row that shows it.
enum ArtLookSource {
    case board, page
    var label: String {
        switch self {
        case .board: String(localized: "from board")
        case .page: String(localized: "from page")
        }
    }
}

/// A "Pictures" row: the look in force, where it comes from, and a list to
/// change it. `selection` is the level's own value (nil inherits).
struct ArtLookRow: View {
    @Binding var selection: String?
    /// What nil works out to, and where that comes from.
    let inherited: String
    let inheritedFrom: ArtLookSource
    /// The level this row sets, for its own label ("this cell", "this page").
    let levelName: String

    var body: some View {
        NavigationLink {
            ArtLookPickerList(selection: $selection, inherited: inherited,
                              inheritedFrom: inheritedFrom, levelName: levelName)
        } label: {
            LabeledContent("Pictures") {
                if let selection {
                    Text("\(BoardLanguage.lookName(selection)) (\(levelName))")
                } else {
                    Text("\(BoardLanguage.lookName(inherited)) (\(inheritedFrom.label))")
                }
            }
        }
    }
}

/// Inherit, Universal, each look the device has pictures for, or one typed.
struct ArtLookPickerList: View {
    @Binding var selection: String?
    let inherited: String
    let inheritedFrom: ArtLookSource
    let levelName: String

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var other = ""

    var body: some View {
        let held = TileArtVariant.looks(context: modelContext)
        let looks = held + [selection, inherited].compactMap { $0 }
            .filter { !$0.isEmpty && !held.contains($0) }
        List {
            Section {
                choice(nil, title: "\(BoardLanguage.lookName(inherited)) (\(inheritedFrom.label))")
            } footer: {
                Text("Follows the page or board.")
            }
            Section {
                choice("", title: BoardLanguage.lookName(""))
                ForEach(Array(Set(looks)).sorted(), id: \.self) { look in
                    choice(look, title: BoardLanguage.lookName(look))
                }
            } header: {
                Text("Only \(levelName)")
            } footer: {
                Text("Universal pictures are the ones every board has. A regional look shows "
                     + "its own picture where it has one and the universal picture elsewhere.")
            }
            Section("Other look") {
                HStack {
                    TextField("Region, e.g. JP or JP-HKD", text: $other)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Button("Use") {
                        selection = BoardLanguage.normalizedLook(other)
                        dismiss()
                    }
                    .disabled(BoardLanguage.normalizedLook(other) == nil)
                }
            }
        }
        .navigationTitle("Pictures")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choice(_ value: String?, title: String) -> some View {
        Button {
            selection = value
            dismiss()
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if selection == value { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
    }
}

/// "Use Existing Art" for a cell: every word's picture in every look, the
/// cell's own word included, with a look filter. Hands back the word and the
/// look picked.
struct LookArtChooser: View {
    let ownKey: String
    /// The look the cell shows now.
    let ownLook: String
    let onPick: (TileModel, String) -> Void

    @Query(sort: \TileModel.key) private var allTiles: [TileModel]
    @Environment(\.modelContext) private var modelContext
    @Environment(TileImageResolver.self) private var resolver
    @State private var query = ""
    /// Nil all looks; `""` universal.
    @State private var filter: String?
    @State private var looksByKey: [String: Set<String>] = [:]

    var body: some View {
        let offered = WordChoice.candidates(allTiles, rules: .init())
        let searched = WordChoice.filter(offered, query: query, wordClass: nil)
        let choices = WordChoice.lookChoices(searched, looksByKey: looksByKey,
                                             ownKey: ownKey, ownLook: ownLook, filter: filter)
        let lookup = Dictionary(offered.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let looks = Set(looksByKey.values.flatMap { $0 }).sorted()
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 10)], spacing: 10) {
                ForEach(choices) { choice in
                    if let tile = lookup[choice.key] { cell(tile, look: choice.look) }
                }
            }
            .padding()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !looks.isEmpty {
                Picker("Look", selection: $filter) {
                    Text("All").tag(String?.none)
                    Text(BoardLanguage.lookName("")).tag(String?.some(""))
                    ForEach(looks, id: \.self) { Text(BoardLanguage.lookName($0)).tag(String?.some($0)) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(.bar)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search all words")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .overlay {
            if choices.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .onAppear {
            var sets = [resolver.activeSet]
            if resolver.activeSet != ImageSetID.universalBackfill { sets.append(ImageSetID.universalBackfill) }
            looksByKey = TileArtVariant.looksByKey(in: sets, context: modelContext)
        }
    }

    private func cell(_ tile: TileModel, look: String) -> some View {
        Button { onPick(tile, look) } label: {
            VStack(spacing: 4) {
                TileImageView(key: tile.key, wordClass: tile.wordClass)
                    .environment(\.artLook, look)
                    .frame(width: 80, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                Text(tile.displayName)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                // Only where a word is offered in more than one look.
                if looksByKey[tile.artKey]?.isEmpty == false {
                    Text(BoardLanguage.lookName(look))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(tile.displayName), \(BoardLanguage.lookName(look))")
    }
}
