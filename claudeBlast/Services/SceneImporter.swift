// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  SceneImporter.swift
//  claudeBlast
//
//  Imports a scene from the portable JSON exchange format into SwiftData.
//

import SwiftData
import Foundation

enum SceneImportError: LocalizedError {
    case invalidType(String)
    case unsupportedVersion(String)
    case decodingFailed(String)
    case noPages

    var errorDescription: String? {
        switch self {
        case .invalidType(let type):
            return "Not a Blaster board file (type: \(type))"
        case .unsupportedVersion(let version):
            return "Unsupported board format version: \(version)"
        case .decodingFailed(let detail):
            return "Could not read board file: \(detail)"
        case .noPages:
            return "Board has no pages"
        }
    }
}

@MainActor
enum SceneImporter {

    struct ImportResult {
        let scene: BlasterScene
        let skippedKeys: [String]
        let newTileCount: Int
        let oversizedImages: [String]  // tile keys where imageData exceeded cap
        /// Existing tiles whose image was filled or replaced — the caller should
        /// invalidate the image resolver's cache for these so they re-render.
        let imageUpdatedKeys: [String]
        /// True when the import matched an existing scene by `sceneID` and
        /// updated it in place (rather than inserting a new scene).
        var wasUpdate: Bool = false
        /// True when the imported scene carries no author name — the caller may
        /// offer the receiver a local "from …" tag (`scene.receivedLabel`).
        var needsReceiverLabel: Bool = false
        /// Non-`.none` only from a conflict-detection call (`resolution == nil`
        /// while the local copy is edited): nothing was written, the caller must
        /// prompt and re-call with a resolution.
        var conflict: SceneImportConflict = .none

        /// What is odd about the scene that just landed, in the same vocabulary
        /// activation uses.
        ///
        /// Deliberately the *same* checks rather than a second set: a file is
        /// judged the same way whether it is arriving or being switched to, so
        /// the two layers cannot drift into disagreeing about what "broken"
        /// means. Nothing here is fatal. The scene is imported either way and
        /// the caregiver decides — which is why these are warnings on a landed
        /// import rather than reasons to refuse one.
        var warnings: [SceneActivation.Warning] = []

        /// Words this import created, for `undo`. Not a count: an undo that
        /// removes the board and leaves its vocabulary behind is a half-undo,
        /// and those words would sit in the caregiver's word list forever with
        /// nothing pointing at them.
        var newTileKeys: [String] = []

        /// The level a quiet refresh kept, when the file was at another one:
        /// an unedited copy keeps the level its caregiver set, and says so.
        var keptLevel: Int? = nil

        /// Whether `undo` is meaningful. False for an update, where the incoming
        /// content has already overwritten the copy that was there and deleting
        /// the scene would take the caregiver's own board with it.
        var isUndoable: Bool { !wasUpdate && conflict == .none }
    }

    /// An incoming update matches a scene the receiver has locally edited.
    enum SceneImportConflict: Equatable {
        case none
        /// A received copy edited here since it arrived.
        case modifiedExisting(name: String)
        /// A board with this id that was never received: made on this device
        /// (one of the author's own, coming back) or from before imports kept
        /// a baseline. There is no telling what changed, so the importer is
        /// asked, but not told they edited it.
        case neverImported(name: String)

        static func of(_ existing: BlasterScene) -> SceneImportConflict {
            existing.importedContentHash.isEmpty ? .neverImported(name: existing.name)
                : .modifiedExisting(name: existing.name)
        }
    }

