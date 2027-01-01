// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  SceneTransferModels.swift
//  claudeBlast
//
//  Codable structs for the scene exchange format.
//  Media type: application/vnd.claudeblast.scene+json
//  File extension: .blasterboard (build 11 on); .blasterscene still opens
//

import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CoreTransferable

// MARK: - UTType

extension UTType {
    static let blasterScene = UTType(
        exportedAs: "com.claudeblast.scene",
        conformingTo: .json
    )

    static let blasterPack = UTType(
        exportedAs: "com.claudeblast.pack",
        conformingTo: .json
    )

    static let blasterKit = UTType(
        exportedAs: "com.claudeblast.kit",
        conformingTo: .json
    )
}

// MARK: - Exchange format constants

enum BlasterSceneFormat {
    static let mediaType = "application/vnd.claudeblast.scene+json"
    static let currentVersion = "1.0.0"
    /// Board files are `.blasterboard` from build 11 (Mark, 2026-11-16, with
    /// "scene" becoming "board" on screen). The type identifier and the
    /// `@type` inside the file stay `scene`, so older builds still read the
    /// contents; they just don't claim the new extension.
    static let fileExtension = "blasterboard"
    /// What every file before build 11 was saved as. Always opens.
    static let legacyFileExtension = "blasterscene"
    /// Max decoded image data size in bytes (600 KB).
    static let maxImageDataSize = 600 * 1024
    /// Max image dimension for export (pixels).
    static let maxImageDimension: CGFloat = 512
}

/// The exchange format for a **pack** — a named word list with its art.
///
/// A pack is not a small scene, and the distinction is about what happens on
/// arrival rather than what is in the file. Importing a scene creates a scene:
/// a board the child can use, laid out as its author arranged it. Importing a
/// pack adds *words* to the recipient's vocabulary and creates nothing — they
/// build a page from it later, whenever they want, via the same pickers that
/// already serve the bundled packs.
///
/// That is why sharing a page produces a pack. A page's layout is meaningful
/// inside its own scene, where its links point at sibling pages; lifted out, the
/// links dangle and the arrangement is just one caregiver's taste. The words and
/// their art are the part worth carrying.
enum BlasterPackFormat {
    static let mediaType = "application/vnd.claudeblast.pack+json"
    static let currentVersion = "1.0.0"
    static let fileExtension = "blasterpack"
}

/// The exchange format for a **kit**: a language's labels, looks, clips,
/// words and default boards, or one look's pictures, installed as a unit
/// (`KitInstaller`, docs/design-localization-packs.md). Its own extension,
/// because `.blasterpack` already names vocabulary packs.
enum BlasterKitFormat {
    static let mediaType = "application/vnd.claudeblast.kit+json"
    static let currentVersion = "1.0.0"
    static let fileExtension = "blasterkit"
}

/// The file formats Blaster opens.
///
/// One list, because there are **four** places that have to agree — the
/// Info.plist declarations, the `onOpenURL` guard, the `fileImporter`'s content
/// types, and `ImportRouteSheet` — and when the pack format was added the guard
/// was missed. A file then arrived, launched the app, and vanished: no sheet, no
/// error, nothing to explain it. Adding a format means adding it here.
///
/// This said "three" until the gifted key, and the fourth is the nastier one.
/// `ImportRouteSheet`'s switch falls through to the scene importer, so a format
/// registered everywhere *except* there does not vanish — it opens with the
/// wrong decoder and reports a parse error about a file that is perfectly fine,
/// which is a worse bug to diagnose than nothing happening at all.
enum BlasterFileFormat {
    static let openableExtensions: Set<String> = [
        BlasterSceneFormat.fileExtension,
        BlasterSceneFormat.legacyFileExtension,
        BlasterPackFormat.fileExtension,
        BlasterKitFormat.fileExtension,
        BlasterColorwayFormat.fileExtension,
        BlasterKeyFormat.fileExtension,
        BlasterSoundsFormat.fileExtension,
    ]

