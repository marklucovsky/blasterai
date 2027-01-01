// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  PageRecording.swift
//  claudeBlast
//
//  The order Record This Page goes in: a page's words as the board shows
//  them, which count, and what comes next.
//  docs/design-recorded-audio.md §14.
//

import Foundation

struct PageRecording {
    /// What the board shows and speaks, in board order: these are counted and
    /// gone through one by one.
    let words: [TileEntry]
    /// Folders, and words not on the board now (concealed, above its level, or
    /// hidden in the vocabulary). Recordable one at a time.
    let others: [TileEntry]
    /// Words picked in the page editor. Picking is asking for them: folders
    /// and hidden words count, and recorded ones are not passed over.
    let isSelection: Bool

    /// A word is one row however many cells it has: a recording belongs to the
    /// word. A cell whose word this device lacks is left out.
    init(tiles: [TileEntry], vocabulary: [String: TileModel], isSelection: Bool = false) {
        self.isSelection = isSelection
        func counts(_ entry: TileEntry) -> Bool {
            if isSelection { return true }
            let isFolder = !entry.link.isEmpty && !entry.isAudible
            return !isFolder && !entry.isConcealed && vocabulary[entry.key]?.isHiddenFromChild == false
        }
        let cells = tiles.filter { !$0.isSpacer && vocabulary[$0.key] != nil }
        var seen = Set<String>()
        words = cells.filter { counts($0) && seen.insert($0.key).inserted }
        others = cells.filter { seen.insert($0.key).inserted }
    }

    func recordedCount(_ recorded: Set<String>) -> Int {
        words.count { recorded.contains($0.key) }
    }

    /// Where Start and Continue begin: the first word with no recording. A
    /// selection that is all recorded begins again at its first.
    func start(recorded: Set<String>) -> String? {
        (words.first { !recorded.contains($0.key) } ?? (isSelection ? words.first : nil))?.key
    }

    /// The word after `key`, passing over recorded ones on a page.
    func next(after key: String, recorded: Set<String>) -> String? {
        guard let index = words.firstIndex(where: { $0.key == key }) else { return nil }
        return words[(index + 1)...].first { isSelection || !recorded.contains($0.key) }?.key
    }

    /// The word before `key`, recorded or not: Back is for another try.
    func previous(before key: String) -> String? {
        guard let index = words.firstIndex(where: { $0.key == key }), index > 0 else { return nil }
        return words[index - 1].key
    }

    func position(of key: String) -> Int? {
        words.firstIndex { $0.key == key }.map { $0 + 1 }
    }
}