    /// The board's level before and after Replace Mine, which opens it at the
    /// file's level; nil when it has no levels or the level would not change.
    static func levelChange(for data: Data, context: ModelContext) -> (yours: Int, file: Int)? {
        guard let exportable = try? JSONDecoder().decode(ExportableScene.self, from: data),
              let id = exportable.id, !id.isEmpty,
              let existing = (try? context.fetch(
                FetchDescriptor<BlasterScene>(predicate: #Predicate { $0.sceneID == id })))?.first,
              let yours = existing.effectiveRevealLevel else { return nil }
        let count = min(max(exportable.revealLevels ?? 0, 0), BlasterScene.maxRevealLevels)
        guard count > 0 else { return nil }
        let file = min(max(exportable.revealLevel ?? count, 1), count)
        return file == yours ? nil : (yours, file)
    }

    /// How to resolve a `.modifiedExisting` conflict.
    enum SceneImportResolution {
        case keepMine     // discard the incoming update; leave the local copy
        case takeUpdate   // overwrite the local copy in place (edits lost)
        case keepBoth     // import the update as a separate, locally-owned copy
    }

    /// Side-effect-free check: does importing `data` collide with a locally
    /// edited copy of the same scene? Lets the import sheet prompt before it
    /// writes anything.
    static func conflict(for data: Data, context: ModelContext) -> SceneImportConflict {
        guard let exportable = try? JSONDecoder().decode(ExportableScene.self, from: data),
              let incomingID = exportable.id, !incomingID.isEmpty,
              let existing = try? context.fetch(
                FetchDescriptor<BlasterScene>(predicate: #Predicate { $0.sceneID == incomingID })
              ).first
        else { return .none }
        // Empty baseline (legacy import) → can't prove it's unmodified → be safe.
        let modified = existing.importedContentHash.isEmpty
            || existing.contentHash != existing.importedContentHash
        return modified ? .of(existing) : .none
    }

    /// How the file's custom tiles relate to THIS device's vocabulary — used to
    /// preview the import and to drive per-word image-collision consent.
    struct ImportAnalysis {
        /// Keys not on the device — will be created.
        let newWords: [ExportableTile]
        /// On the device with NO custom image; the file carries one → auto-fill.
        let fillWords: [ExportableTile]
        /// On the device WITH a custom image, and the file carries a (different)
        /// one → needs the importer's consent; never replaced without it.
        let collisions: [ExportableTile]
        /// Words whose per-set art differs from a picture this device holds that
        /// this board did not supply — the caregiver's own, another board's, or
        /// stored before sources were recorded. Kept unless the importer chooses
        /// the board's pictures (`replaceArt`). A board's own earlier pictures
        /// are not listed: an update replaces those without asking.
        var artChanges: [ExportableTile] = []
    }

    /// Categorize the file's custom tiles against the device's tiles. Word
    /// identity (key/displayName/wordClass) is never changed by import; this only
    /// governs images.
    static func analyze(_ exportable: ExportableScene, deviceTiles: [TileModel],
                        variants: [TileArtVariant] = []) -> ImportAnalysis {
        let lookup = Dictionary(deviceTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let held = Dictionary(variants.map { ($0.slot, $0) }, uniquingKeysWith: { first, _ in first })
        let source = exportable.id ?? ""
        var artChanges: [ExportableTile] = []
        var newWords: [ExportableTile] = []
        var fillWords: [ExportableTile] = []
        var collisions: [ExportableTile] = []
        for tile in exportable.tiles ?? [] {
            if let existing = lookup[tile.key] {
                // Nothing to offer — neither a photo override nor set art.
                guard tile.imageData != nil || !(tile.art ?? []).isEmpty else { continue }
                // The consent prompt is about the *photo override*, the one image
                // a caregiver chose by hand and would notice being replaced. Set
                // art is canonical per-style art and merges by the fill-if-absent
                // rule in `importJSON`, which never overwrites.
                if tile.imageData != nil && existing.hasUserImage { collisions.append(tile) }
                else { fillWords.append(tile) }
            } else {
                newWords.append(tile)
            }
            let artKey = artKey(for: tile, device: lookup[tile.key])
            let differs = (tile.art ?? []).contains { entry in
                guard let data = Data(base64Encoded: entry.imageData), !data.isEmpty else { return false }
                let slot = TileArtVariant.slot(artKey, entry.imageSet, entry.look ?? "")
                return TileArtVariant.importAction(held: held[slot],
                                                   incoming: data, source: source) == .differs
            }
            if differs { artChanges.append(tile) }
        }
        return ImportAnalysis(newWords: newWords, fillWords: fillWords, collisions: collisions,
                              artChanges: artChanges)
    }

    /// How many of `newKeys` are another copy of a word already here under
    /// the board's language prefix (`ny-people` when `people` exists). Boards
    /// were built that way before pictures came by look; the import sheet
    /// warns that such a file is out of date. English boards have no prefix.
    static func languageForks(_ newKeys: [String], language: String, existing: Set<String>) -> Int {
        let base = BoardLanguage.base(language)
        guard !base.isEmpty, base != "en" else { return 0 }
        let prefix = base + "-"
        return newKeys.filter { $0.hasPrefix(prefix) && existing.contains(String($0.dropFirst(prefix.count))) }.count
    }

    /// The voice a board's voiceless clips are filed under: `board:<id>`.
    static func derivedVoice(boardID: String) -> String { "board:" + boardID }

    /// Write a word's incoming clips under the import rule (see step 4). A
    /// clip with no voice, from a board with an id, is filed under the
    /// board's derived voice; only a file with no id brings universal clips.
    ///
    /// A kit passes `deriveVoice: false`: it is the deliberate route for
    /// universal clips (§12), so its voiceless clips stay universal.
    static func applyAudio(_ clips: [ExportableTileAudio], to tileKey: String, source: String,
                           mayReplace: Bool, deriveVoice: Bool = true, context: ModelContext) {
        for clip in clips {
            guard let data = Data(base64Encoded: clip.audioData), !data.isEmpty,
                  data.count <= TileAudioVariant.maxClipSize else { continue }
            let language = clip.language.trimmingCharacters(in: .whitespacesAndNewlines)
            let voiceKey = clip.voiceKey.isEmpty && !source.isEmpty && deriveVoice
                ? derivedVoice(boardID: source) : clip.voiceKey
            let held = TileAudioVariant.held(tileKey: tileKey, languageRaw: language,
                                             voiceKey: voiceKey, context: context)
            if let held {
                if held.audioData == data {
                    // The same clip, stored before it had a source: this board adopts it.
                    if held.sourceID.isEmpty, !source.isEmpty, mayReplace { held.sourceID = source }
                    continue
                }
                guard mayReplace, !source.isEmpty, held.sourceID == source else { continue }
            }
            TileAudioVariant.upsert(tileKey: tileKey, languageRaw: language, voiceKey: voiceKey,
                                    audioData: data, source: source,
                                    provenance: clip.provenance ?? "", license: clip.license ?? "",
                                    context: context)
        }
    }

    /// The key a tile's picture is stored under. A page cover arrives as
    /// `page_farm` aliasing `packcover_farm`; storing under `page_farm` put the
    /// sender's art where the recipient never looks, so a shared board reported
    /// the same covers missing art forever.
    static func artKey(for incoming: ExportableTile, device: TileModel?) -> String {
        device?.artKey
            ?? (incoming.bundleImage?.isEmpty == false ? incoming.bundleImage! : incoming.key)
    }

    /// Install a template carried inside a scene's file (`ExportableScene.templates`).
    ///
    /// Added when the device lacks it. An installed copy is updated only when
    /// the carried one is newer — a scene shared long ago must not roll a
    /// template back — and never when it is this device's own (not imported):
    /// its author edits it, a file does not.
    static func installCarried(_ template: ExportableScene, context: ModelContext,
                               sourceURL: String = "") throws {
        guard let id = template.id, !id.isEmpty else { return }
        let installed = (try? context.fetch(
            FetchDescriptor<BlasterScene>(predicate: #Predicate { $0.sceneID == id })
        ))?.first
        if let installed {
            guard installed.isImported,
                  let modified = template.modified, modified > installed.lastModified else { return }
        }
        var carried = template
        carried.templates = nil
        // A received template is read-only, so it has nothing of the
        // receiver's to keep: the newer version replaces it.
        _ = try importJSON(SceneExporter.encode(carried), context: context, sourceURL: sourceURL,
                           resolution: installed?.isLockedTemplate == true ? .takeUpdate : .keepMine,
                           asCarried: true)
    }

    /// Install a Me page carried inside another's file
    /// (`ExportableScene.includes`): added when missing, updated when the
    /// carried copy is newer. A received Me page is its author's to change,
    /// so the newer one replaces it; this device's own is never touched.
    /// Not marked carried: a carried template is removed with the last scene
    /// built on it, and nothing is built on a Me page.
    static func installIncluded(_ included: ExportableScene, context: ModelContext,
                                sourceURL: String = "") throws {
        guard let id = included.id, id.hasPrefix("me-") else { return }
        let installed = (try? context.fetch(
            FetchDescriptor<BlasterScene>(predicate: #Predicate { $0.sceneID == id })
        ))?.first
        if let installed {
            guard installed.isImported,
                  let modified = included.modified, modified > installed.lastModified else { return }
        }
        var carried = included
        carried.includes = nil
        carried.templates = nil
        _ = try importJSON(SceneExporter.encode(carried), context: context, sourceURL: sourceURL,
                           resolution: installed == nil ? nil : .takeUpdate)
    }

    /// Install a topic board carried inside a Me page's file: added when
    /// missing, updated when the carried copy is newer and the installed one
    /// is a received copy nobody here has edited. This device's own board, or
    /// a received one edited here, is left as it is.
    static func installTopic(_ topic: ExportableScene, context: ModelContext,
                             sourceURL: String = "") throws {
        guard let id = topic.id, !id.isEmpty else { return }
        let installed = (try? context.fetch(
            FetchDescriptor<BlasterScene>(predicate: #Predicate { $0.sceneID == id })
        ))?.first
        if let installed {
            let edited = installed.importedContentHash.isEmpty
                || installed.contentHash != installed.importedContentHash
            guard installed.isImported, !edited,
                  let modified = topic.modified, modified > installed.lastModified else { return }
        }
        _ = try importJSON(SceneExporter.encode(topic), context: context, sourceURL: sourceURL,
                           resolution: installed == nil ? nil : .takeUpdate)
    }

    /// Import a scene from JSON data.
    /// - Parameters:
    ///   - data: Raw JSON data in the ExportableScene format.
    ///   - context: The ModelContext to insert new objects into.
    /// - Returns: An ImportResult with the new scene and any warnings.
    static func importJSON(_ data: Data,
                           context: ModelContext,
                           sourceURL: String = "",
                           acceptedImageCollisions: Set<String> = [],
                           replaceArt: Bool = false,
                           resolution: SceneImportResolution? = nil,
                           asCarried: Bool = false) throws -> ImportResult {
        let decoder = JSONDecoder()
        let exportable: ExportableScene
        do {
            exportable = try decoder.decode(ExportableScene.self, from: data)
        } catch {
            throw SceneImportError.decodingFailed(error.localizedDescription)
        }

        // Validate type
        guard exportable.type == BlasterSceneFormat.mediaType else {
            throw SceneImportError.invalidType(exportable.type)
        }

        // Validate version (accept any 1.x.x)
        guard exportable.version.hasPrefix("1.") else {
            throw SceneImportError.unsupportedVersion(exportable.version)
        }

        guard !exportable.pages.isEmpty else {
            throw SceneImportError.noPages
        }

        // The templates a scene is built on travel inside its file. They go
        // in first, farthest first, so the scene finds them when it lands.
        for template in (exportable.templates ?? []).reversed() {
            try installCarried(template, context: context, sourceURL: sourceURL)
        }
        // A Me page's topic boards travel inside it too, so its My Topics
        // open; then the Me pages it includes.
        for topic in exportable.topics ?? [] {
            try installTopic(topic, context: context, sourceURL: sourceURL)
        }
        for included in (exportable.includes ?? []).reversed() {
            try installIncluded(included, context: context, sourceURL: sourceURL)
        }

        // The board's id, which is also where its pictures come from.
        let incomingID = exportable.id ?? ""

        // Dedupe by sceneID: a scene already present with the same id is the SAME
        // published scene — refresh it in place (upgrade to the incoming version)
        // rather than piling up duplicate imports. Local flags (isActive/isDefault)
        // and the receiver's own `receivedLabel` are preserved.
        let existing: BlasterScene? = incomingID.isEmpty ? nil : (try? context.fetch(
            FetchDescriptor<BlasterScene>(predicate: #Predicate { $0.sceneID == incomingID })
        ))?.first

        // Has the receiver edited their existing copy since importing it?
        let isModified = existing.map {
            $0.importedContentHash.isEmpty || $0.contentHash != $0.importedContentHash
        } ?? false

        // Pictures are replaced only when this import is the one that lands.
        // An edited copy that is kept (or not yet decided on) keeps its
        // pictures too; so does a fork, which leaves the edited copy beside it.
        let artMayReplace = !(existing != nil && isModified && resolution != .takeUpdate)

        // Fetch existing tiles + categorize the file's custom tiles.
        let deviceTiles = try context.fetch(FetchDescriptor<TileModel>())
        var tileLookup = Dictionary(deviceTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let analysis = analyze(exportable, deviceTiles: deviceTiles)

        var newTileCount = 0
        var newTileKeys: [String] = []
        var oversizedImages: [String] = []
        var imageUpdatedKeys: [String] = []

        // Decode a tile's photo override if present and within the size cap.
        func decodedImage(_ tile: ExportableTile) -> Data? {
            guard let base64 = tile.imageData, let decoded = Data(base64Encoded: base64) else { return nil }
            guard decoded.count <= BlasterSceneFormat.maxImageDataSize else {
                oversizedImages.append(tile.key)
                return nil
            }
            return decoded
        }

        // What this device holds per (picture, set), and where it came from:
        // a gap is filled, this board's own earlier picture is updated, and
        // anything else is replaced only with the importer's consent.
        let existingVariants = (try? context.fetch(FetchDescriptor<TileArtVariant>())) ?? []
        var heldVariants = Dictionary(existingVariants.map { ($0.slot, $0) },
                                      uniquingKeysWith: { first, _ in first })

        /// Apply a tile's per-set art.
        ///
        /// **Set art must never land in `userImageData`.** That field is the
        /// camera-photo override, and `TileImageResolver.image(for:)` consults it
        /// ahead of every image set — so a tile filled that way would render the
        /// *sender's* style forever, ignoring the recipient's choice, on every
        /// device they own. It belongs in `TileArtVariant`, keyed by the set it
        /// was drawn for, which is exactly how a custom word's art is stored
        /// natively.
        /// The file's word type, filled only where the recipient has none and the
        /// bundle has no answer, so it never overrides a correction or a bundled word.
        func applyPartOfSpeech(_ incoming: ExportableTile, to tile: TileModel) {
            guard tile.partOfSpeechRaw.isEmpty,
                  PartOfSpeechIndex.bundledPartOfSpeech(for: tile.key) == nil,
                  let raw = incoming.partOfSpeech, let pos = PartOfSpeech(rawValue: raw) else { return }
            tile.storedPartOfSpeech = pos
            PartOfSpeechIndex.setStored(pos, for: tile.key)
        }

        func applyArt(_ incoming: ExportableTile) {
            for entry in incoming.art ?? [] {
                guard let decoded = Data(base64Encoded: entry.imageData), !decoded.isEmpty else { continue }
                guard decoded.count <= BlasterSceneFormat.maxImageDataSize else {
                    if !oversizedImages.contains(incoming.key) { oversizedImages.append(incoming.key) }
                    continue
                }
                let artKey = Self.artKey(for: incoming, device: tileLookup[incoming.key])
                // A picture for a look lands in that layer, so a Malawian
                // `dress` never replaces the universal one.
                let look = entry.look ?? ""
                let slot = TileArtVariant.slot(artKey, entry.imageSet, look)
                let held = heldVariants[slot]
                switch TileArtVariant.importAction(held: held, incoming: decoded, source: incomingID) {
                case .fill:
                    break
                case .update:
                    guard artMayReplace else { continue }
                case .differs:
                    guard artMayReplace, replaceArt else { continue }
                case .same:
                    // Already this picture. One stored before sources were
                    // recorded is adopted, so this board's next update reaches it.
                    if let held, held.sourceID.isEmpty, !incomingID.isEmpty, artMayReplace {
                        held.sourceID = incomingID
                    }
                    continue
                }
                heldVariants[slot] = TileArtVariant.upsert(tileKey: artKey,
                                                           imageSet: ImageSetID(entry.imageSet),
                                                           look: look,
                                                           imageData: decoded,
                                                           source: incomingID,
                                                           context: context)
                if !imageUpdatedKeys.contains(incoming.key) { imageUpdatedKeys.append(incoming.key) }
            }
        }

        // 1. New words → create the tile (with image if carried).
        for incoming in analysis.newWords {
            let tile = TileModel(key: incoming.key, value: incoming.displayName, wordClass: incoming.wordClass)
            if let image = decodedImage(incoming) { tile.userImageData = image }
            // Where this tile's picture actually lives. A page link for a bundled
            // pack aliases `packcover_<slug>`; without this the alias is lost and
            // the cover resolves against the tile's own key, which has no art —
            // so every page link on Home arrives as a letter placeholder.
            //
            // Applied only to NEW tiles. An existing tile's alias is the
            // recipient's own arrangement and a shared file does not get to
            // repoint it, the same rule art and display names already follow.
            if let alias = incoming.bundleImage, !alias.isEmpty {
                tile.bundleImage = alias
            }
            applyPartOfSpeech(incoming, to: tile)
            tile.sourceID = incomingID   // this board brought it (Footprint)
            context.insert(tile)
            tileLookup[tile.key] = tile
            newTileCount += 1
            newTileKeys.append(tile.key)
            applyArt(incoming)
        }

        // 2. Fill-if-empty → existing tile has no image; apply the shared one.
        for incoming in analysis.fillWords {
            guard let tile = tileLookup[incoming.key] else { continue }
            applyPartOfSpeech(incoming, to: tile)
            if !tile.hasUserImage, let image = decodedImage(incoming) {
                tile.userImageData = image
                imageUpdatedKeys.append(incoming.key)
            }
            applyArt(incoming)
        }

        // 3. Collisions → only replace where the importer consented. Word
        //    identity is never touched.
        for incoming in analysis.collisions {
            guard let tile = tileLookup[incoming.key] else { continue }
            if acceptedImageCollisions.contains(incoming.key), let image = decodedImage(incoming) {
                tile.userImageData = image
                imageUpdatedKeys.append(incoming.key)
            }
            // Canonical art merges regardless of the photo decision: the two are
            // different layers, and declining a photo swap is not a reason to
            // withhold art for a set the recipient has none for.
            applyArt(incoming)
        }

        // 4. Recorded clips, for every word the file describes — a system word
        //    travels in `tiles` just to carry them. The art rule without the
        //    consent toggle: fill a gap, update this board's own clip, never
        //    replace one made here or brought by another board.
        for incoming in exportable.tiles ?? [] {
            applyAudio(incoming.audio ?? [], to: incoming.key, source: incomingID,
                       mayReplace: artMayReplace, context: context)
        }

        // Build pages as inline PageSpec values. Tiles missing from the import
        // are reported in `skippedKeys` and dropped from their page.
        var skippedKeys: [String] = []
        let pages: [PageSpec] = exportable.pages.map { exportPage in
            let tiles: [TileEntry] = exportPage.tiles.compactMap { exportTile in
                // A gap names no word, so it is neither looked up nor reported
                // as skipped. Its incoming key is kept: the sender already made
                // it unique within the page, which is all identity needs.
                if TileEntry(key: exportTile.key).isSpacer {
                    return TileEntry(key: exportTile.key, link: "", isAudible: false)
                }
                guard tileLookup[exportTile.key] != nil else {
                    if !skippedKeys.contains(exportTile.key) {
                        skippedKeys.append(exportTile.key)
                    }
                    return nil
                }
                return exportTile.entry
            }
            // A cover this device has no tile for falls back to the default.
            let cover = exportPage.cover.flatMap { tileLookup[$0] == nil ? nil : $0 } ?? ""
            return PageSpec(key: exportPage.key,
                            displayName: exportPage.displayName ?? "",
                            tiles: tiles, cover: cover,
                            shadows: exportPage.shadows ?? "",
                            barPlacement: exportPage.barPlacement,
                            artLook: exportPage.look)
        }
        // The scene's own row 1 travels as a page with the reserved key; the
        // `pages` setter leaves it out, so it is put back as the row.
        let importedRow = pages.first { $0.key == BlasterScene.rowPageKey }

        // Decentralized identity carried in the file (absent on legacy exports).
        let incomingSlug = exportable.slug ?? (incomingID.isEmpty ? "" : SceneIdentity.slug(from: exportable.name))
        let incomingVersion = exportable.sceneVersion ?? ""
        let incomingAuthor = exportable.authorName ?? ""


        // Only a grid this build knows; an unknown one is treated as undeclared.
        let incomingDesignedFor = exportable.designedFor
            .flatMap(DesignedLayout.init(rawValue:))?.rawValue ?? ""
        // Any tag is kept, listed or not: the board says what language it is.
        let incomingLanguage = exportable.language?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // A board whose clips name no voice gets one from its id, so they stay
        // its own: stored with no voice they would be universal and play on
        // every board in the language (docs/design-recorded-audio.md §12).
        let namedVoice = exportable.voice?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasVoicelessClips = (exportable.tiles ?? []).contains { ($0.audio ?? []).contains { $0.voiceKey.isEmpty } }
        let incomingVoice = namedVoice.isEmpty && hasVoicelessClips && !incomingID.isEmpty
            ? Self.derivedVoice(boardID: incomingID) : namedVoice

        // Levels, clamped to what this build supports. A new copy opens at the
        // file's level, and so does "Replace Mine with the Update" — the receiver
        // asked for the file, level included. A quiet refresh of an unedited copy
        // keeps the level its caregiver set (see `applyLevelDeclaration`).
        let incomingLevels = min(max(exportable.revealLevels ?? 0, 0), BlasterScene.maxRevealLevels)
        func applyLevels(_ s: BlasterScene, takeFileLevel: Bool = false) {
            s.applyLevelDeclaration(count: incomingLevels, initial: exportable.revealLevel)
            if takeFileLevel, incomingLevels > 0 {
                s.setRevealLevel(exportable.revealLevel ?? incomingLevels)
            }
        }

        // A scene this device authored, coming back (a reinstall, a file sent
        // to oneself), is its own again: not imported, so a template of its
        // own stays editable here.
        let myAuthorID = DeviceProfileStore.current(context: context)?.authorID ?? ""
        let isOwnScene = !myAuthorID.isEmpty && incomingID.hasPrefix(myAuthorID + "/")

        // Template fields, and the sender's last change: written after the
        // pages, whose setter stamps now.
        func applyTemplateFields(_ s: BlasterScene) {
            s.isTemplate = exportable.isTemplate ?? false
            s.templateID = exportable.templateID ?? ""
            if let modified = exportable.modified { s.lastModified = modified }
        }

        // Apply `pages` + file metadata to a scene in place.
        func refresh(_ s: BlasterScene, takeFileLevel: Bool = false) {
            s.name = exportable.name
            s.descriptionText = exportable.description
            s.homePageKey = exportable.homePageKey
            s.slug = incomingSlug
            s.sceneVersion = incomingVersion
            s.authorName = incomingAuthor
            s.isImported = !isOwnScene
            s.sourceURL = sourceURL
            s.pages = pages
            s.ownRow = importedRow
            s.designedFor = incomingDesignedFor
            s.languageRaw = incomingLanguage
            s.voiceKey = incomingVoice
            s.kitIDs = exportable.kits ?? []
            applyLevels(s, takeFileLevel: takeFileLevel)
            applyTemplateFields(s)
        }

        let scene: BlasterScene
        let wasUpdate: Bool
        var keptLevel: Int?

        if let existing, isModified {
            // The local copy diverged from what was imported. Never silently
            // clobber it — the caller prompts (keep mine / take update / keep both).
            switch resolution {
            case .none, .keepMine:
                // No write. `.none` reports the conflict so the caller can prompt.
                return ImportResult(
                    scene: existing, skippedKeys: skippedKeys, newTileCount: newTileCount,
                    oversizedImages: oversizedImages, imageUpdatedKeys: imageUpdatedKeys,
                    wasUpdate: false, needsReceiverLabel: false,
                    conflict: resolution == nil ? .of(existing) : .none)
            case .takeUpdate:
                refresh(existing, takeFileLevel: true)
                existing.importedContentHash = existing.contentHash
                scene = existing; wasUpdate = true
            case .keepBoth:
                // Fork: a new, locally-owned scene under this device's author id
                // so it doesn't collide with the edited copy (which keeps the id).
                let fork = BlasterScene(name: "\(exportable.name) (update)",
                                        descriptionText: exportable.description,
                                        homePageKey: exportable.homePageKey)
                fork.isImported = true
                fork.sourceURL = sourceURL
                fork.authorName = incomingAuthor
                fork.pages = pages
                fork.ownRow = importedRow
                fork.designedFor = incomingDesignedFor
                fork.languageRaw = incomingLanguage
                fork.voiceKey = incomingVoice
                fork.kitIDs = exportable.kits ?? []
                applyLevels(fork)
                // A fork is a new scene: built on the same template, but not
                // one itself (its id is not the one others are built on).
                fork.templateID = exportable.templateID ?? ""
                fork.ensureIdentity(authorID: DeviceProfileStore.ensureAuthorID(context: context),
                                    authorName: incomingAuthor)
                fork.importedContentHash = fork.contentHash
                try context.transaction { context.insert(fork) }
                scene = fork; wasUpdate = false
            }
        } else if let existing {
            // Clean re-import (unmodified) → refresh in place; no duplicate.
            refresh(existing)
            if let kept = existing.effectiveRevealLevel, let sent = exportable.revealLevel,
               sent != kept { keptLevel = kept }
            existing.importedContentHash = existing.contentHash
            scene = existing; wasUpdate = true
        } else {
            // Brand-new import.
            let newScene = BlasterScene(
                name: exportable.name,
                descriptionText: exportable.description,
                homePageKey: exportable.homePageKey
            )
            newScene.isImported = !isOwnScene
            newScene.sourceURL = sourceURL
            newScene.sceneID = incomingID
            newScene.slug = incomingSlug
            newScene.sceneVersion = incomingVersion
            newScene.authorName = incomingAuthor
            newScene.pages = pages
            newScene.ownRow = importedRow
            newScene.designedFor = incomingDesignedFor
            newScene.languageRaw = incomingLanguage
            newScene.voiceKey = incomingVoice
            newScene.kitIDs = exportable.kits ?? []
            applyLevels(newScene)
            applyTemplateFields(newScene)
            newScene.importedContentHash = newScene.contentHash
            try context.transaction { context.insert(newScene) }
            scene = newScene; wasUpdate = false
        }

        // A template brought by a scene built on it is carried — not one of
        // the receiver's scenes — unless it already was one. Its own file,
        // opened on purpose, makes it theirs.
        if asCarried {
            if !wasUpdate { scene.isCarriedTemplate = true }
        } else {
            scene.isCarriedTemplate = false
        }

        // Judge what landed, not what was in the file: `pages` has already had
        // unknown words dropped, so these are the faults that survive into the
        // board the child would actually see.
        //
        // `try?` is not laziness — the one throwing case is `noPages`, which is
        // refused far above, so a throw here is unreachable by construction.
        let vocabulary = Set(tileLookup.keys)
        let warnings = (try? SceneActivation.check(scene, vocabulary: vocabulary))?.warnings ?? []

        return ImportResult(
            scene: scene,
            skippedKeys: skippedKeys,
            newTileCount: newTileCount,
            oversizedImages: oversizedImages,
            imageUpdatedKeys: imageUpdatedKeys,
            wasUpdate: wasUpdate,
            // Only offer a "from …" tag when we actually created a NEW,
            // non-first-party scene with no author — not on a refresh of a scene
            // already present, and never for BlasterAI content.
            needsReceiverLabel: !wasUpdate && incomingAuthor.isEmpty && !scene.isFirstParty,
            warnings: warnings,
            newTileKeys: newTileKeys,
            keptLevel: keptLevel
        )
    }

    /// Remove what an import just added.
    ///
    /// Offered when a scene lands with something wrong with it. The alternative
    /// — telling the caregiver their new board is broken and leaving them to
    /// find and delete it themselves — is how a word list fills with debris from
    /// files that were never any good.
    ///
    /// Takes the words with it. They were created by this import and nothing
    /// else can be pointing at them yet, so leaving them would strand vocabulary
    /// the caregiver never chose and cannot easily account for.
    ///
    /// Refuses an update, where "undo" has no meaning: the incoming content has
    /// already replaced what was there, deleting the scene would delete the
    /// caregiver's own board, and this cannot put the old version back.
    @MainActor
    static func undo(_ result: ImportResult, context: ModelContext) throws {
        guard result.isUndoable else { return }
        let owner = result.scene.sceneID
        guard !owner.isEmpty else {
            try undoUnstamped(result, context: context)
            return
        }
        // Everything this board brought that no other board uses: its new
        // words, its pictures and its clips, by owner stamp — never a shared
        // alias's art that another word still draws from (`Footprint`).
        let plan = Footprint.plan(owner: owner, removing: [result.scene], context: context)
        try context.transaction {
            context.delete(result.scene)
            Footprint.apply(plan, context: context)
        }
    }

    /// Undo for a file with no board id, whose words and pictures carry no
    /// stamp: the words this import created, and the art filed under them.
    /// Art variants are keyed by tile key rather than by a relationship, so
    /// they do not cascade — they have to go explicitly, or they outlive the
    /// word and silently re-attach to a later word that reuses the key.
    @MainActor
    private static func undoUnstamped(_ result: ImportResult, context: ModelContext) throws {
        let keys = Set(result.newTileKeys)
        let tiles = ((try? context.fetch(FetchDescriptor<TileModel>())) ?? [])
            .filter { keys.contains($0.key) }
        let artKeys = Set(tiles.map(\.artKey))
        let variants = ((try? context.fetch(FetchDescriptor<TileArtVariant>())) ?? [])
            .filter { artKeys.contains($0.tileKey) && $0.sourceID.isEmpty }
        try context.transaction {
            context.delete(result.scene)
            for variant in variants { context.delete(variant) }
            TileAudioVariant.deleteTakes(of: keys, context: context)
            for tile in tiles { context.delete(tile) }
        }
    }

    /// Parse ExportableScene from JSON data without importing — for preview purposes.
    static func preview(_ data: Data) throws -> ExportableScene {
        let decoder = JSONDecoder()
        let exportable: ExportableScene
        do {
            exportable = try decoder.decode(ExportableScene.self, from: data)
        } catch {
            throw SceneImportError.decodingFailed(error.localizedDescription)
        }
        guard exportable.type == BlasterSceneFormat.mediaType else {
            throw SceneImportError.invalidType(exportable.type)
        }
        guard exportable.version.hasPrefix("1.") else {
            throw SceneImportError.unsupportedVersion(exportable.version)
        }
        return exportable
    }
}