    /// A file of ours, or a link to a kit in our directory.
    static func canOpen(_ url: URL) -> Bool {
        guard url.isFileURL else { return KitLink.kitID(in: url) != nil }
        return openableExtensions.contains(url.pathExtension.lowercased())
    }
}

// MARK: - Codable structs

/// One set's canonical art for a custom word, base64-encoded.
///
/// The bytes are whatever the author stored — HEIC for bundled-style art, PNG
/// for AI-generated — copied **verbatim**. Re-encoding here is what made exports
/// enormous, and there is nothing to gain: both ends are Blaster.
struct ExportableTileArt: Codable {
    /// `ImageSetID.rawValue`. Kept as a raw string, never resolved against the
    /// catalog, so art for a set this build has never heard of survives the round
    /// trip instead of being re-filed under the default set. Same reasoning as
    /// `TileArtVariant.imageSet`.
    let imageSet: String
    let imageData: String
    /// `TileArtVariant.lookRaw`: the look (region, `MW`) this picture is
    /// drawn for. Absent (nil) is universal, which is every file written
    /// before pictures had a look.
    var look: String? = nil
}

/// One recorded clip of a word, base64 `.m4a`, already trimmed and
/// normalised. `TileAudioVariant` on the wire.
struct ExportableTileAudio: Codable, Equatable {
    /// The language the clip speaks (`TileAudioVariant.languageRaw`).
    let language: String
    let voiceKey: String
    let audioData: String
    /// `TileAudioVariant.provenance` and `.license`. Absent when empty.
    var provenance: String? = nil
    var license: String? = nil
}

struct ExportableTile: Codable {
    let key: String
    let wordClass: String
    let displayName: String
    /// The removable camera-photo override — set-independent, and it sits on top
    /// of every image set. This is what `imageData` has always meant; art for a
    /// *set* goes in `art`, never here.
    var imageData: String?
    /// Canonical per-style art, one entry per set the author holds art for.
    ///
    /// Added after the scalar field, and optional, so the format stays compatible
    /// both directions: an older build reads the photo override and ignores this,
    /// and a file written by an older build simply has no entries.
    var art: [ExportableTileArt]?
    /// Art alias: the key whose set art this tile borrows.
    ///
    /// `TileModel.bundleImage` — usually the tile's own key, sometimes another
    /// word's. Two things depend on it and both broke without it travelling:
    ///
    /// - **Pack covers.** A page link minted for a bundled pack aliases
    ///   `packcover_<slug>`, which is where its picture lives. Imported without
    ///   the alias, the cover falls back to the tile's own key, finds nothing,
    ///   and every page link on Home renders as a letter placeholder.
    /// - **Word aliases.** `him` borrows `he`'s art. Same failure, quieter.
    ///
    /// Written only when it differs from `key`, so the common case costs nothing
    /// and an older file's absence means exactly what it should: no alias.
    var bundleImage: String?
    /// `TileModel.partOfSpeechRaw`: the word's type, which picks its colour.
    ///
    /// A custom word's type is either a therapist's correction or the
    /// classifier's answer, and without it an imported word falls back to its
    /// class's default, so a pronoun arrives orange and "stop" arrives green.
    /// Written only when set; an older file's absence means "derive it".
    var partOfSpeech: String?
    /// Recorded clips of the word (docs/design-recorded-audio.md). Absent when
    /// there are none; older builds ignore it. A system word travels in
    /// `tiles` just to carry these.
    var audio: [ExportableTileAudio]? = nil

    enum CodingKeys: String, CodingKey {
        case key, wordClass, displayName, imageData, art, bundleImage, partOfSpeech, audio
    }
}

