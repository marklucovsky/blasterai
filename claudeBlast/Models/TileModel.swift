// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileModel.swift
//  claudeBlast
//

import SwiftData
import SwiftUI
import Foundation

@Model
final class TileModel: Identifiable {
    var id: String = UUID().uuidString
    var created: Date = Date.now

    // Display
    var displayName: String = ""
    var bundleImage: String = ""
    /// Removable camera-photo override that sits on top of the canonical art
    /// (`TileArtVariant`). **Empty means "no override"** — it is deliberately not
    /// `Data?`: CloudKit stores no nulls, so a nil-valued optional is never
    /// written and its field would never materialize in the schema. See the
    /// no-optionals rule on `BlasterSchemaV1`.
    var userImageData: Data = Data()

    // Value
    var value: String = ""
    var key: String = ""
    var wordClass: String = ""

    /// Part of speech, when something knows better than the bundled table and the
    /// derivation — a therapist's correction, or a classifier run at word-add
    /// time. **Empty means "nobody has said"**, which is the normal state: v1
    /// writes this nowhere and resolves through `resolvedPartOfSpeech` instead.
    ///
    /// ## Why the field exists before a writer does
    ///
    /// Part of speech drives tile color (`TileColorResolver`), and color is the
    /// one thing on a board a therapist teaches against. They will disagree with
    /// us about a word — `more` as a verb rather than a determiner is the obvious
    /// one — and a correction has to stick, on every device.
    ///
    /// `PartOfSpeechIndex` alone cannot hold that. Its table is a bundled file, so
    /// it cannot learn; its in-memory layer dies at relaunch and never syncs, so
    /// the same word would render orange on the iPad and gray on the iPhone.
    /// Only a stored, synced property answers it.
    ///
    /// Taken as **schema insurance** on the S3 3A precedent (`languageRaw`,
    /// `brownsStageRaw`): a synced property can be added before CloudKit
    /// promotion and never after, so the choice is now or never. Shipping it
    /// empty costs one defaulted String; not shipping it makes derivation
    /// permanent. See `docs/final-countdown-plan.md` § Session 5.
    ///
    /// String-backed with a typed accessor, per the house rule — never a Codable
    /// enum attribute.
    var partOfSpeechRaw: String = ""

    /// Typed view of `partOfSpeechRaw`. Nil when nothing has been stored, which
    /// is not the same as "this word has no part of speech" — for that answer,
    /// ask `resolvedPartOfSpeech`.
    var storedPartOfSpeech: PartOfSpeech? {
        get { PartOfSpeech(rawValue: partOfSpeechRaw) }
        set { partOfSpeechRaw = newValue?.rawValue ?? "" }
    }

    /// True for tiles seeded from the bundled vocabulary (BootstrapLoader);
    /// false for caregiver-added words and tiles brought in by scene import.
    /// Lets authoring surfaces distinguish system vocabulary from extensions.
    /// Defaulted Bool so the schema migrates cleanly under CloudKit (same
    /// shape as `ChildProfile.isSystem`).
    var isSystem: Bool = false

    /// Who brought this word: the `sceneID` of the board that imported it,
    /// `pack:<id>` for a received pack, or empty for a word made or edited on
    /// this device (and every word stored before the field existed). Same
    /// encoding as `TileArtVariant.sourceID`. It is what lets deleting a board
    /// take the words only that board brought (`Footprint`) — and an edit here
    /// clears it (`markLocal()`), so a word the caregiver touched is never
    /// removed. Bundled words are `isSystem` and never stamped.
    /// Added after promotion: deploy to Production first.
    /// docs/design-on-device-artifacts.md.
    var sourceID: String = ""

    /// An edit on this device makes the word local: no board or pack removes it.
    func markLocal() { if !sourceID.isEmpty { sourceID = "" } }

    /// Reversible retirement (hide) — the default removal path for a word a
    /// caregiver no longer wants surfaced (e.g. a term a school disallows). A
    /// retired tile is hidden from pickers/grids and must not be added to new
    /// pages, but the record survives so CloudKit sync stays additive and history
    /// (`LoggedUtterance.tileKeys`, `MetricEvent`) can still render it. Un-retiring
    /// restores it. Hard delete remains a separate, explicit destructive path.
    /// Retiring for safety also purges the word's cached sentences
    /// (`SentenceCacheManager.invalidate(containingTileKey:)`) so a later un-retire
    /// can't resurrect a stale sentence. Defaulted Bool → clean CloudKit migration.
    var isRetired: Bool = false

    /// Why this tile was hidden, when it was hidden automatically — e.g. the
    /// moderation gate's reason ("not appropriate for a young board"). Nil for
    /// caregiver-initiated hides. Surfaced in the Vocab manager so a caregiver can
    /// see the record of what was auto-blocked (and restore a false positive).
    /// **Empty means "no recorded reason"** (a caregiver-initiated hide) — not
    /// optional, per the no-optionals rule on `BlasterSchemaV1`.
    var retiredReason: String = ""

