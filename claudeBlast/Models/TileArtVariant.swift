// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileArtVariant.swift
//  claudeBlast
//
//  Canonical per-style art for a CUSTOM tile (AI-generated or pack-delivered).
//  System vocabulary uses bundled p3d_/cls_ art; a custom word stores one
//  variant per style here — so it's a full vocabulary member whose art syncs via
//  CloudKit (externalStorage → CKAsset) and follows the child across devices.
//
//  This is the word's *canonical* art. The removable camera-photo override lives
//  separately on `TileModel.userImageData` and sits on top (nil → revert here).
//

import Foundation
import SwiftData

@Model
final class TileArtVariant {
    var tileKey: String = ""
    var imageSetRaw: String = ""
    @Attribute(.externalStorage) var imageData: Data = Data()
    /// Last write, not first — `upsert` re-stamps this on an existing variant
    /// when art is regenerated or refined. Named `modified` because that's what
    /// it means; it was `created` before the pre-promotion schema audit.
    var modified: Date = Date.now
    /// Where this picture came from: the `sceneID` of the board that brought
    /// it, `pack:<id>` for a pack, or empty for art made on this device (and for
    /// everything stored before the field existed).
    ///
    /// It is what lets an update to a board replace the pictures that board
    /// supplied — and only those. Any edit here (`upsert` with no source)
    /// clears it, so a picture the caregiver touched is never replaced
    /// without asking. Added after promotion: deploy to Production first.
    var sourceID: String = ""

    /// The stored id as-is — NOT resolved against the catalog.
    ///
    /// A variant generated for an installed set must keep pointing at that set on
    /// a build that has never heard of it, so the art reappears when the set is
    /// installed again. Substituting the default here would quietly re-file a
    /// caregiver's generated art under the wrong set, permanently.
    var imageSet: ImageSetID { ImageSetID(imageSetRaw) }

    init(tileKey: String, imageSet: ImageSetID, imageData: Data) {
        self.tileKey = tileKey
        self.imageSetRaw = imageSet.rawValue
        self.imageData = imageData
        self.modified = .now
    }
}

extension TileArtVariant {
    /// Replace (or create) the variant for `tileKey` + `imageSet`. Idempotent —
    /// one variant per (key, set). Caller saves + invalidates the resolver.
    ///
    /// `source` stamps `sourceID`. Leave it empty for anything made on this
    /// device: that marks the picture as the caregiver's own.
    @discardableResult
    static func upsert(tileKey: String, imageSet: ImageSetID,
                       imageData: Data, source: String = "",
                       context: ModelContext) -> TileArtVariant {
        let raw = imageSet.rawValue
        let descriptor = FetchDescriptor<TileArtVariant>(
            predicate: #Predicate { $0.tileKey == tileKey && $0.imageSetRaw == raw }
        )
        if let existing = try? context.fetch(descriptor).first {
            existing.imageData = imageData
            existing.modified = .now
            existing.sourceID = source
            return existing
        }
        let variant = TileArtVariant(tileKey: tileKey, imageSet: imageSet, imageData: imageData)
        variant.sourceID = source
        context.insert(variant)
        return variant
    }

    /// What an import does with one incoming picture, given what this device
    /// holds for the same (picture, set).
    enum ImportAction: Equatable {
        /// Nothing held: fill the gap.
        case fill
        /// Held, supplied by the same board or pack, and changed: the update
        /// replaces it without asking.
        case update
        /// Held, the same bytes: nothing to write, though an unattributed copy
        /// is adopted by `source` so its later updates flow.
        case same
        /// Held, different, and not this source's: the caregiver's own, another
        /// board's, or from before sources were recorded. Replaced only with
        /// consent.
        case differs
    }

    static func importAction(held: TileArtVariant?, incoming: Data, source: String) -> ImportAction {
        guard let held else { return .fill }
        if held.imageData == incoming { return .same }
        return !source.isEmpty && held.sourceID == source ? .update : .differs
    }
}