/// One placement on a page, as it travels.
///
/// A spacer rides in here too — `key` carries the reserved `<spacer>#…` token
/// and no `tiles` entry describes it, because there is no word to describe.
struct ExportablePageTile: Codable {
    let key: String
    let isAudible: Bool
    let link: String
    /// Concealed on this page. Optional so a file written before conceal
    /// existed decodes as nil rather than throwing, and absent on the wire for
    /// the overwhelming majority of tiles that are not concealed.
    var isConcealed: Bool? = nil
    /// The level this placement first appears at. Absent when 0 (always shown).
    var revealLevel: Int? = nil
    /// The rest of `TileEntry`, each absent at its default. Files from before
    /// these travelled decode as the defaults. A board shared without them
    /// lost its folder colours, and a Me page lost its labels, how many words
    /// each item brings in, and whether its folder shows.
    var linkColor: String? = nil
    var linkColorIsAuto: Bool? = nil
    var label: String? = nil
    var inline: Int? = nil
    var hidesFolder: Bool? = nil
    /// The cell's picture look (`TileEntry.artLook`). Absent inherits; `""`
    /// is universal, chosen.
    var look: String? = nil

    /// A placed tile as the file carries it, its link already mapped.
    init(_ entry: TileEntry, link: String) {
        key = entry.key
        isAudible = entry.isAudible
        self.link = link
        isConcealed = entry.isConcealed ? true : nil
        revealLevel = entry.revealLevel > 0 ? entry.revealLevel : nil
        linkColor = entry.linkColor
        linkColorIsAuto = entry.linkColorIsAuto ? nil : false
        label = entry.label
        inline = entry.inline
        hidesFolder = entry.hidesFolder ? true : nil
        look = entry.artLook
    }

    init(key: String, isAudible: Bool, link: String, isConcealed: Bool? = nil, revealLevel: Int? = nil) {
        self.key = key
        self.isAudible = isAudible
        self.link = link
        self.isConcealed = isConcealed
        self.revealLevel = revealLevel
    }

    /// The tile this device places.
    var entry: TileEntry {
        TileEntry(key: key, link: link, isAudible: isAudible,
                  isConcealed: isConcealed ?? false,
                  linkColor: linkColor, linkColorIsAuto: linkColorIsAuto ?? true,
                  revealLevel: max(0, revealLevel ?? 0), label: label,
                  inline: inline, hidesFolder: hidesFolder ?? false, artLook: look)
    }
}

struct ExportablePage: Codable {
    let key: String
    let tiles: [ExportablePageTile]
    /// The caregiver's name for this page, when they have set one. Optional so a
    /// file written before rename existed decodes as nil, and absent on the wire
    /// for a page still using its derived name.
    var displayName: String? = nil
    /// The page's cover (`PageCover`), when one is written down. Optional so
    /// an older file decodes as nil and the page takes its default.
    var cover: String? = nil
    /// The BlasterAI 60 page this page stands in for (`PageSpec.shadows`).
    /// Absent for an ordinary page; the receiving device has BlasterAI 60 too,
    /// so a copy-on-write scene travels sparse and keeps following its updates.
    var shadows: String? = nil
    /// Where the navigation bar sits (`PageSpec.barPlacement`), on the bar's
    /// own page only. Absent for the top.
    var barPlacement: String? = nil
    /// The page's picture look (`PageSpec.artLook`). Absent inherits the board's.
    var look: String? = nil
}

