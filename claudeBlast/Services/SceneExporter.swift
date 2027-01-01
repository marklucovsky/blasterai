// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  SceneExporter.swift
//  claudeBlast
//
//  Exports a BlasterScene to the portable JSON exchange format.
//

import Foundation
import SwiftData
import UIKit

@MainActor
enum SceneExporter {

    /// Convert a BlasterScene into an ExportableScene struct.
    ///
    /// - Parameters:
    ///   - scene: the scene to export.
    ///   - defaultTileKeys: keys considered part of the bundled vocabulary
    ///     (any key NOT in this set is treated as a custom vocab entry and
    ///     included in `tiles` on the exportable).
    ///   - tileLookup: maps vocabulary key → TileModel. Needed because the
    ///     scene's pages now store keys only; tile metadata (wordClass,
    ///     displayName, userImageData) lives on the TileModel entities.
    ///   - context: used to collect each custom word's `TileArtVariant` rows. Nil
    ///     exports word identity with no set art — the pre-4A′ behaviour, kept
    ///     for callers that only need the page structure.
    /// - Parameter level: the level the file opens at; nil means the scene's
    ///   current level. Ignored for a scene without levels.
    /// - Parameter templates: the templates the scene is built on, nearest
    ///   first (`TemplateChain.templates`), carried inside the file.
    static func export(_ scene: BlasterScene,
                       defaultTileKeys: Set<String> = [],
                       tileLookup: [String: TileModel],
                       context: ModelContext? = nil,
                       level: Int? = nil,
                       templates: [BlasterScene] = [],
                       includes: [BlasterScene] = [],
                       topics: [(board: BlasterScene, templates: [BlasterScene])] = [],
                       idMap: [String: String] = [:]) -> ExportableScene {
        // A scene id the file must carry under another name, and every
        // `<scene:ID>:` link to it rewritten to match (`MeScene.sharedID`).
        func mapped(_ link: String) -> String {
            guard let target = TileToken.scenePageKey(link), let to = idMap[target.sceneID] else { return link }
            return TileToken.sceneLink(to, to: target.page)
        }
        var exportTiles: [ExportableTile] = []
        var seenTileKeys = Set<String>()

        // Every key the scene references, so art is collected in one pass rather
        // than one fetch per tile.
        // Spacers name no word, so they have no art to collect.
        // The scene's own row 1 travels as a page under its reserved key.
        let sharedPages = scene.pages + (scene.ownRow.map { [$0] } ?? [])
        let allKeys = sharedPages.flatMap { page in
            page.tiles.filter { !$0.isSpacer }.map(\.key) + (page.cover.isEmpty ? [] : [page.cover])
        }
        // The looks each word is drawn in here: its cell's, else its page's,
        // else the board's.
        let boardLook = BoardLanguage.look(scene.languageRaw)
        let looksByKey = BoardUsage(scenes: [scene]).looksByKey
        let storedArt = context.map {
            ExportArtResolver.storedArt(for: allKeys, tileLookup: tileLookup,
                                        look: boardLook, looksByKey: looksByKey, context: $0)
        } ?? [:]
        // Clips in the board's language. A word with one travels in `tiles`,
        // system word or not: the clip is what the recipient lacks.
        let storedAudio = context.map {
            storedClips(for: allKeys, language: BoardLanguage.clipLanguage(scene.languageRaw), context: $0)
        } ?? [:]

        let exportPages: [ExportablePage] = sharedPages.map { page in
            let pageTiles: [ExportablePageTile] = page.tiles.compactMap { entry in
                // A gap travels as itself. It resolves to no TileModel, so the
                // lookup guard below would drop it — and dropping it closes the
                // hole and shifts every tile after it, so the board the
                // recipient opens is not the board that was shared.
                if entry.isSpacer {
                    return ExportablePageTile(key: entry.key, isAudible: false, link: "")
                }
                guard let tile = tileLookup[entry.key] else { return nil }

                // Collect tiles that are not in the default vocabulary or have custom images
                if seenTileKeys.insert(tile.key).inserted {
                    let isCustom = !defaultTileKeys.contains(tile.key)
                    let hasCustomImage = tile.hasUserImage

                    // A system word travels for what the recipient lacks:
                    // its clips, or its picture in the board's look.
                    if isCustom || hasCustomImage || storedAudio[tile.key] != nil
                        || storedArt[tile.key] != nil {
                        exportTiles.append(exportableTile(for: tile, art: storedArt[tile.key],
                                                          audio: storedAudio[tile.key]))
                    }
                }

                // Every field, each only when set, so the common case adds
                // nothing to the file.
                return ExportablePageTile(entry, link: mapped(entry.link))
            }
            // A rename has to travel, or sharing a board silently reverts
            // every page name the caregiver chose.
            // The cover travels with its tile when that tile is the page's own
            // picture or another word the recipient may not have.
            if !page.cover.isEmpty, let tile = tileLookup[page.cover],
               seenTileKeys.insert(tile.key).inserted,
               !defaultTileKeys.contains(tile.key) || tile.hasUserImage || storedAudio[tile.key] != nil
                || storedArt[tile.key] != nil {
                exportTiles.append(exportableTile(for: tile, art: storedArt[tile.key],
                                                  audio: storedAudio[tile.key]))
            }
            return ExportablePage(key: page.key, tiles: pageTiles,
                                  displayName: page.hasCustomName ? page.displayName : nil,
                                  cover: page.cover.isEmpty ? nil : page.cover,
                                  shadows: page.shadows.isEmpty ? nil : page.shadows,
                                  barPlacement: page.barPlacement,
                                  look: page.artLook)
        }

        return ExportableScene(
            type: BlasterSceneFormat.mediaType,
            version: BlasterSceneFormat.currentVersion,
            name: scene.name,
            description: scene.descriptionText,
            homePageKey: scene.homePageKey,
            // Decentralized identity rides inside the file. Empty strings become
            // nil so a legacy/unstamped scene exports cleanly (import falls back
            // to name). `receivedLabel` is local-only and deliberately not sent.
            id: scene.sceneID.isEmpty ? nil : (idMap[scene.sceneID] ?? scene.sceneID),
            slug: scene.slug.isEmpty ? nil : scene.slug,
            sceneVersion: scene.sceneVersion.isEmpty ? nil : scene.sceneVersion,
            authorName: scene.authorName.isEmpty ? nil : scene.authorName,
            designedFor: scene.designedFor.isEmpty ? nil : scene.designedFor,
            language: scene.languageRaw.isEmpty ? nil : scene.languageRaw,
            voice: scene.voiceKey.isEmpty ? nil : scene.voiceKey,
            kits: scene.kitIDs.isEmpty ? nil : scene.kitIDs,
            revealLevels: scene.revealLevelCount > 0 ? scene.revealLevelCount : nil,
            revealLevel: scene.revealLevelCount > 0
                ? min(max(level ?? scene.effectiveRevealLevel ?? 1, 1), scene.revealLevelCount) : nil,
            isTemplate: scene.isTemplate ? true : nil,
            templateID: scene.templateID.isEmpty ? nil : scene.templateID,
            modified: scene.lastModified,
            templates: templates.isEmpty ? nil : templates.map {
                export($0, defaultTileKeys: defaultTileKeys, tileLookup: tileLookup, context: context)
            },
            includes: includes.isEmpty ? nil : includes.map {
                export($0, defaultTileKeys: defaultTileKeys, tileLookup: tileLookup, context: context,
                       idMap: idMap)
            },
            topics: topics.isEmpty ? nil : topics.map {
                export($0.board, defaultTileKeys: defaultTileKeys, tileLookup: tileLookup, context: context,
                       templates: $0.templates)
            },
            tiles: exportTiles.isEmpty ? nil : exportTiles,
            pages: exportPages
        )
    }

