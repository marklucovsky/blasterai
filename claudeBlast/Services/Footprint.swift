import Foundation
import SwiftData

/// What a board (or pack) brought to this device that nothing left still uses.
///
/// One routine for every removal path — board delete and import undo today,
/// pack and kit uninstall later — so they cannot drift apart again. It looks
/// only at rows stamped with the owner (`sourceID`: a board's `sceneID`,
/// `pack:<id>`), and keeps any that a remaining board still needs. A row whose
/// stamp was cleared by an edit here is local and is never touched.
/// docs/design-on-device-artifacts.md, "Rules that follow".
struct FootprintPlan {
    var owner: String
    var tiles: [TileModel] = []
    var art: [TileArtVariant] = []
    var clips: [TileAudioVariant] = []

    var isEmpty: Bool { tiles.isEmpty && art.isEmpty && clips.isEmpty }
}

enum Footprint {

    /// The rows `owner` brought that would be left unused once `removing` is
    /// gone. Nothing is deleted.
    ///
    /// - A picture goes unless a remaining board shows that word in that look.
    /// - A clip goes unless it would still play: a remaining board places
    ///   that word in that language and names its voice (or the clip is
    ///   universal), or its voice is one in `keepVoices` — every profile's
    ///   Recorded Voice when nil. A1: playback no longer falls back to "any
    ///   voice in the language", so neither does this.
    /// - A word goes unless it is bundled, on a remaining board, or the
    ///   picture alias of a word that stays.
    @MainActor
    static func plan(owner: String, removing: [BlasterScene], keepVoices: Set<String>? = nil,
                     context: ModelContext) -> FootprintPlan {
        var plan = FootprintPlan(owner: owner)
        guard !owner.isEmpty else { return plan }

        let removed = Set(removing.map(\.persistentModelID))
        let remaining = ((try? context.fetch(FetchDescriptor<BlasterScene>())) ?? [])
            .filter { !removed.contains($0.persistentModelID) }
        let usage = BoardUsage(scenes: remaining)

        let tiles = (try? context.fetch(FetchDescriptor<TileModel>())) ?? []
        let byKey = Dictionary(tiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

        // Words.
        plan.tiles = tiles.filter { tile in
            tile.sourceID == owner && !tile.isSystem && !usage.keys.contains(tile.key)
        }
        let goingKeys = Set(plan.tiles.map(\.key))
        // A word that stays and draws its picture from a going word's key keeps
        // that word, or its picture would go with it.
        let aliasedByStaying = Set(tiles.filter { !goingKeys.contains($0.key) && !$0.bundleImage.isEmpty }
                                         .map(\.bundleImage))
        plan.tiles.removeAll { aliasedByStaying.contains($0.key) }
        // A picture made here for a word (Generate, Refine, camera) is local,
        // and its word stays with it.
        let localArtKeys = Set(((try? context.fetch(FetchDescriptor<TileArtVariant>(predicate: #Predicate {
            $0.sourceID == ""
        }))) ?? []).map(\.tileKey))
        plan.tiles.removeAll { localArtKeys.contains($0.artKey) }
        // So is a recording made here.
        let recordedKeys = Set(((try? context.fetch(FetchDescriptor<TileAudioVariant>(predicate: #Predicate {
            $0.sourceID == ""
        }))) ?? []).filter(\.isTake).map(\.tileKey))
        plan.tiles.removeAll { recordedKeys.contains($0.key) }

        // Pictures: filed under a word's art key, so a board's use of a word is
        // a use of its alias.
        var looksByArtKey: [String: Set<String>] = [:]
        for (key, looks) in usage.looksByKey {
            let artKey = byKey[key]?.artKey ?? key
            looksByArtKey[artKey, default: []].formUnion(looks)
        }
        plan.art = ((try? context.fetch(FetchDescriptor<TileArtVariant>(predicate: #Predicate {
            $0.sourceID == owner
        }))) ?? []).filter { variant in
            !(looksByArtKey[variant.tileKey]?.contains(variant.lookRaw) ?? false)
        }

        // Clips: filed under the word's own key. The child's Recorded Voice
        // plays on every board, so its clips stay while any profile chose it.
        let kept = (keepVoices ?? Set(((try? context.fetch(FetchDescriptor<ChildProfile>())) ?? [])
            .map(\.recordedVoiceKey))).subtracting([""])
        // Clips: filed under the word's own key.
        plan.clips = ((try? context.fetch(FetchDescriptor<TileAudioVariant>(predicate: #Predicate {
            $0.sourceID == owner
        }))) ?? []).filter { clip in
            if kept.contains(clip.voiceKey) { return false }
            if clip.voiceKey.isEmpty {
                return !(usage.languagesByKey[clip.tileKey]?.contains(clip.languageRaw) ?? false)
            }
            let spoken = BoardUsage.SpokenVoice(language: clip.languageRaw, voice: clip.voiceKey)
            return !(usage.voicesByKey[clip.tileKey]?.contains(spoken) ?? false)
        }
        return plan
    }

    /// The footprint of deleting several boards at once (a board and the
    /// carried templates that go with it): each board's own rows, judged
    /// against the boards that stay. A row two of them claim is counted once.
    @MainActor
    static func plan(removing scenes: [BlasterScene], keepVoices: Set<String>? = nil,
                     context: ModelContext) -> FootprintPlan {
        var merged = FootprintPlan(owner: "")
        var seen = Set<PersistentIdentifier>()
        for owner in Set(scenes.map(\.sceneID)) where !owner.isEmpty {
            let one = plan(owner: owner, removing: scenes, keepVoices: keepVoices, context: context)
            merged.tiles += one.tiles.filter { seen.insert($0.persistentModelID).inserted }
            merged.art += one.art.filter { seen.insert($0.persistentModelID).inserted }
            merged.clips += one.clips.filter { seen.insert($0.persistentModelID).inserted }
        }
        return merged
    }

    /// Delete the plan's rows, one object at a time so the deletes sync to the
    /// family's other devices (a batch delete would stay on this one). Cached
    /// sentences that used a removed word go too, or they would play a word
    /// that no longer exists. The caller saves.
    @MainActor
    static func apply(_ plan: FootprintPlan, context: ModelContext) {
        guard !plan.isEmpty else { return }
        let goingKeys = Set(plan.tiles.map(\.key))
        if !goingKeys.isEmpty {
            let cached = (try? context.fetch(FetchDescriptor<SentenceCache>())) ?? []
            for entry in cached where !goingKeys.isDisjoint(with: entry.tileKeys) {
                context.delete(entry)
            }
        }
        for clip in plan.clips { context.delete(clip) }
        for variant in plan.art { context.delete(variant) }
        for tile in plan.tiles { context.delete(tile) }
    }
}

extension FootprintPlan {
    /// "177 pictures, 180 sounds and 3 words", for a confirmation.
    var summary: String {
        var parts: [String] = []
        if !art.isEmpty {
            parts.append(String(localized: "\(art.count) pictures",
                                comment: "Board delete: count of pictures that go with the board."))
        }
        if !clips.isEmpty {
            parts.append(String(localized: "\(clips.count) sounds",
                                comment: "Board delete: count of recorded sounds that go with the board."))
        }
        if !tiles.isEmpty {
            parts.append(String(localized: "\(tiles.count) words",
                                comment: "Board delete: count of words that go with the board."))
        }
        return parts.formatted(.list(type: .and))
    }
}
