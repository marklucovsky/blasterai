// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  PageSpec.swift
//  claudeBlast
//
//  Codable inline page + tile types that will replace the PageModel /
//  PageTileModel SwiftData entities. Stored as an array attribute on
//  BlasterScene; no relationships, no cross-scene sharing fragility.
//
//  This is the *materialized* form (post-DSL-expansion). The on-disk
//  JSON shape — which carries DSL commands like {"selectAll": "actions"} —
//  lives in SceneJSON.swift. The SceneImporter (TBD) converts SceneJSON
//  → [PageSpec] at bootstrap time.
//

import Foundation

/// A page within a scene. `key` is scene-scoped — two scenes can both have
/// a page keyed "home" with no global collision.
struct PageSpec: Codable, Hashable, Identifiable {
    var id: String { key }

    /// Scene-scoped identity. **Never changes**, including on rename.
    ///
    /// Far too much points at it for it to be editable: every `TileEntry.link`
    /// aiming here, `BlasterScene.homePageKey`, the page-link tile minted as
    /// `page_<key>`, TileScript navigation steps, `.obf` filenames on export,
    /// and `LoggedUtterance.pageKeys` — which is an immutable historical record
    /// and must never be rewritten to match a later rename. Renaming edits
    /// `displayName` instead, exactly as `BlasterScene` separates `name` from
    /// `systemSceneKey`.
    var key: String

    /// What a caregiver calls this page. **Empty means "derive from the key"**,
    /// which is the state every page starts in.
    ///
    /// Unique keys, non-unique names — deliberately. Two pages may both be
    /// called "Food"; the key keeps them apart, and forbidding it would only
    /// invite "Food " with a trailing space.
    ///
    /// Exists because people name pages before they know what a page is. By the
    /// time a caregiver understands the model well enough to want better names,
    /// the board is full of the guesses they made on day one — and until now
    /// there was no way to change them.
    var displayName: String

    var tiles: [TileEntry]

    /// The tile whose picture stands for this page wherever a folder opens it:
    /// any word of the vocabulary, or the page's own photo or AI art
    /// (`PageCover`). Empty until chosen; `PageCover.key` supplies the default.
    var cover: String = ""

    /// The BlasterAI 60 page this page stands in for (`actions`), or the
    /// template's (`template:random`), or empty for an ordinary page —
    /// copy-on-write.
    ///
    /// A scene that links into the core board does not copy it. When a
    /// caregiver edits one of its pages, that page alone is copied into the
    /// scene and marked here, and every `<system>:` link to it — the system
    /// row, folders, a trail through system pages — opens the copy instead
    /// (`SystemLinks.page(forKey:)`). Pages nobody edited keep following
    /// BlasterAI 60 as it is updated. Explicit rather than matched by key, so a
    /// scene that happens to have its own `actions` page shadows nothing.
    var shadows: String = ""

    /// Where a navigation bar sits on the board (`NavBarPlacement`). Read only
    /// on the reserved `<row>` page: the bar's owner decides, so a scene built
    /// on a template draws the template's bar where the template puts it.
    /// Nil is the top. Optional so the synthesized encoder leaves it out and
    /// no stored page's bytes, or content hash, change.
    var barPlacement: String? = nil

    /// The picture look this page's cells draw from (`TileArtVariant.lookRaw`,
    /// e.g. `MW`) unless a cell sets its own. Nil inherits the board's look;
    /// `""` pins the page to universal pictures. Optional so the synthesized
    /// encoder leaves it out and no stored page's bytes change.
    var artLook: String? = nil

    init(key: String, displayName: String = "", tiles: [TileEntry], cover: String = "",
         shadows: String = "", barPlacement: String? = nil, artLook: String? = nil) {
        self.key = key
        self.displayName = displayName
        self.tiles = tiles
        self.cover = cover
        self.shadows = shadows
        self.barPlacement = barPlacement
        self.artLook = artLook
    }