    /// Export a BlasterScene to pretty-printed JSON Data.
    static func exportJSON(_ scene: BlasterScene,
                           defaultTileKeys: Set<String> = [],
                           tileLookup: [String: TileModel],
                           context: ModelContext? = nil,
                           level: Int? = nil,
                           templates: [BlasterScene] = [],
                           includes: [BlasterScene] = [],
                           topics: [(board: BlasterScene, templates: [BlasterScene])] = [],
                           idMap: [String: String] = [:]) throws -> Data {
        let exportable = export(scene, defaultTileKeys: defaultTileKeys,
                                tileLookup: tileLookup, context: context, level: level,
                                templates: templates, includes: includes, topics: topics, idMap: idMap)
        return try encode(exportable)
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    // MARK: - Tile payload

    /// Build one tile's export entry: identity, its per-set art, and any photo
    /// override.
    static func exportableTile(for tile: TileModel, art: StoredTileArt?,
                               audio: [ExportableTileAudio]? = nil) -> ExportableTile {
        let variants = (art?.variants ?? []).compactMap { entry -> ExportableTileArt? in
            guard let encoded = encodeArt(entry.data) else { return nil }
            return ExportableTileArt(imageSet: entry.set.rawValue, imageData: encoded,
                                     look: entry.look.isEmpty ? nil : entry.look)
        }
        return ExportableTile(
            key: tile.key,
            wordClass: tile.wordClass,
            displayName: tile.displayName,
            imageData: encodeArt(art?.photo),
            art: variants.isEmpty ? nil : variants,
            // Only when it points somewhere else. An alias equal to the key is
            // the default and carrying it would be noise in every file.
            bundleImage: tile.bundleImage == tile.key ? nil : tile.bundleImage,
            partOfSpeech: tile.partOfSpeechRaw.isEmpty ? nil : tile.partOfSpeechRaw,
            audio: audio
        )
    }

    /// Every clip in `language` for `keys`, by key, voices in a fixed order so
    /// an unchanged board exports byte-identically. A clip over the cap is
    /// left out rather than bloating the file.
    static func storedClips(for keys: [String], language: String,
                            context: ModelContext) -> [String: [ExportableTileAudio]] {
        let wanted = Set(keys)
        guard !wanted.isEmpty else { return [:] }
        let rows = (try? context.fetch(FetchDescriptor<TileAudioVariant>(
            predicate: #Predicate { $0.languageRaw == language }))) ?? []
        var result: [String: [ExportableTileAudio]] = [:]
        // A take in use travels as its voice's clip, in place of the one under
        // it. Other takes stay home.
        var slots: [String: TileAudioVariant] = [:]
        for row in rows where wanted.contains(row.tileKey) && (!row.isTake || row.isInUse)
            && !row.audioData.isEmpty && row.audioData.count <= TileAudioVariant.maxClipSize {
            let slot = "\(row.tileKey)\u{1}\(row.voice)"
            // Not in use is `.distantPast`, so a take always beats the clip.
            if let held = slots[slot], held.chosen >= row.chosen { continue }
            slots[slot] = row
        }
        for row in slots.values {
            result[row.tileKey, default: []].append(ExportableTileAudio(
                language: row.languageRaw, voiceKey: row.voice,
                audioData: row.audioData.base64EncodedString(),
                provenance: row.provenance.isEmpty ? nil : row.provenance,
                license: row.license.isEmpty ? nil : row.license))
        }
        return result.mapValues { $0.sorted { $0.voiceKey < $1.voiceKey } }
    }

    // MARK: - Image encoding

    /// Base64 the stored bytes **verbatim**.
    ///
    /// This used to decode the image, resize it to 512 px, and re-encode as PNG
    /// (falling back to JPEG). Every step of that was cost without benefit: the
    /// art is already 512 px, and PNG-from-HEIC inflates a ~14 KB tile to a few
    /// hundred KB — the difference between a shareable page and one iMessage
    /// refuses. Both ends of a `.blasterscene` are Blaster and read what we
    /// wrote, so the bytes travel as they are.
    ///
    /// Oversized art is dropped rather than recompressed. It can only come from a
    /// caregiver photo (generated art is bounded at authoring time), the importer
    /// already reports dropped images per key, and silently degrading someone's
    /// photograph is worse than telling them it didn't fit.
    private static func encodeArt(_ data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        guard data.count <= BlasterSceneFormat.maxImageDataSize else { return nil }
        return data.base64EncodedString()
    }
}
