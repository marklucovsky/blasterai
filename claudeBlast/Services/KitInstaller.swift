// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  KitInstaller.swift
//  claudeBlast
//
//  Install, update and uninstall a `.blasterkit`
//  (docs/design-localization-packs.md).
//

import Foundation
import SwiftData

enum KitImportError: LocalizedError, Equatable {
    case decodingFailed(String)
    case invalidType(String)
    case unsupportedVersion(String)
    case missingID
    case unknownKind(String)
    case languageKitNeedsLanguage
    case languageKitNeedsLabels
    case lookKitNeedsLook
    /// A look kit carries pictures only.
    case lookKitCarries([String])
    case olderThanInstalled(installed: String, incoming: String)

    var errorDescription: String? {
        switch self {
        case .decodingFailed(let detail): "This kit file could not be read. \(detail)"
        case .invalidType(let type): "This is not a kit file (\(type))."
        case .unsupportedVersion(let v): "This kit needs a newer BlasterAI (format \(v))."
        case .missingID: "This kit has no id."
        case .unknownKind(let k): "This kit is of a kind this BlasterAI does not know (\(k))."
        case .languageKitNeedsLanguage: "A language kit must name its language."
        case .languageKitNeedsLabels: "A language kit must carry its labels."
        case .lookKitNeedsLook: "A look kit must name its look."
        case .lookKitCarries(let what):
            "A look kit carries pictures only, and this one also has \(what.joined(separator: ", "))."
        case .olderThanInstalled(let installed, let incoming):
            "Version \(installed) is already installed, newer than this file's \(incoming)."
        }
    }
}

@MainActor
enum KitInstaller {

    /// What installing a file would do here.
    enum Standing: Equatable {
        case new
        case update(from: String)
        case same
        case older(installed: String)
    }

    struct Result {
        var kit: Kit
        var boards: [BlasterScene]
        var newWords: Int
        var pictures: Int
        var sounds: Int
        var wasUpdate: Bool
        /// What an update took away because the new version no longer brings it.
        var removed: FootprintPlan
    }

    // MARK: - Reading

    static func decode(_ data: Data) throws -> ExportableKit {
        let file: ExportableKit
        do {
            file = try JSONDecoder().decode(ExportableKit.self, from: data)
        } catch {
            throw KitImportError.decodingFailed(error.localizedDescription)
        }
        try validate(file)
        return file
    }