    /// True when this page stands in for a BlasterAI 60 page.
    var isShadow: Bool { !shadows.isEmpty }

    /// The name to show. The single resolution point — no surface should reach
    /// for `key` or `displayName` directly to label a page.
    var title: String {
        displayName.isEmpty ? PageNaming.displayName(key) : displayName
    }

    /// True when the caregiver has named this page rather than inheriting the
    /// key's title-cased form.
    var hasCustomName: Bool { !displayName.isEmpty }

    /// Hand-written for the same reason `TileEntry`'s is: Swift's synthesized
    /// decoder calls `decode` for a non-optional and throws on a missing key, so
    /// a scene file written before rename existed would fail to import.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        tiles = try container.decodeIfPresent([TileEntry].self, forKey: .tiles) ?? []
        cover = try container.decodeIfPresent(String.self, forKey: .cover) ?? ""
        shadows = try container.decodeIfPresent(String.self, forKey: .shadows) ?? ""
        barPlacement = try container.decodeIfPresent(String.self, forKey: .barPlacement)
        artLook = try container.decodeIfPresent(String.self, forKey: .artLook)
    }

    /// The JSON key is `look`, matching `ExportableTileArt.look`; the Swift
    /// name avoids `TileLook`, which is the tile style.
    private enum CodingKeys: String, CodingKey {
        case key, displayName, tiles, cover, shadows, barPlacement
        case artLook = "look"
    }
}

/// Reserved `TileEntry` keys and links. Angle brackets are not legal in a
/// vocabulary key (which is lowercase letters, digits and underscores), so a
/// token can never be mistaken for a word.
enum TileToken {
    /// A link that resolves to the active scene's `homePageKey` at navigation
    /// time, so a page can point Home without hardcoding which page that is.
    static let home = "<home>"

    /// Prefix for a deliberate gap. **Not a bare token**: every spacer carries a
    /// unique suffix.
    ///
    /// Four grid surfaces render tiles with `ForEach(tiles, id: \.key)`, and a
    /// `TileEntry`'s identity *is* its key. Two bare `<spacer>` entries on one
    /// page would be one SwiftUI identity, which misrenders silently rather than
    /// failing — and this file's identity has bitten before (see the note in
    /// `TileGridView` about a press animation finishing on the wrong page).
    static let spacerPrefix = "<spacer>#"

    /// A fresh spacer key. Random rather than positional so it survives reorder.
    static func newSpacerKey() -> String {
        spacerPrefix + UUID().uuidString.prefix(8).lowercased()
    }

    /// Prefix for a link into the **system scene** (BlasterAI 60, the
    /// `isDefault` scene): `<system>:actions` opens BlasterAI 60's own Actions
    /// page from inside any scene.
    ///
    /// Why a link and not a copy (Mark, 2026-10-23): every page carries a row
    /// of blue system links — people, actions, places… — and a scene that
    /// copied those pages in would freeze them at the day it was made. A link
    /// keeps one source of truth, so when the core board grows, every scene
    /// that points at it grows too.
    ///
    /// The prefix travels with the navigation: a folder on a system page opens
    /// the system scene's page of that name, so Actions → its subfolders stays
    /// inside BlasterAI 60. Home still returns to the *active* scene's home.
    nonisolated static let systemPrefix = "<system>:"

    /// Prefix for a link into the scene's **template** (`TemplateChain`):
    /// `<template>:random` opens the Random page of the template the scene is
    /// built on, never BlasterAI 60's. Like `<system>:` it is relative: it
    /// names whichever template the scene is bound to now.
    ///
    /// The two never stand for each other (Mark, 2026-11-10). A scene built on
    /// Brandi's board may link to both her People and BlasterAI 60's, and each
    /// has its own read-only master and its own copy-on-write copy.
    nonisolated static let templatePrefix = "<template>:"

