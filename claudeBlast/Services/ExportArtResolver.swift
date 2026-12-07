// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  ExportArtResolver.swift
//  claudeBlast
//
//  The single place export asks "what art travels with this tile?".
//

import Foundation
import SwiftData
import UIKit

/// What art an export carries for each tile, chosen by where the file is going.
///
/// The two cases are genuinely different questions, which is why this is a
/// policy and not a boolean:
///
/// - `.storedBytes` answers *"what does the recipient not already have?"*. It is
///   for Blaster→Blaster transfer, where the recipient ships the same bundled art
///   in the same five sets. Embedding a system word's picture would add ~14 KB to
///   deliver a byte-identical file the recipient already has — a full scene grows
///   ~9 MB to say nothing. So system words carry nothing, and a custom word
///   carries **every** variant its author holds.
///
/// - `.rendered` answers *"what does this tile look like?"*, for artifacts that
///   leave the app entirely — a PDF, a PNG, an OBZ. There is no shared
///   vocabulary on the far side, so every tile resolves to a picture.
enum ExportArtPolicy: Equatable {
    /// Stored bytes, verbatim, only for tiles the recipient cannot resolve.
    case storedBytes
    /// Every tile resolved to a picture, in the given sets.
    case rendered(sets: [ImageSetID])
}

/// The stored art a single tile would contribute to a Blaster→Blaster export.
struct StoredTileArt {
    /// Canonical per-style art, one entry per (set, look) the author has art
    /// for. `look` is `""` for the universal picture.
    var variants: [(set: ImageSetID, look: String, data: Data)] = []
    /// The removable camera-photo override, which is set-independent.
    var photo: Data?

    var isEmpty: Bool { variants.isEmpty && photo == nil }
}

@MainActor
enum ExportArtResolver {

    // MARK: - Blaster → Blaster

    /// Stored art for the given keys, for the `.storedBytes` policy.
    ///
    /// A key appears in the result only if it contributes something. Whether a
    /// word is "custom" is decided by `TileModel.isSystem`, not by whether art
    /// happens to resolve: provenance is stable, while art coverage varies per
    /// set and would make an export's contents depend on the sender's current
    /// style.
    ///
    /// `look` is the board's (`BoardLanguage.look`). A custom word carries its
    /// universal pictures and that look's; a system word carries only that
    /// look's — the recipient has the universal ones bundled, and the local
    /// look is exactly what it lacks. Another look's pictures never travel on
    /// this board.
    ///
    /// `looksByKey` is the looks each word is drawn in on the board — a page
    /// or a cell may pin its own (`TileEntry.artLook`) — and overrides `look`
    /// for the words it names. A look smaller than a country brings its
    /// country's pictures too, which is what it falls back to.
    static func storedArt(for keys: [String],
                          tileLookup: [String: TileModel],
                          look: String = "",
                          looksByKey: [String: Set<String>] = [:],
                          context: ModelContext) -> [String: StoredTileArt] {
        let wanted = Set(keys)
        guard !wanted.isEmpty else { return [:] }

        var result: [String: StoredTileArt] = [:]

        // Photo overrides ride along for any tile that has one, system or not —
        // a caregiver who photographed their own kitchen table means it.
        for key in wanted {
            guard let tile = tileLookup[key] else { continue }
            var art = StoredTileArt()
            if tile.hasUserImage { art.photo = tile.userImageData }
            if !tile.isSystem { result[key] = art }
            else if art.photo != nil { result[key] = art }
        }

        // One fetch for all variants, filtered in memory: #Predicate cannot test
        // membership of a captured Set, and a per-key fetch would be N round
        // trips for a page that can hold 100+ tiles.
        let variants = (try? context.fetch(FetchDescriptor<TileArtVariant>())) ?? []
        for variant in variants where wanted.contains(variant.tileKey) {
            guard let tile = tileLookup[variant.tileKey] else { continue }
            let drawnIn = (looksByKey[variant.tileKey] ?? [look]).flatMap(BoardLanguage.lookChain)
            let ownLook = !variant.lookRaw.isEmpty && drawnIn.contains(variant.lookRaw)
            guard ownLook || (!tile.isSystem && variant.lookRaw.isEmpty) else { continue }
            guard !variant.imageData.isEmpty else { continue }
            result[variant.tileKey, default: StoredTileArt()]
                .variants.append((set: variant.imageSet, look: variant.lookRaw,
                                  data: variant.imageData))
        }

        // Deterministic order so the same scene exports byte-identically twice —
        // otherwise `importedContentHash` comparisons see phantom edits.
        for key in result.keys {
            result[key]?.variants.sort { ($0.set.rawValue, $0.look) < ($1.set.rawValue, $1.look) }
        }

        return result.filter { !$0.value.isEmpty }
    }

    // MARK: - Leaving the app

    /// Every installed set, for a "render all styles" export.
    static var allInstalledSets: [ImageSetID] {
        ImageSetCatalog.all.map(\.id)
    }

    /// A tile's picture in a specific set, with the same fallback chain the
    /// child's board uses. Nil only when the tile has no art anywhere.
    static func rendered(_ key: String,
                         in set: ImageSetID,
                         look: String? = nil,
                         resolver: TileImageResolver) -> UIImage? {
        resolver.resolved(key, in: set, look: look)
    }

    /// PNG bytes for a tile in a set. **The one place export produces PNG** —
    /// every Blaster→Blaster path ships the stored HEIC verbatim instead, and
    /// re-encoding there would inflate a scene roughly tenfold to deliver art the
    /// recipient already has.
    ///
    /// `onWhite` puts back the white the shipped art was cut off. A caregiver's
    /// picture export wants it (Photos and Word show a transparent PNG on
    /// black or grey); an OBF board does not, because the reader draws its own
    /// button colour behind the picture, as our board does.
    static func renderedPNG(_ key: String,
                            in set: ImageSetID,
                            look: String? = nil,
                            resolver: TileImageResolver,
                            onWhite: Bool) -> Data? {
        guard let image = rendered(key, in: set, look: look, resolver: resolver) else { return nil }
        return (onWhite ? image.flattenedOnWhite() : image).pngData()
    }
}