    static func encode(_ kit: ExportableKit) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(kit)
    }

    /// The flavor rules (docs/design-localization-packs.md, "Kit flavors").
    static func validate(_ file: ExportableKit) throws {
        guard file.type == BlasterKitFormat.mediaType else { throw KitImportError.invalidType(file.type) }
        guard file.version.hasPrefix("1.") else { throw KitImportError.unsupportedVersion(file.version) }
        guard !file.kit.id.trimmingCharacters(in: .whitespaces).isEmpty else { throw KitImportError.missingID }
        guard let kind = KitKind(rawValue: file.kit.kind) else { throw KitImportError.unknownKind(file.kit.kind) }
        switch kind {
        case .language:
            guard !(file.kit.language ?? "").isEmpty else { throw KitImportError.languageKitNeedsLanguage }
            guard !(file.labels ?? [:]).isEmpty else { throw KitImportError.languageKitNeedsLabels }
        case .look:
            guard !(file.kit.look ?? "").isEmpty else { throw KitImportError.lookKitNeedsLook }
            var carries: [String] = []
            if !(file.labels ?? [:]).isEmpty || !(file.pageTitles ?? [:]).isEmpty { carries.append("labels") }
            let tiles = file.tiles ?? []
            if tiles.contains(where: { !($0.audio ?? []).isEmpty }) { carries.append("sounds") }
            if !(file.boards ?? []).isEmpty { carries.append("boards") }
            if !(file.kit.voice ?? "").isEmpty, !carries.contains("sounds") { carries.append("sounds") }
            if !carries.isEmpty { throw KitImportError.lookKitCarries(carries) }
        }
    }

    static func standing(_ file: ExportableKit, context: ModelContext) -> Standing {
        guard let installed = Kit.find(file.kit.id, context: context) else { return .new }
        if Kit.isNewer(file.kit.version, than: installed.version) { return .update(from: installed.version) }
        if Kit.isNewer(installed.version, than: file.kit.version) { return .older(installed: installed.version) }
        // The release of a version replaces a test build of it.
        if installed.channel == Kit.testChannel, file.kit.channel != Kit.testChannel {
            return .update(from: installed.versionLine)
        }
        return .same
    }

    // MARK: - Install / update

    /// Install the kit, or update the installed one in place. Re-installing
    /// the same version repairs it; an older version is refused. `data` is the
    /// file itself, kept as it arrived so the kit can be passed on.
    @discardableResult
    static func install(_ file: ExportableKit, data: Data? = nil, store: KitFileStore = .shared,
                        context: ModelContext) throws -> Result {
        try validate(file)
        let manifest = file.kit
        let kitID = manifest.id
        let owner = Kit.owner(kitID)

        if case .older(let installed) = standing(file, context: context) {
            throw KitImportError.olderThanInstalled(installed: installed, incoming: manifest.version)
        }

        let labels = KitLabelTable(words: file.labels ?? [:], pages: file.pageTitles ?? [:])
        let existing = Kit.find(kitID, context: context)
        let kit: Kit
        if let existing {
            kit = existing
        } else {
            kit = Kit(kitID: kitID, kind: KitKind(rawValue: manifest.kind) ?? .language,
                      version: manifest.version, name: manifest.name)
            context.insert(kit)
        }
        kit.kindRaw = manifest.kind
        kit.version = manifest.version
        kit.name = manifest.name
        kit.language = manifest.language ?? ""
        kit.look = manifest.look ?? ""
        kit.extends = manifest.extends ?? ""
        kit.reviewed = manifest.reviewed ?? false
        kit.authorName = manifest.authorName ?? ""
        kit.voice = manifest.voice ?? ""
        kit.released = manifest.released ?? ""
        kit.channel = manifest.channel ?? ""
        kit.goal = manifest.goal ?? ""
        kit.notice = manifest.notice ?? ""
        kit.installed = .now
        kit.labels = labels

        // Words, pictures and sounds, stamped as the kit's.
        let tiles = (try? context.fetch(FetchDescriptor<TileModel>())) ?? []
        var byKey = Dictionary(tiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var newWords = 0, pictures = 0, sounds = 0
        var providedArt = Set<String>()
        var providedClips = Set<String>()
        var providedWords = Set<String>()

        for incoming in file.tiles ?? [] {
            providedWords.insert(incoming.key)
            if byKey[incoming.key] == nil {
                let tile = TileModel(key: incoming.key, value: incoming.displayName,
                                     wordClass: incoming.wordClass)
                if let alias = incoming.bundleImage, !alias.isEmpty { tile.bundleImage = alias }
                if let raw = incoming.partOfSpeech, let pos = PartOfSpeech(rawValue: raw) {
                    tile.storedPartOfSpeech = pos
                    PartOfSpeechIndex.setStored(pos, for: tile.key)
                }
                tile.sourceID = owner
                context.insert(tile)
                byKey[tile.key] = tile
                newWords += 1
            }
            let artKey = SceneImporter.artKey(for: incoming, device: byKey[incoming.key])
            for entry in incoming.art ?? [] {
                guard let data = Data(base64Encoded: entry.imageData), !data.isEmpty,
                      data.count <= BlasterSceneFormat.maxImageDataSize else { continue }
                let look = entry.look ?? ""
                providedArt.insert(TileArtVariant.slot(artKey, entry.imageSet, look))
                let held = TileArtVariant.held(tileKey: artKey, imageSetRaw: entry.imageSet,
                                               look: look, context: context)
                switch TileArtVariant.importAction(held: held, incoming: data, source: owner) {
                case .fill, .update:
                    TileArtVariant.upsert(tileKey: artKey, imageSet: ImageSetID(entry.imageSet),
                                          look: look, imageData: data, source: owner, context: context)
                    pictures += 1
                case .same:
                    // A picture stored before it had an owner is adopted.
                    if let held, held.sourceID.isEmpty { held.sourceID = owner }
                    pictures += 1
                case .differs:
                    // Another board's or this device's own picture: never replaced.
                    continue
                }
            }
            for clip in incoming.audio ?? [] {
                providedClips.insert("\(incoming.key)\u{1}\(clip.language)\u{1}\(clip.voiceKey)")
            }
            let clips = incoming.audio ?? []
            SceneImporter.applyAudio(clips, to: incoming.key, source: owner, mayReplace: true,
                                     deriveVoice: false, context: context)
            sounds += clips.count
        }

        // The kit's own boards: system-owned, so read-only (an edit copies),
        // rewritten in place by an update, collapsed across devices.
        var boards: [BlasterScene] = []
        for board in file.boards ?? [] {
            boards.append(try installBoard(board, kitID: kitID, context: context))
        }
        // Boards an earlier version brought and this one does not.
        let keptKeys = Set(boards.map(\.systemSceneKey))
        let dropped = kitBoards(kitID, context: context).filter { !keptKeys.contains($0.systemSceneKey) }

        // An update takes what the new version no longer brings. A word a
        // board still places stays, with its pictures and sounds.
        var removed = FootprintPlan(owner: owner)
        if existing != nil {
            try delete(dropped, context: context)
            removed = leftovers(owner: owner, removing: dropped, keepingWords: providedWords,
                                keepingArt: providedArt, keepingClips: providedClips, context: context)
            Footprint.apply(removed, context: context)
        }
        try context.save()
        // A file that can't be kept costs only sharing it from here offline.
        if let data { try? store.save(data, kitID: kitID, version: kit.version, channel: kit.channel) }

        return Result(kit: kit, boards: boards, newWords: newWords, pictures: pictures,
                      sounds: sounds, wasUpdate: existing != nil, removed: removed)
    }

    private static func installBoard(_ board: ExportableScene, kitID: String,
                                     context: ModelContext) throws -> BlasterScene {
        let boardKey = Kit.boardKey(kitID: kitID, board: board.slug ?? board.id ?? board.name)
        // The kit's boards carry no words of their own: the kit brought them.
        var carried = board
        carried.tiles = nil
        if carried.id == nil || carried.id?.isEmpty == true { carried.id = "kits.blasterai.app/\(boardKey)" }
        let result = try SceneImporter.importJSON(SceneExporter.encode(carried), context: context,
                                                  resolution: .takeUpdate)
        let scene = result.scene
        scene.systemSceneKey = boardKey
        var kits = board.kits ?? []
        if !kits.contains(kitID) { kits.insert(kitID, at: 0) }
        scene.kitIDs = kits
        scene.importedContentHash = scene.contentHash
        return scene
    }

    // MARK: - Dependents and uninstall

    /// A kit's own boards (`kit:<id>/…`).
    static func kitBoards(_ kitID: String, context: ModelContext) -> [BlasterScene] {
        let prefix = Kit.owner(kitID) + "/"
        return ((try? context.fetch(FetchDescriptor<BlasterScene>())) ?? [])
            .filter { $0.systemSceneKey.hasPrefix(prefix) }
    }

    /// Boards (not the kit's own) and look kits that depend on `kitID`.
    static func dependents(of kitID: String, context: ModelContext) -> (boards: [BlasterScene], kits: [Kit]) {
        let prefix = Kit.owner(kitID) + "/"
        let boards = ((try? context.fetch(FetchDescriptor<BlasterScene>())) ?? [])
            .filter { $0.kitIDs.contains(kitID) && !$0.systemSceneKey.hasPrefix(prefix) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let kits = Kit.all(in: context).filter { $0.extends == kitID && $0.kitID != kitID }
        return (boards, kits)
    }

    /// What uninstalling would take: the kit's boards, and its words,
    /// pictures and sounds, except a word a remaining board places (which
    /// keeps its pictures and sounds with it).
    static func uninstallPlan(_ kitID: String, context: ModelContext) -> (boards: [BlasterScene], rows: FootprintPlan) {
        let boards = kitBoards(kitID, context: context)
        let rows = leftovers(owner: Kit.owner(kitID), removing: boards, keepingWords: [],
                             keepingArt: [], keepingClips: [], context: context)
        return (boards, rows)
    }

    /// Remove the kit. Boards that depend on it keep working: their labels
    /// fall back to each word's name, pictures to universal, sound to speech.
    @discardableResult
    static func uninstall(_ kitID: String, store: KitFileStore = .shared, context: ModelContext) throws -> FootprintPlan {
        let (boards, rows) = uninstallPlan(kitID, context: context)
        try delete(boards, context: context)
        Footprint.apply(rows, context: context)
        if let kit = Kit.find(kitID, context: context) { context.delete(kit) }
        try context.save()
        store.remove(kitID)
        return rows
    }

    /// Delete a kit's boards. When one is the board in use, BlasterAI's own
    /// takes over, so the device is never left without one.
    private static func delete(_ boards: [BlasterScene], context: ModelContext) throws {
        for scene in boards {
            if scene.isActive { try scene.deactivateAndRestoreDefault(context: context) }
            context.delete(scene)
        }
    }

    /// The rows stamped `owner` that go: not provided by the version being
    /// installed (`keeping…`), and, for a word, not placed by a board that
    /// stays. A word that stays keeps its pictures and sounds.
    private static func leftovers(owner: String, removing: [BlasterScene],
                                  keepingWords: Set<String>, keepingArt: Set<String>,
                                  keepingClips: Set<String>, context: ModelContext) -> FootprintPlan {
        var plan = FootprintPlan(owner: owner)
        let removed = Set(removing.map(\.persistentModelID))
        let remaining = ((try? context.fetch(FetchDescriptor<BlasterScene>())) ?? [])
            .filter { !removed.contains($0.persistentModelID) }
        let placed = BoardUsage(scenes: remaining).keys

        let tiles = (try? context.fetch(FetchDescriptor<TileModel>())) ?? []
        plan.tiles = tiles.filter {
            $0.sourceID == owner && !$0.isSystem && !keepingWords.contains($0.key) && !placed.contains($0.key)
        }
        // Words that stay: provided again, or placed by a board.
        let staying = Set(tiles.filter { $0.sourceID == owner }.map(\.key))
            .subtracting(plan.tiles.map(\.key))
        let stayingArtKeys = Set(tiles.filter { staying.contains($0.key) }.map(\.artKey))

        plan.art = ((try? context.fetch(FetchDescriptor<TileArtVariant>(predicate: #Predicate {
            $0.sourceID == owner
        }))) ?? []).filter { variant in
            !keepingArt.contains(variant.slot)
                && !(stayingArtKeys.contains(variant.tileKey) && !keepingWords.contains(variant.tileKey))
        }
        plan.clips = ((try? context.fetch(FetchDescriptor<TileAudioVariant>(predicate: #Predicate {
            $0.sourceID == owner
        }))) ?? []).filter { clip in
            !keepingClips.contains("\(clip.tileKey)\u{1}\(clip.languageRaw)\u{1}\(clip.voiceKey)")
                && !(staying.contains(clip.tileKey) && !keepingWords.contains(clip.tileKey))
        }
        return plan
    }

    /// Adds the installed language kit for `scene`'s language, when the board
    /// lists none for it: an exact match first (`ny-MW`), else the first kit
    /// in the same base language. Called when the language is chosen in Board
    /// Setup and when a spreadsheet's `Language:` line sets it, so a board
    /// written in English reads the kit's labels from the moment it lands.
    static func adoptLanguageKit(for scene: BlasterScene, context: ModelContext) {
        guard KitsFeature.isOn else { return }
        let raw = scene.languageRaw
        let base = BoardLanguage.base(raw)
        guard !base.isEmpty, !BoardLanguage.isEnglish(raw), !scene.isDefault, !scene.isSystemOwned else { return }
        let matching = Kit.all(in: context).filter { $0.kind == .language && BoardLanguage.base($0.language) == base }
        guard !matching.contains(where: { scene.kitIDs.contains($0.kitID) }),
              let kit = matching.first(where: { $0.language == raw }) ?? matching.first else { return }
        scene.kitIDs = scene.kitIDs + [kit.kitID]
    }
}