    /// How a template page is keyed among the pages links reach
    /// (`TemplateChain.pages`): `template:random`, apart from BlasterAI 60's
    /// `random`. Not a legal page key, so it never meets a scene's own page.
    nonisolated static let templateKeyPrefix = "template:"

    /// The link that opens `pageKey` of the system scene, or of the template
    /// when `pageKey` is a template key (`template:random`).
    nonisolated static func systemLink(to pageKey: String) -> String {
        if pageKey.hasPrefix(templateKeyPrefix) {
            return templatePrefix + pageKey.dropFirst(templateKeyPrefix.count)
        }
        return systemPrefix + pageKey
    }

    /// The link that opens the template's page `pageKey`.
    nonisolated static func templateLink(to pageKey: String) -> String {
        templatePrefix + pageKey
    }

    /// The page a link or page key names outside the scene itself: BlasterAI
    /// 60's key for `<system>:`, a template key (`template:random`) for
    /// `<template>:`; nil for an ordinary page of the scene.
    static func systemPageKey(_ link: String) -> String? {
        if link.hasPrefix(systemPrefix) { return String(link.dropFirst(systemPrefix.count)) }
        if link.hasPrefix(templatePrefix) {
            return templateKeyPrefix + link.dropFirst(templatePrefix.count)
        }
        return nil
    }

    /// True when `key` (from `systemPageKey`) is a template's page.
    nonisolated static func isTemplateKey(_ key: String) -> Bool {
        key.hasPrefix(templateKeyPrefix)
    }

    /// The page name in a key from `systemPageKey`, without `template:`.
    nonisolated static func bareKey(_ key: String) -> String {
        isTemplateKey(key) ? String(key.dropFirst(templateKeyPrefix.count)) : key
    }

    /// Prefix for a page of a **mounted** scene: `<scene:ID>:home` opens the
    /// home page of the scene whose `sceneID` is ID, without activating it.
    ///
    /// Mounting is how a child's own page and their topics extend the system
    /// board instead of replacing it (field feedback, 2026-10-28): the active
    /// scene keeps row 1 and the rail, and the mounted scene's pages draw
    /// beneath them. Like `<system>:`, the prefix travels with navigation — a
    /// plain folder on a mounted page opens that scene's page of the name.
    nonisolated static let scenePrefix = "<scene:"

    /// The link that opens `pageKey` of the scene whose `sceneID` is `sceneID`.
    nonisolated static func sceneLink(_ sceneID: String, to pageKey: String) -> String {
        scenePrefix + sceneID + ">:" + pageKey
    }

    /// The mounted scene and page a link or page key names, or nil when it is
    /// not a mounted-scene key.
    static func scenePageKey(_ link: String) -> (sceneID: String, page: String)? {
        guard link.hasPrefix(scenePrefix) else { return nil }
        let rest = link.dropFirst(scenePrefix.count)
        guard let close = rest.range(of: ">:") else { return nil }
        let sceneID = String(rest[..<close.lowerBound])
        let page = String(rest[close.upperBound...])
        guard !sceneID.isEmpty, !page.isEmpty else { return nil }
        return (sceneID, page)
    }
}

/// A single tile placement on a page. The vocabulary key identifies the
/// underlying TileModel (which still holds display name + wordClass).
///
/// `link`:
///   - empty string → terminal tile (audible only)
///   - a page key → navigate to that page within the same scene
///   - `TileToken.home` → magic link; resolves to the active scene's
///     homePageKey at navigation time
///   - `TileToken.systemLink(to:)` → a page of the system scene (BlasterAI 60)
struct TileEntry: Codable, Hashable, Identifiable {
    var id: String { key }
    var key: String
    var link: String
    var isAudible: Bool

