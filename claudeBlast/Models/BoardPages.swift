// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  BoardPages.swift
//  claudeBlast
//
//  Every page a board opens, wherever the page lives: its own, BlasterAI 60's
//  behind row 1 and the folders, and boards mounted on it. A copied board
//  stores little more than its Home, so its own pages are not the board.
//

import Foundation
import SwiftData

@MainActor
struct BoardPages {
    struct Page: Identifiable {
        /// The key the board opens it with (`SystemLinks.destination`).
        let id: String
        let page: PageSpec
        /// The board whose voice its words speak in: a mounted board's for its
        /// own pages, this board's for everything else.
        let owner: BlasterScene
        /// On the board itself, not borrowed.
        let isOwn: Bool
        /// Our keyboards, whose keys are not cells.
        var isKeyboard: Bool {
            (owner.isDefault || TileToken.systemPageKey(id) != nil) && KeyboardLayout.forPage(id) != nil
        }
    }

    let board: BlasterScene
    /// The board's own pages first, then the rest in the order they are reached.
    let pages: [Page]
    /// Row 1's cells.
    let row: [TileEntry]

    init(_ board: BlasterScene, scenes: [BlasterScene]) {
        self.board = board
        let levels = BoardLevels(scene: board, system: scenes.first(where: \.isDefault),
                                 templates: scenes.filter(\.isTemplate))
        let own = board.visiblePages, system = levels.systemPages
        let copies = Dictionary(own.filter(\.isShadow).map { ($0.shadows, $0.key) }, uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(scenes.map { ($0.sceneID, $0) }, uniquingKeysWith: { first, _ in first })
        row = BoardChrome.inherits(board) ? (board.ownRow?.tiles ?? levels.inheritedNavBar ?? []) : []

        func destination(_ link: String, from page: String) -> String {
            let key = SystemLinks.destination(of: link, fromPage: page, homePageKey: board.homePageKey,
                                              systemHomePageKey: levels.systemHomePageKey,
                                              systemIsActive: board.isDefault, shadowed: Set(copies.keys))
            // The board's copy of our page is the page it opens.
            return TileToken.systemPageKey(key).flatMap { copies[$0] } ?? key
        }

        var queue = own.map(\.key) + row.map(\.link).filter { !$0.isEmpty }.map { destination($0, from: board.homePageKey) }
        if BoardChrome.inherits(board), !board.isDefault {
            queue += BoardChrome.systemPageKeys(of: board, inherited: levels.inheritedNavBar)
                .map { destination(TileToken.systemLink(to: $0), from: board.homePageKey) }
        }
        var seen = Set<String>()
        var found: [Page] = []
        var next = 0
        while next < queue.count {
            let key = queue[next]
            next += 1
            guard seen.insert(key).inserted,
                  let page = SystemLinks.page(forKey: key, scenePages: own, systemPages: system,
                                              mountedPages: { byID[$0]?.visiblePages }) else { continue }
            let mounted = TileToken.scenePageKey(key).flatMap { byID[$0.sceneID] }
            found.append(Page(id: key, page: page, owner: mounted ?? board,
                              isOwn: mounted == nil && TileToken.systemPageKey(key) == nil))
            queue += page.tiles.map(\.link).filter { !$0.isEmpty }.map { destination($0, from: key) }
        }
        pages = found
    }

    /// The takes these pages can play, each once, under the first page that
    /// has its word.
    static func recordings(on pages: [Page], row: [TileEntry] = [], board: BlasterScene, kits: [Kit],
                           recordedVoice: String, context: ModelContext) -> [SavedRecording] {
        let takes = Dictionary(grouping: TileAudioVariant.allTakes(context: context)) { $0.tileKey }
        guard !takes.isEmpty else { return [] }
        let words = Dictionary(((try? context.fetch(FetchDescriptor<TileModel>())) ?? []).map { ($0.key, $0) },
                               uniquingKeysWith: { first, _ in first })
        let labels = KitLabels(kits: kits)
        var seen = Set<PersistentIdentifier>()
        var out: [SavedRecording] = []
        func gather(_ tiles: [TileEntry], owner: BlasterScene, page: String?) {
            let language = BoardLanguage.clipLanguage(owner.languageRaw)
            // Everything `TileAudioVariant.playing` may reach for.
            let voices: Set<String> = [owner.speakingVoice(kits: kits), recordedVoice, ""]
            for entry in labels.stamping(tiles, board: owner) where !entry.isSpacer {
                let mine = (takes[entry.key] ?? []).filter { $0.languageRaw == language && voices.contains($0.voice) }
                for take in mine.sorted(by: { $0.recorded < $1.recorded }) where seen.insert(take.persistentModelID).inserted {
                    out.append(SavedRecording(take, label: words[entry.key]?.name(label: entry.shownLabel) ?? entry.key,
                                              page: page))
                }
            }
        }
        for page in pages { gather(page.page.tiles, owner: page.owner, page: page.page.key) }
        gather(row, owner: board, page: nil)
        return out
    }

    func recordings(kits: [Kit], recordedVoice: String, context: ModelContext) -> [SavedRecording] {
        Self.recordings(on: pages, row: row, board: board, kits: kits, recordedVoice: recordedVoice, context: context)
    }
}