struct ExportableScene: Codable {
    let type: String
    var comment: String? = "This is a Blaster AAC board file. Tap the share icon and choose \"Blaster\" to import."
    let version: String
    let name: String
    let description: String
    let homePageKey: String
    /// Decentralized scene identity — travels with the file so file-based
    /// sharing needs no registry. Optional for back-compat with pre-identity
    /// exports (import falls back to name).
    var id: String? = nil
    var slug: String? = nil
    /// Scene content version (distinct from the envelope `version` = file format).
    var sceneVersion: String? = nil
    /// The author's self-asserted display name ("by Greta"). May be absent.
    var authorName: String? = nil
    /// The grid the scene was designed for, e.g. `"ipad-10x6"`. Optional and
    /// ignored by older builds, so the format version does not change.
    var designedFor: String? = nil
    /// The board's language, a BCP 47 tag (`BlasterScene.languageRaw`). Absent
    /// for English; older builds ignore it.
    var language: String? = nil
    /// The recorded voice the board plays (`BlasterScene.voiceKey`). Absent
    /// when unset; older builds ignore it.
    var voice: String? = nil
    /// The kits the board depends on, in order (`BlasterScene.kitIDs`).
    /// Absent when none; older builds ignore it.
    var kits: [String]? = nil
    /// Graded reveal. The file carries every level's words; `revealLevel` is
    /// the level it opens at — the sharer's current level unless they chose
    /// another when sharing. Both absent when the scene has no levels.
    var revealLevels: Int? = nil
    var revealLevel: Int? = nil
    /// Other scenes can be built on this one (`BlasterScene.isTemplate`).
    var isTemplate: Bool? = nil
    /// The template this scene is built on, by its id; absent for BlasterAI 60.
    var templateID: String? = nil
    /// When the sender last changed it, so a template carried inside an older
    /// scene file never rolls back a newer copy already installed.
    var modified: Date? = nil
    /// The templates a scene is built on, nearest first, so one file brings
    /// everything it draws. Each is installed (or updated) before the scene.
    var templates: [ExportableScene]? = nil
    /// For a Me page: the Me pages it includes, so one file brings the whole
    /// stack ("Aubrey" carrying "Room 4"). Each is installed, or updated when
    /// newer, before this one. See `MeScene.layers`.
    var includes: [ExportableScene]? = nil
    /// For a Me page: the boards on its My Topics and on those of the pages it
    /// includes, each with the templates it is built on, so the topics open
    /// on the receiving device.
    var topics: [ExportableScene]? = nil
    var tiles: [ExportableTile]?
    let pages: [ExportablePage]

    /// Explicit, so a property missing here is silently dropped on both encode
    /// and decode — add every new key. `designedFor` is pinned by a round-trip
    /// test for exactly that reason.
    enum CodingKeys: String, CodingKey {
        case type = "@type"
        case comment = "_comment"
        case version, name, description, homePageKey
        case id, slug, sceneVersion, authorName
        case designedFor, language, voice, kits
        case revealLevels, revealLevel
        case isTemplate, templateID, modified, templates, includes, topics
        case tiles, pages
    }
}

/// A kit's manifest (`kit.json` in the tooling).
struct ExportableKitManifest: Codable, Equatable {
    /// `ny-MW`. Rows the kit brings are stamped `kit:<id>`.
    let id: String
    /// `KitKind.rawValue`: `language` or `look`.
    let kind: String
    let version: String
    let name: String
    var language: String? = nil
    var look: String? = nil
    var extends: String? = nil
    var reviewed: Bool? = nil
    var authorName: String? = nil
    /// The recorded voice the kit's sounds are in; a board on the kit with
    /// no voice of its own speaks in it.
    var voice: String? = nil
    /// Stamped by the release (`tools/build_kit.py`); absent in older files.
    var released: String? = nil
    var channel: String? = nil
    var goal: String? = nil
    var notice: String? = nil
}

/// A `.blasterkit` file.
///
/// `tiles` carries what the kit brings for each word: pictures in its look,
/// clips in its voices, and the definition of a word unique to the language
/// (`ny-nsima`). `boards` are the kit's own boards, installed system-owned.
/// A board's cells carry no labels: `labels` is the single source.
struct ExportableKit: Codable {
    let type: String
    var comment: String? = "This is a Blaster AAC language kit. Tap the share icon and choose \"Blaster\" to install it."
    let version: String
    let kit: ExportableKitManifest
    /// Word key → label, and what it says when that differs.
    var labels: [String: KitWordLabel]? = nil
    /// Page key → title.
    var pageTitles: [String: String]? = nil
    var tiles: [ExportableTile]? = nil
    var boards: [ExportableScene]? = nil