    /// Present on the board but not available: the cell is drawn empty and does
    /// not respond, and the word behind it is untouched.
    ///
    /// ## Conceal is not hide
    ///
    /// `TileModel.isHiddenFromChild` (retired / needs review) is the *word*-level
    /// safety hide: the word is off every board at once. Conceal is
    /// per-*placement*: the same word can be concealed on the school board and
    /// available at home. Both draw the same empty cell — see
    /// `holdingHiddenCells` for why a hidden word no longer reflows the board.
    ///
    /// ## Why hold the cell rather than remove the tile
    ///
    /// Motor planning — the same argument that pins Home to the rail. Removing a
    /// word reflows the board and moves every other word with it, so a child who
    /// had learned where `want` lives has to find it again. Concealing moves
    /// nothing. That makes conceal the normal way to take a word off a board and
    /// deletion the rare one, and it is what makes "grow the board by revealing"
    /// a workable teaching method rather than a rebuild every week.
    var isConcealed: Bool

    /// For a link tile, the `TileColorSlot.rawValue` this folder is colored as —
    /// `"verb"` for a page of doing words, `"wayfinding"` for a page of folders.
    /// Nil on a word tile, and nil on any link authored before folders could
    /// carry a color, which draws as wayfinding.
    ///
    /// ## Why a slot and not a hex
    ///
    /// Storing `"#4CB859"` would freeze the folder at one green while the child's
    /// palette moved underneath it. Storing `verb` means the folder follows
    /// whatever that child's palette says doing words look like — including on
    /// the bundled Core-First board, whose *data* is immutable but whose colors
    /// still come from the per-child palette layered over it.
    ///
    /// ## Why it is resolved here rather than computed when drawn
    ///
    /// The value is decided once, by whoever authored the link, and written
    /// down. Recomputing it at render would mean a folder changing color because
    /// a caregiver added three nouns to the page behind it — the same motor
    /// planning argument that pins Home to the rail and that makes `isConcealed`
    /// hold the cell. Colors are as much an invariant as positions.
    ///
    /// `"auto"` is an *authoring* instruction, never a stored value:
    /// `tools/resolve_link_colors.py` rewrites it to a concrete slot, and
    /// `--check` fails the build if any survives into a shipped scene.
    var linkColor: String?

    /// Whether `linkColor` was worked out from the destination or chosen by a
    /// person.
    ///
    /// **Why the bit is needed at all.** A folder's color is resolved once and
    /// written down, never recomputed when drawn — see `linkColor`. But a page's
    /// contents do change, and when a caregiver turns a folder of nouns into a
    /// folder of verbs, a color that was *derived* should follow and a color
    /// that was *chosen* must not. Without this flag the two are
    /// indistinguishable after the fact, because a manual pick overwrites the
    /// automatic answer and leaves nothing behind to compare against.
    ///
    /// Defaults to true, so a link that predates the flag re-resolves rather
    /// than freezing at whatever it happens to hold.
    var linkColorIsAuto: Bool

    /// The board level this placement first appears at. 0 means always shown —
    /// every placement before levels existed, and every placement on a scene
    /// that does not use them.
    ///
    /// Graded reveal: a scene declares levels (`BlasterScene.revealLevelCount`)
    /// and a current level, and a placement whose level is above the current
    /// one draws exactly as a concealed cell does — it keeps its place, so the
    /// board grows by revealing rather than reflowing. Per placement, like
    /// `isConcealed`: `eat` can be an L1 word on Home and an L4 word on Food.
    ///
    /// `isConcealed` stays the caregiver's override and wins at every level.
    var revealLevel: Int

    /// The label this placement shows instead of its word's. Nil for every
    /// ordinary placement.
    ///
    /// For tiles that stand for something other than their word: a topic on
    /// My Topics borrows a cover word's picture (`church`) and shows the
    /// topic's name ("Sunday School"). The word is still what the key says, so
    /// art, colour and coverage are unchanged.
    var label: String?

    /// On a Me context page (`MeScene.contextPrefix`): how many of the source
    /// page's words to inline into the Me page — nil none, 0 all, N the first
    /// N. The source is `link`. Nil everywhere else.
    var inline: Int?

