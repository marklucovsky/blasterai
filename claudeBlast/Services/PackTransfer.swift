// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  PackTransfer.swift
//  claudeBlast
//
//  Export a page as a portable vocabulary pack, and import one back.
//

import Foundation
import SwiftData

enum PackImportError: LocalizedError {
    case invalidType(String)
    case unsupportedVersion(String)
    case decodingFailed(String)
    case noWords

    var errorDescription: String? {
        switch self {
        case .invalidType(let type):
            return "Not a Blaster pack file (type: \(type))"
        case .unsupportedVersion(let version):
            return "Unsupported pack format version: \(version)"
        case .decodingFailed(let detail):
            return "Could not read pack file: \(detail)"
        case .noWords:
            return "Pack has no words"
        }
    }
}

@MainActor
enum PackExporter {

    /// Turn one page into a portable pack.
    ///
    /// ## What is deliberately left behind
    ///
    /// **Navigation, entirely.** Not just `TileEntry.link` — the pointer — but
    /// the page-link and navigation *tiles* themselves.
    ///
    /// A tile like `body_health` or `next_page` is chrome, not vocabulary: it
    /// means something only inside the scene whose pages it points at. Shipping
    /// it as a word gives the recipient a picture that navigates nowhere, and —
    /// because a pack is a word list — hands "body health" to the moderation
    /// audit as a piece of vocabulary, where it gets flagged on arrival. The
    /// recipient wires up their own navigation when they build a page, exactly as
    /// copying a page within a scene already assumes
    /// (`CollectionSource.copyableTiles` drops the same two classes).
    ///
    /// This is the pack format's one lossy mapping, and the same *class* of loss
    /// OBF export will have to record.
    ///
    /// **`isAudible`.** It is a property of a tile's placement on a page, not of
    /// the word. A pack has no placements.
    ///
    /// What survives is the words, their art, and their order.
    static func exportPage(_ page: PageSpec,
                           from scene: BlasterScene,
                           tileLookup: [String: TileModel],
                           context: ModelContext) -> ExportablePack {
        let authorID = DeviceProfileStore.ensureAuthorID(context: context)
        let authorName = DeviceProfileStore.authorName(context: context)

        // Chrome is excluded before art is gathered, not after — a page-link tile
        // minted on this device is a custom tile with its own art variants, and
        // collecting them would bloat the file with pictures for words the pack
        // then drops.
        let keys = page.tiles.map(\.key).filter { tileLookup[$0]?.isStructuralChrome == false }
        let storedArt = ExportArtResolver.storedArt(for: keys, tileLookup: tileLookup, context: context)

        var seen = Set<String>()
        let words: [ExportablePackWord] = page.tiles.compactMap { entry in
            guard seen.insert(entry.key).inserted else { return nil }
            guard let tile = tileLookup[entry.key], !tile.isStructuralChrome else { return nil }
            let exported = SceneExporter.exportableTile(for: tile, art: storedArt[tile.key])
            return ExportablePackWord(key: exported.key,
                                      wordClass: exported.wordClass,
                                      displayName: exported.displayName,
                                      art: exported.art,
                                      imageData: exported.imageData)
        }

        let slug = SceneIdentity.slug(from: page.key)
        return ExportablePack(
            type: BlasterPackFormat.mediaType,
            version: BlasterPackFormat.currentVersion,
            id: SceneIdentity.id(authority: authorID, slug: slug),
            slug: slug,
            displayName: displayName(for: page, in: scene),
            packVersion: "1.0.0",
            authorName: authorName.isEmpty ? nil : authorName,
            sourceScene: scene.name.isEmpty ? nil : scene.name,
            sourcePage: page.key,
            words: words
        )
    }

    static func exportPageJSON(_ page: PageSpec,
                               from scene: BlasterScene,
                               tileLookup: [String: TileModel],
                               context: ModelContext) throws -> Data {
        try SceneExporter.encode(exportPage(page, from: scene, tileLookup: tileLookup, context: context))
    }

    /// A caregiver-facing name for the pack. Page keys are lowercase identifiers
    /// ("play_activities"); a shared file gets a name a person would type.
    static func displayName(for page: PageSpec, in scene: BlasterScene) -> String {
        page.key
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}

@MainActor
enum PackImporter {

    struct ImportResult {
        let pack: ReceivedPack
        /// Words created on this device that were not here before.
        let newWordCount: Int
        /// Words already present; their identity was left untouched.
        let existingWordCount: Int
        /// Keys that gained art for at least one set.
        let artUpdatedKeys: [String]
        /// Keys whose art was dropped for exceeding the size cap.
        let oversizedImages: [String]
        var wasUpdate: Bool = false
    }

    /// What a pack file is to this device, said before Add rather than after.
    ///
    /// The board importer learned this in #196: a file whose id is already
    /// here needs naming up front, and a device's own work coming back is not
    /// the same as a newer copy of something received.
    enum Standing: Equatable {
        /// Never seen here: its words join the vocabulary as a new pack.
        case new
        /// Received here before: adding replaces that pack's word list.
        /// The versions are set only when both are known and they differ.
        case update(name: String, received: Date, from: String?, to: String?)
        /// Made on this device (its id carries this device's author id) and
        /// never received here: the words are already in the vocabulary.
        case ownPack(name: String)
    }