    /// Set when the moderation review FLAGGED this word (added via Add-Tiles,
    /// where there's no Accept gate) — the caregiver must keep or remove it. Like
    /// a blocked (`isRetired`) word, a `needsReview` word is INVISIBLE in running
    /// scenes until the caregiver resolves it; the page editor shows it 🟡 and the
    /// scene's page list surfaces the count. Cleared on Keep; retired (hidden) on
    /// Hide — never hard-deleted. Defaulted Bool → clean CloudKit migration.
    var needsReview: Bool = false

    /// The single named safety invariant: a tile is invisible to the child in a
    /// running scene when it's retired (hidden) OR still awaiting the caregiver's
    /// keep/hide decision. Every child-facing surface must honor this.
    var isHiddenFromChild: Bool { isRetired || needsReview }

    // MARK: - Review-state transitions
    // Centralized so the review surfaces (Vocab manager, page editor, Add-Tiles
    // audit) can't diverge on which flags a transition touches. Callers that hide
    // for safety also purge the word's cached sentences and save the context.

    /// Retire (hide) the word — reversible. `reason` records an automatic
    /// (moderation) hide; empty for a caregiver-initiated one.
    func retire(reason: String = "") {
        isRetired = true
        retiredReason = reason
        needsReview = false
    }

    /// Un-hide a retired word.
    func restore() {
        isRetired = false
        retiredReason = ""
    }

    /// Resolve review as approved — the word is clean and visible to the child again.
    func approveReview() {
        needsReview = false
        isRetired = false
        retiredReason = ""
    }

    /// Flag the word for caregiver review (hidden from the child until resolved).
    ///
    /// Deliberately does **not** clear `isRetired`: a moderation result should
    /// not quietly un-hide a word a caregiver already hid. That means a tile can
    /// hold both states, and **retired is the one that shows** — every reader
    /// must treat the pair as retired-wins-then-flagged, never count them
    /// independently, or a surface will report a flagged tile that no badge
    /// anywhere will draw.
    func flagForReview() {
        needsReview = true
    }

    /// Structural chrome rather than vocabulary — a page link, or a navigation
    /// tile like home / next page.
    ///
    /// These are tiles, but they are not *words*: they mean something only
    /// inside the scene whose pages they point at, and they are already excluded
    /// from every AI vocabulary prompt and from page copying
    /// (`CollectionSource.copyableTiles`). Anything that treats a page's tiles as
    /// a word list has to exclude them too, or "body health" leaves as a piece of
    /// vocabulary and gets moderated as one.
    var isStructuralChrome: Bool {
        wordClass == PageLink.wordClass || wordClass == "navigation"
    }

    /// The key this tile's canonical art is stored and looked up under.
    ///
    /// **Art belongs to the picture, not to the tile.** `bundleImage` is where a
    /// tile's picture lives, and when it differs from `key` it is because several
    /// tiles deliberately share one picture — a page cover aliasing
    /// `packcover_farm`, a pronoun borrowing `he`. Art keyed to the picture is
    /// therefore shared by everything that points at it, which is the intent.
    ///
    /// This exists because writes and reads had drifted apart. Every read went
    /// through the alias (`hasArt(for: tile.bundleImage)`), every
    /// `TileArtVariant.upsert` went through `tile.key`, and for an aliased tile
    /// those are different strings — so generated art landed somewhere nothing
    /// ever looked. A page cover reported "needs art" forever, and generating
    /// again just wrote another unread row.
    var artKey: String { bundleImage.isEmpty ? key : bundleImage }

    /// True when a caregiver photo override is present. Prefer this over
    /// comparing `userImageData` to nil — it is no longer optional.
    var hasUserImage: Bool { !userImageData.isEmpty }

    var userImage: UIImage? {
        guard hasUserImage else { return nil }
        return UIImage(data: userImageData)
    }

    /// Canonical tile key from arbitrary text: lowercased, trimmed, with internal
    /// whitespace collapsed to underscores. The key is the asset/reference id, so
    /// it must be stable and space-free; the human label lives in `displayName`.
    /// A language-tagged word typed `ny:cow` (or `ny: cow`) is stored `ny-cow`
    /// (`ConceptKey`).
    static func normalizeKey(_ raw: String) -> String {
        let joined = raw.lowercased()
            .replacingOccurrences(of: #"\s*:\s*"#, with: ":", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: "_")
        return ConceptKey.stored(joined)
    }

    convenience init(key: String, wordClass: String) {
        let normalizedKey = TileModel.normalizeKey(key)
        let normalizedValue = normalizedKey
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(key: normalizedKey, value: normalizedValue, wordClass: wordClass)
    }

    init(key: String, value: String, wordClass: String) {
        self.displayName = value
        self.value = value
        self.key = key
        self.bundleImage = key
        self.wordClass = wordClass
    }

    convenience init(from codable: TileModelCodable) {
        self.init(key: TileModel.normalizeKey(codable.key),
                  value: codable.resolvedLabel, wordClass: codable.wordClass)
        if let alias = codable.bundleImage, !alias.isEmpty {
            bundleImage = alias
        }
    }
}