    /// On a Me context page: words only, no folder to the source.
    var hidesFolder: Bool

    /// The picture look this cell draws from, over its page's and its board's.
    /// Nil inherits; `""` pins the cell to universal pictures — the red dress
    /// on a Malawi board.
    var artLook: String?

    /// Who this cell speaks as, stamped at display time on a mounted board's
    /// cells (`BoardLanguage.stampingSpeech`). Never stored or shared: it is
    /// not in `CodingKeys`, so it cannot reach a file or the synced store.
    var speechSource: SpeechSource? = nil

    /// The label a kit gives this cell's word, and what it says when that
    /// differs, stamped at display time from the kits of the board the cell
    /// came from (`KitLabels.stamping`). Never stored or shared, like
    /// `speechSource`. docs/design-localization-packs.md.
    var kitLabel: String? = nil
    var kitSays: String? = nil

    /// What the cell shows: its own label, else its kit's, else nil (the
    /// word's name).
    var shownLabel: String? {
        if let label, !label.trimmingCharacters(in: .whitespaces).isEmpty { return label }
        return kitLabel
    }

    /// What the cell's word says from a kit, when the kit label is the one
    /// shown. Nil leaves it to the word (`TileModel.spoken(label:)`).
    var shownSays: String? {
        guard shownLabel == kitLabel, let kitLabel else { return nil }
        return kitSays ?? kitLabel
    }

    /// `inline` meaning every word.
    static let inlineAll = 0

    init(key: String, link: String = "", isAudible: Bool = true,
         isConcealed: Bool = false, linkColor: String? = nil,
         linkColorIsAuto: Bool = true, revealLevel: Int = 0, label: String? = nil,
         inline: Int? = nil, hidesFolder: Bool = false, artLook: String? = nil) {
        self.key = key
        self.link = link
        self.isAudible = isAudible
        self.isConcealed = isConcealed
        self.linkColor = linkColor
        self.linkColorIsAuto = linkColorIsAuto
        self.revealLevel = revealLevel
        self.label = label
        self.inline = inline
        self.hidesFolder = hidesFolder
        self.artLook = artLook
    }

    /// Hidden by the board's level: above `level` and not always-shown. Nil
    /// `level` means the scene has no levels, so nothing is level-hidden.
    func isAboveLevel(_ level: Int?) -> Bool {
        guard let level, revealLevel > 0 else { return false }
        return revealLevel > level
    }

    /// A deliberate gap: real estate with no word behind it.
    static func spacer() -> TileEntry {
        TileEntry(key: TileToken.newSpacerKey(), link: "", isAudible: false)
    }

    /// True for a gap. Prefix-matched against a reserved token, **never** "this
    /// key did not resolve to a tile".
    ///
    /// That distinction is load-bearing. `docs/s4-cleanup.md` §9 records a page
    /// that looked populated in the editor and drew empty on the board, because
    /// an export bug dropped the words its tiles named — unresolvable keys are
    /// the signature of corruption. If unresolvable silently meant "spacer", we
    /// would destroy the only signal that separates a broken board from an
    /// intentional one.
    var isSpacer: Bool { key.hasPrefix(TileToken.spacerPrefix) }

    /// Draws as an empty cell on the child's board, and does not respond to a
    /// tap. Both kinds still consume their real estate — that is the point.
    var isEmptyCell: Bool { isConcealed || isSpacer }

    /// A page's placements as the child's board draws them: a word hidden from
    /// the child (retired / needs review) becomes a concealed cell instead of
    /// leaving the list.
    ///
    /// The board used to filter hidden words out and reflow. On BlasterAI 60,
    /// with its folder column pinned to columns 11–12, one hidden `tractor` slid
    /// the Vehicles folder into column 10 and `car` up under the keyboard.
    /// Changing the grid is an explicit act on the grid (conceal, remove, move
    /// in the editor), never a side effect of hiding a word in the vocabulary.
    /// Every surface that lays out a board — the child grid, the coverage grid,
    /// the scene preview, Find a word's screen numbers — goes through this, so
    /// they cannot disagree about where a word is.
    static func holdingHiddenCells(_ tiles: [TileEntry],
                                   isHidden: (String) -> Bool) -> [TileEntry] {
        tiles.map { entry in
            guard !entry.isEmptyCell, isHidden(entry.key) else { return entry }
            var held = entry
            held.isConcealed = true
            return held
        }
    }