    static func standing(of pack: ExportablePack, context: ModelContext) -> Standing {
        let packID = pack.id
        if let row = (try? context.fetch(
            FetchDescriptor<ReceivedPack>(predicate: #Predicate { $0.packID == packID })))?.first {
            let changed = !row.packVersion.isEmpty && !pack.packVersion.isEmpty
                && row.packVersion != pack.packVersion
            return .update(name: row.displayName.isEmpty ? pack.displayName : row.displayName,
                           received: row.received,
                           from: changed ? row.packVersion : nil,
                           to: changed ? pack.packVersion : nil)
        }
        // Read, never minted: a device that has authored nothing has no id,
        // and so cannot be the author.
        if let author = DeviceProfileStore.current(context: context)?.authorID, !author.isEmpty,
           packID.hasPrefix(author + "/") {
            return .ownPack(name: pack.displayName)
        }
        return .new
    }

    /// Side-effect-free decode, for previewing a pack before it lands.
    static func preview(_ data: Data) throws -> ExportablePack {
        let pack: ExportablePack
        do {
            pack = try JSONDecoder().decode(ExportablePack.self, from: data)
        } catch {
            throw PackImportError.decodingFailed(error.localizedDescription)
        }
        guard pack.type == BlasterPackFormat.mediaType else {
            throw PackImportError.invalidType(pack.type)
        }
        guard pack.version.hasPrefix("1.") else {
            throw PackImportError.unsupportedVersion(pack.version)
        }
        guard !pack.words.isEmpty else { throw PackImportError.noWords }
        return pack
    }

    /// Install a pack: its words join the vocabulary, its art joins
    /// `TileArtVariant`, and the pack itself is recorded so it stays a *named
    /// set* the caregiver can build a page from.
    ///
    /// **No page and no scene is created.** That is the whole difference between
    /// receiving a pack and receiving a scene, and it is deliberate: the sender's
    /// arrangement suited the sender's child. The recipient decides where these
    /// words go, using the same pickers that already offer the bundled packs.
    @discardableResult
    static func importJSON(_ data: Data, context: ModelContext) throws -> ImportResult {
        let pack = try preview(data)

        let deviceTiles = try context.fetch(FetchDescriptor<TileModel>())
        var lookup = Dictionary(deviceTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

        let existingRow = try? context.fetch(
            FetchDescriptor<ReceivedPack>(predicate: #Predicate { $0.packID == pack.id })
        ).first

        // A pack updates the pictures it brought itself, and fills gaps;
        // anything else held here is kept (see `TileArtVariant.importAction`).
        let existingVariants = (try? context.fetch(FetchDescriptor<TileArtVariant>())) ?? []
        var heldVariants = Dictionary(existingVariants.map { ($0.slot, $0) },
                                      uniquingKeysWith: { first, _ in first })
        let source = "pack:\(pack.id)"

        var newWordCount = 0
        var existingWordCount = 0
        var artUpdatedKeys: [String] = []
        var oversizedImages: [String] = []

        for word in pack.words {
            let tile: TileModel
            if let existing = lookup[word.key] {
                // Word identity is never rewritten by an import. A pack that
                // disagrees about a word's class or display name does not get to
                // relabel vocabulary the caregiver is already using.
                tile = existing
                existingWordCount += 1
            } else {
                tile = TileModel(key: word.key, value: word.displayName, wordClass: word.wordClass)
                tile.sourceID = source       // this pack brought it (Footprint)
                context.insert(tile)
                lookup[word.key] = tile
                newWordCount += 1
            }

            // The photo override, only where there is nothing to overwrite.
            if let base64 = word.imageData,
               let decoded = Data(base64Encoded: base64), !decoded.isEmpty {
                if decoded.count > BlasterSceneFormat.maxImageDataSize {
                    oversizedImages.append(word.key)
                } else if !tile.hasUserImage {
                    tile.userImageData = decoded
                    artUpdatedKeys.append(word.key)
                }
            }

            // Canonical per-set art → TileArtVariant, never userImageData. See
            // the note in SceneImporter.applyArt: the override outranks every
            // image set, so art filed there would pin the word to the sender's
            // style on all of the recipient's devices.
            for entry in word.art ?? [] {
                guard let decoded = Data(base64Encoded: entry.imageData), !decoded.isEmpty else { continue }
                guard decoded.count <= BlasterSceneFormat.maxImageDataSize else {
                    if !oversizedImages.contains(word.key) { oversizedImages.append(word.key) }
                    continue
                }
                // Keyed by the picture, so a word that aliases another's art
                // fills the slot the reader will look in.
                let artKey = tile.artKey
                let look = entry.look ?? ""
                let slot = TileArtVariant.slot(artKey, entry.imageSet, look)
                let held = heldVariants[slot]
                switch TileArtVariant.importAction(held: held, incoming: decoded, source: source) {
                case .fill, .update:
                    break
                case .same:
                    if let held, held.sourceID.isEmpty { held.sourceID = source }
                    continue
                case .differs:
                    continue
                }
                heldVariants[slot] = TileArtVariant.upsert(tileKey: artKey,
                                                           imageSet: ImageSetID(entry.imageSet),
                                                           look: look,
                                                           imageData: decoded,
                                                           source: source,
                                                           context: context)
                if !artUpdatedKeys.contains(word.key) { artUpdatedKeys.append(word.key) }
            }
        }

        let row = ReceivedPack.upsert(pack, context: context)
        try? context.save()

        return ImportResult(pack: row,
                            newWordCount: newWordCount,
                            existingWordCount: existingWordCount,
                            artUpdatedKeys: artUpdatedKeys,
                            oversizedImages: oversizedImages,
                            wasUpdate: existingRow != nil)
    }
}
