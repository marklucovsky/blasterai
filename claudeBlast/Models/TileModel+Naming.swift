// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileModel+Naming.swift
//  claudeBlast
//

import Foundation
import SwiftData

/// A word's **Name** and what it **Says** (#167; `docs/localization-impact.md` §12).
///
/// - `displayName` is the Name: what is written on the tile, the tray chip,
///   the printed board and in search.
/// - `value` is what it Says: what is spoken, and what the sentence prompt
///   reads. It follows the Name unless a caregiver sets it apart.
/// - `TileEntry.label` is one placement's Name, beating `displayName` on that
///   page wherever the word is shown.
/// - `key` is the concept id. It is never shown when a name exists and never
///   translated (§2).
///
/// Every reader goes through these instead of picking a field, which is how
/// the two fields came to disagree in the first place.
extension TileModel {

    /// What the word is called. Falls back to `value` for a record written
    /// before both fields were always set.
    var name: String { displayName.isEmpty ? value : displayName }

    /// True when what the word says follows its name, the normal state.
    var saysFollowsName: Bool { value == name }

    /// The name shown for this word on one placement: a placement label wins.
    func name(label: String?) -> String {
        guard let label, !label.trimmingCharacters(in: .whitespaces).isEmpty else { return name }
        return label
    }

    /// What is spoken for this word on one placement. A placement label is
    /// spoken too, unless the word's Says has been set apart from its name.
    func spoken(label: String?) -> String {
        saysFollowsName ? name(label: label) : value
    }

    /// Renames the word everywhere. Says follows unless it was set apart.
    /// Returns false, and changes nothing, for a blank name.
    @discardableResult
    func rename(to newName: String) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if saysFollowsName { value = trimmed }
        displayName = trimmed
        return true
    }

    /// Sets what the word says. Blank puts it back to following the name.
    func setSays(_ says: String) {
        let trimmed = says.trimmingCharacters(in: .whitespacesAndNewlines)
        value = trimmed.isEmpty ? name : trimmed
    }

    /// Deletes cached sentences that use `key`. Run after what a word says
    /// changes: a sentence built from the old spoken word is stale, and the
    /// cache is keyed on tile keys, so nothing else would notice.
    @MainActor
    static func evictCachedSentences(using key: String, in context: ModelContext) {
        guard let rows = try? context.fetch(FetchDescriptor<SentenceCache>()) else { return }
        for row in rows where row.tileKeys.contains(key) {
            context.delete(row)
        }
    }
}
