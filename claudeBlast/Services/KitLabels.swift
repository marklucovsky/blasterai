// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  KitLabels.swift
//  claudeBlast
//
//  A word's label from the kits a board depends on
//  (docs/design-localization-packs.md, "Label resolution").
//

import Foundation
import SwiftData

/// The installed kits' label tables, ready to answer "what does this word
/// show on this board".
///
/// A label resolves: the cell's own label → the first of the board's kits
/// (in order) that is a language kit in the board's language and has one →
/// the word's own name. A kit in another language gives the board nothing
/// but its pictures: an English board with the Malawi look lists
/// `kit:ny-MW` and stays English.
///
/// A value, built once per kit list and cached by kit version, so a board
/// render never decodes a table.
struct KitLabels {
    struct Table {
        let kitID: String
        let language: String
        let table: KitLabelTable
    }

    private(set) var tables: [String: Table] = [:]

    init(tables: [Table] = []) {
        for t in tables { self.tables[t.kitID] = t }
    }

    /// The tables of every installed language kit.
    @MainActor
    init(kits: [Kit]) {
        self.init(tables: kits.compactMap { kit in
            guard kit.kind == .language, !kit.language.isEmpty else { return nil }
            return Table(kitID: kit.kitID, language: kit.language, table: KitLabels.decoded(kit))
        })
    }

    @MainActor
    static func load(context: ModelContext) -> KitLabels {
        KitLabels(kits: Kit.all(in: context))
    }

    var isEmpty: Bool { tables.isEmpty }

    /// The kits of `kitIDs`, in order, whose labels a board in `language` reads.
    private func reading(_ kitIDs: [String], language: String) -> [KitLabelTable] {
        let base = BoardLanguage.base(language)
        guard !base.isEmpty, !kitIDs.isEmpty else { return [] }
        return kitIDs.compactMap { id in
            guard let t = tables[id], BoardLanguage.base(t.language) == base else { return nil }
            return t.table
        }
    }

    /// The kit label for `key` on a board in `language` depending on `kitIDs`.
    func label(for key: String, kitIDs: [String], language: String) -> KitWordLabel? {
        for table in reading(kitIDs, language: language) {
            if let found = table.words[key], !found.label.isEmpty { return found }
        }
        return nil
    }

    /// The kit title for a page on that board.
    func title(for pageKey: String, kitIDs: [String], language: String) -> String? {
        for table in reading(kitIDs, language: language) {
            if let found = table.pages[pageKey], !found.isEmpty { return found }
        }
        return nil
    }

    /// Cells with their kit labels stamped (`TileEntry.kitLabel`), for a page
    /// of a board in `language` depending on `kitIDs`. A cell with its own
    /// label keeps it; the kit's is still stamped, and simply loses.
    func stamping(_ tiles: [TileEntry], kitIDs: [String], language: String) -> [TileEntry] {
        let tables = reading(kitIDs, language: language)
        guard !tables.isEmpty else { return tiles }
        return tiles.map { entry in
            guard !entry.isSpacer else { return entry }
            for table in tables {
                if let found = table.words[entry.key], !found.label.isEmpty {
                    var stamped = entry
                    stamped.kitLabel = found.label
                    stamped.kitSays = found.says
                    return stamped
                }
            }
            return entry
        }
    }

    /// Stamping for a whole board's own pages.
    func stamping(_ tiles: [TileEntry], board: BlasterScene) -> [TileEntry] {
        stamping(tiles, kitIDs: board.kitIDs, language: board.languageRaw)
    }

    /// A page's title on a board: its own custom name, else the kit's, else
    /// the default.
    func title(of page: PageSpec, kitIDs: [String], language: String) -> String {
        if page.hasCustomName { return page.title }
        return title(for: page.key, kitIDs: kitIDs, language: language) ?? page.title
    }

    /// Pages with their kit titles written in as display names, where the
    /// page has no custom name of its own. For readers that take `title`.
    func titled(_ pages: [PageSpec], board: BlasterScene) -> [PageSpec] {
        guard !board.kitIDs.isEmpty else { return pages }
        return pages.map { page in
            guard !page.hasCustomName,
                  let title = title(for: page.key, kitIDs: board.kitIDs, language: board.languageRaw)
            else { return page }
            var titled = page
            titled.displayName = title
            return titled
        }
    }

    // MARK: - Decode cache

    @MainActor private static var cache: [String: (stamp: String, table: KitLabelTable)] = [:]

    /// A kit's table, decoded once per version.
    @MainActor
    static func decoded(_ kit: Kit) -> KitLabelTable {
        let stamp = "\(kit.version)|\(kit.labelsData.count)|\(kit.installed.timeIntervalSince1970)"
        if let hit = cache[kit.kitID], hit.stamp == stamp { return hit.table }
        let table = kit.labels
        cache[kit.kitID] = (stamp, table)
        return table
    }
}