    enum CodingKeys: String, CodingKey {
        case type = "@type"
        case comment = "_comment"
        case version, kit, labels, pageTitles, tiles, boards
    }
}

/// A word inside a portable pack. Mirrors `VocabPackWord` (the bundled form)
/// plus the art a bundled pack gets from the app binary instead.
struct ExportablePackWord: Codable {
    let key: String
    let wordClass: String
    let displayName: String
    /// Canonical per-style art. Empty for a system word: the recipient already
    /// ships it, in every set.
    var art: [ExportableTileArt]?
    /// The camera-photo override, if the author set one.
    var imageData: String?
}

struct ExportablePack: Codable {
    let type: String
    var comment: String? = "This is a Blaster AAC vocabulary pack. Tap the share icon and choose \"Blaster\" to add these words."
    let version: String
    /// Namespaced pack id, matching the bundled packs' convention
    /// ("packs.blasterai.app/space" → "greta.example/dinner-words").
    let id: String
    let slug: String
    let displayName: String
    /// Pack content version, distinct from the envelope `version`.
    let packVersion: String
    var authorName: String?
    /// Where this pack came from, for the caregiver's benefit: the scene and
    /// page it was lifted out of. Descriptive only — nothing resolves it.
    var sourceScene: String?
    var sourcePage: String?
    /// Words in the order the author had them on the page. A pack has no layout,
    /// but order is the one part of the arrangement that survives lifting the
    /// words out, and the bundled packs are ordered too.
    let words: [ExportablePackWord]

    enum CodingKeys: String, CodingKey {
        case type = "@type"
        case comment = "_comment"
        case version, id, slug, displayName, packVersion, authorName
        case sourceScene, sourcePage, words
    }
}

// MARK: - Transferable file wrapper for ShareLink

struct BlasterSceneFile: Identifiable, Transferable {
    let id = UUID()
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .blasterScene) { file in
            let url = file.temporaryFileURL()
            try file.data.write(to: url)
            return SentTransferredFile(url, allowAccessingOriginalFile: true)
        }
    }

    /// Write data to a temp file and return the URL.
    func temporaryFileURL() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(filename)
        try? data.write(to: url)
        return url
    }
}

// MARK: - Import coordinator (shared across view hierarchy)

/// Holds a pending import URL so any active view can handle it.
/// Solves the problem of onOpenURL firing while a fullScreenCover is already presented.
@Observable
@MainActor
final class ImportCoordinator {
    var pendingURL: URL?
}

// MARK: - UIActivityViewController wrapper

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - A finished export, ready for the share sheet

/// One produced artifact on its way to the share sheet.
///
/// Every destination lands here, whatever it is — a `.blasterscene`, a
/// `.blasterpack`, a zip of PNGs, later a PDF. They arrive differently (some as
/// `Data` in memory, some as a file a zip writer already produced on disk), so
/// this holds a **URL** rather than bytes: it is the one form all of them share,
/// and the only form `UIActivityViewController` actually wants.
struct ExportedFile: Identifiable {
    let id = UUID()
    let url: URL
    /// Shown to the caregiver while choosing a destination.
    var displayName: String

    /// Write bytes to a uniquely-named temp directory and wrap the result.
    ///
    /// The per-export subdirectory matters: two shares of the same scene in one
    /// session would otherwise collide on filename, and the share sheet is
    /// asynchronous enough that the second write can land while the first is
    /// still being read.
    static func write(_ data: Data, named filename: String) throws -> ExportedFile {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(filename)
        try data.write(to: url)
        return ExportedFile(url: url, displayName: filename)
    }
}

/// Identifiable wrapper for presenting a URL-based import sheet.
struct ImportSheetURL: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - String helpers

extension String {
    /// Sanitize a string for use as a filename.
    var sanitizedFilename: String {
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "-_ "))
        return unicodeScalars
            .filter { allowed.contains($0) }
            .map { String($0) }
            .joined()
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: " ", with: "_")
    }
}
