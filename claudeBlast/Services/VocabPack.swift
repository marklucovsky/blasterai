// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky

import SwiftData
import Foundation

/// A vocabulary pack: a named, installable set of words that EXTENDS the base
/// vocabulary. A pack is pure vocab — words only; its art ships as ordinary set
/// assets (p3d_/cls_), so an installed pack word is a first-class multi-set tile.
/// (For now system packs are bundled; a portable "carry-your-own-art" form is a
/// later swap behind this same abstraction.)
struct VocabPackWord: Codable, Hashable {
    let key: String
    let wordClass: String
    let displayName: String
}

struct VocabPack: Identifiable, Decodable, Hashable {
    /// Namespaced, globally-unique id, e.g. "packs.blasterai.app/space".
    let id: String
    let slug: String
    let displayName: String
    let version: String
    /// Slug for the pack's thematic cover image: Resources/packicon_<icon>.png.
    let icon: String
    let words: [VocabPackWord]
    /// Who wrote it, for a pack that arrived from outside the app. Absent for the
    /// bundled packs, which are first-party — decoded with `decodeIfPresent`, so
    /// the shipped JSON needs no new field.
    ///
    /// Vocabulary a stranger sent deserves the same provenance a shared scene
    /// gets: a caregiver choosing what to build a page from should be able to see
    /// where the words came from without leaving the picker.
    var authorName: String? = nil

    /// Caregiver-facing provenance — "by Greta", or built-in.
    var attribution: String {
        guard let authorName, !authorName.isEmpty else { return "Built-in" }
        return "by \(authorName)"
    }
}

enum PackCatalog {
    private struct Entry: Decodable { let id, slug, displayName, version, file: String }

    /// All bundled system packs, decoded once from packs.json + pack_<slug>.json.
    static let all: [VocabPack] = {
        guard let url = Bundle.main.url(forResource: "packs", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return [] }
        return entries.compactMap { entry in
            guard let u = Bundle.main.url(forResource: entry.file, withExtension: "json"),
                  let d = try? Data(contentsOf: u) else { return nil }
            return try? JSONDecoder().decode(VocabPack.self, from: d)
        }
    }()

    static func pack(id: String) -> VocabPack? { all.first { $0.id == id } }

    /// Bundled packs **plus** the ones this family has been sent.
    ///
    /// `all` stays bundle-only because two callers genuinely mean "shipped with
    /// the app" — the AI example prompts reference bundled packs by id, and a
    /// received pack must never be mistaken for one of those. Everywhere a
    /// caregiver is choosing vocabulary to build with, they should see every pack
    /// they have, so those sites call this instead.
    static func available(in context: ModelContext) -> [VocabPack] {
        let received = ReceivedPack.all(in: context).map(\.asVocabPack)
        guard !received.isEmpty else { return all }
        // A received pack that shares an id with a bundled one is the same pack
        // arriving by a different road; the bundled copy wins, since its art is
        // in the binary.
        let bundledIDs = Set(all.map(\.id))
        return all + received.filter { !bundledIDs.contains($0.id) }
    }

    /// Image key for the pack's two-set thematic cover (p3d_packcover_<slug> /
    /// cls_packcover_<slug>). A page built from a pack aliases this on its
    /// page_link tile (via bundleImage) so the cover switches with the active set,
    /// exactly like a pack word.
    static func coverKey(for pack: VocabPack) -> String { "packcover_\(pack.slug)" }
}

enum PackInstaller {
    /// Insert any of the pack's words not already present as TileModels. Idempotent.
    /// Pack words are system vocab; `bundleImage == key` (default) so the bundled
    /// p3d_/cls_ art resolves and switches with the active set.
    @discardableResult
    static func install(_ pack: VocabPack, context: ModelContext, existing: [String: TileModel]) -> Int {
        var added = 0
        for w in pack.words {
            guard let tile = existing[w.key] else {
                let tile = TileModel(key: w.key, value: w.displayName, wordClass: w.wordClass)
                tile.isSystem = true
                context.insert(tile)
                added += 1
                continue
            }
            // Pack words shipped in Title Case ("Alien", "T-Rex") until build 6,
            // beside a lowercase core board. A system tile that differs from the
            // pack only in case takes the pack's spelling; anything that differs
            // by more than case was renamed on purpose and is left alone.
            // Name and Says move together while they agree (`TileModel.rename`).
            if tile.isSystem, tile.name != w.displayName,
               tile.name.lowercased() == w.displayName.lowercased() {
                tile.rename(to: w.displayName)
            }
        }
        return added
    }
}

// Note: page-tile production for packs / copied pages / class & key sets now
// lives in `CollectionSource` (Services/CollectionSource.swift).