    // MARK: - Codable

    /// Hand-written so a missing `isConcealed` decodes as `false`.
    ///
    /// Swift's synthesized decoder calls `decode` (not `decodeIfPresent`) for a
    /// non-optional property and throws on a missing key — a default value does
    /// not save it. Two real sources predate this field: scene blobs already
    /// written to `BlasterScene.pagesData`, and **scene files shared from another
    /// device**, which is the one that would fail in a stranger's hands rather
    /// than in a migration we control.
    ///
    /// **Every new field has to be added here by hand, and forgetting is
    /// silent.** `linkColor` was added to the struct, the scene DSL and the
    /// materializer, and still arrived nil on every board: `BlasterScene.pages`
    /// round-trips through `pagesData`, so this decoder is the only way a value
    /// survives being stored. Nothing warned — the field simply decoded as nil
    /// and every folder drew wayfinding blue, which looks exactly like a feature
    /// nobody had turned on yet. `committedColorsMatchSwift` is what caught it.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        link = try container.decodeIfPresent(String.self, forKey: .link) ?? ""
        isAudible = try container.decodeIfPresent(Bool.self, forKey: .isAudible) ?? true
        isConcealed = try container.decodeIfPresent(Bool.self, forKey: .isConcealed) ?? false
        linkColor = try container.decodeIfPresent(String.self, forKey: .linkColor)
        linkColorIsAuto = try container.decodeIfPresent(Bool.self, forKey: .linkColorIsAuto) ?? true
        revealLevel = try container.decodeIfPresent(Int.self, forKey: .revealLevel) ?? 0
        label = try container.decodeIfPresent(String.self, forKey: .label)
        inline = try container.decodeIfPresent(Int.self, forKey: .inline)
        hidesFolder = try container.decodeIfPresent(Bool.self, forKey: .hidesFolder) ?? false
        artLook = try container.decodeIfPresent(String.self, forKey: .artLook)
    }

    /// Declared because both halves of Codable are hand-written, which stops
    /// Swift synthesizing it. A new field needs a case here too.
    private enum CodingKeys: String, CodingKey {
        case key, link, isAudible, isConcealed, linkColor, linkColorIsAuto, revealLevel, label
        case inline, hidesFolder
        case artLook = "look"
    }

    /// Hand-written only to leave `revealLevel` out when it is 0.
    ///
    /// Scenes store these bytes, and `BlasterScene.contentHash` hashes them. A
    /// synthesized encoder would add `"revealLevel":0` to every placement of
    /// every scene, moving every hash, and every imported scene would start
    /// reading as "modified locally" against its stored baseline. Every other
    /// key is written exactly as the synthesized encoder wrote it, in the same
    /// order — `LegacyTileEntryEncodingTests` pins that byte for byte.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        try container.encode(link, forKey: .link)
        try container.encode(isAudible, forKey: .isAudible)
        try container.encode(isConcealed, forKey: .isConcealed)
        try container.encodeIfPresent(linkColor, forKey: .linkColor)
        try container.encode(linkColorIsAuto, forKey: .linkColorIsAuto)
        if revealLevel != 0 { try container.encode(revealLevel, forKey: .revealLevel) }
        try container.encodeIfPresent(label, forKey: .label)
        try container.encodeIfPresent(inline, forKey: .inline)
        if hidesFolder { try container.encode(hidesFolder, forKey: .hidesFolder) }
        try container.encodeIfPresent(artLook, forKey: .artLook)
    }
}
