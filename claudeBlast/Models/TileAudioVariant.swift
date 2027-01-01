// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileAudioVariant.swift
//  claudeBlast
//
//  A recorded (or pre-synthesised) clip of one word, in one language, in one
//  voice. The audio twin of `TileArtVariant`: a Chichewa board's `eat`,
//  labelled "kudya", plays the clip instead of a TTS voice the device does not
//  have. See docs/design-recorded-audio.md.
//
//  Added after promotion: a new record type, so deploy to Production before
//  the build that writes it ships.
//

import Foundation
import SwiftData

@Model
final class TileAudioVariant {
    /// The word's concept key — the same key art uses, never the label.
    var tileKey: String = ""
    /// The language the clip speaks, as a board's `languageRaw`. `""` is English.
    /// Stored, never parsed out of `voiceKey`.
    var languageRaw: String = ""
    /// A free name for the voice, compared exactly (`ny:f-adult-1`). `""` is
    /// the board's default voice.
    var voiceKey: String = ""
    /// AAC in an `.m4a` container, already trimmed and normalised.
    @Attribute(.externalStorage) var audioData: Data = Data()
    /// Where it came from: a board's `sceneID`, or `""` for a clip made on this
    /// device. Same rule as `TileArtVariant.sourceID`.
    var sourceID: String = ""
    /// Who or what made the clip, free text: "Malawi team, Lilongwe 2026-12",
    /// "Meta MMS-TTS facebook/mms-tts-nya, generated 2026-12-05".
    var provenance: String = ""
    /// The clip's licence as an SPDX id (`CC-BY-NC-4.0`). Empty means the
    /// app's own (Apache-2.0). Kept so clips under other terms can be found and
    /// replaced, never silently relicensed.
    var license: String = ""
    var modified: Date = Date.now
    /// For a take (`isTake`): when it was picked to play. `.distantPast` is
    /// saved but not in use. The latest pick wins, so two devices that chose
    /// differently settle on one and keep both takes.
    ///
    /// Added after promotion (session 23, A2): deploy
    /// `CD_TileAudioVariant.CD_chosen` before the build that writes it ships.
    var chosen: Date = Date.distantPast

    init(tileKey: String, languageRaw: String, voiceKey: String, audioData: Data) {
        self.tileKey = tileKey
        self.languageRaw = languageRaw
        self.voiceKey = voiceKey
        self.audioData = audioData
        self.modified = .now
    }
}

extension TileAudioVariant {
    /// Largest clip a board may carry. A word is about 10 KB.
    nonisolated static let maxClipSize = 200 * 1024

    static func held(tileKey: String, languageRaw: String, voiceKey: String,
                     context: ModelContext) -> TileAudioVariant? {
        try? context.fetch(FetchDescriptor<TileAudioVariant>(predicate: #Predicate {
            $0.tileKey == tileKey && $0.languageRaw == languageRaw && $0.voiceKey == voiceKey
        })).first
    }

    /// Replace (or create) the clip for (word, language, voice). One row per
    /// triple; `.unique` is not available under CloudKit.
    @discardableResult
    static func upsert(tileKey: String, languageRaw: String, voiceKey: String,
                       audioData: Data, source: String = "",
                       provenance: String = "", license: String = "",
                       context: ModelContext) -> TileAudioVariant {
        if let existing = held(tileKey: tileKey, languageRaw: languageRaw,
                               voiceKey: voiceKey, context: context) {
            existing.audioData = audioData
            existing.sourceID = source
            existing.provenance = provenance
            existing.license = license
            existing.modified = .now
            return existing
        }
        let clip = TileAudioVariant(tileKey: tileKey, languageRaw: languageRaw,
                                    voiceKey: voiceKey, audioData: audioData)
        clip.sourceID = source
        clip.provenance = provenance
        clip.license = license
        context.insert(clip)
        return clip
    }

    /// The clip to play for a word, spoken as the board it came from.
    ///
    /// In order: that board's voice, then the child's Recorded Voice
    /// (`ChildProfile.recordedVoiceKey`), then a universal clip (no voice),
    /// else nil — speech. All within the board's clip language. A clip in
    /// any other voice never plays: build 16 fell back to "the newest clip in
    /// the language", which is how one therapist's recordings ended up on
    /// every English board. docs/design-recorded-audio.md §12.
    ///
    /// Fetched on every call rather than cached: one indexed fetch per tap is
    /// cheap, and with no cache there is nothing to invalidate after an import.
    static func clip(for tileKey: String, language: String, voice: String,
                     fallbackVoice: String = "", context: ModelContext) -> Data? {
        playing(for: tileKey, language: language, voice: voice, fallbackVoice: fallbackVoice,
                context: context)?.audioData
    }

    /// The row `clip` plays, for a screen that says which sound that is. One
    /// rule for both, so the screen and the speaker cannot disagree.
    ///
    /// In each voice, the take in use comes before the clip under it.
    /// `ignoringTakesOf` leaves one voice's takes out: what Original is.
    static func playing(for tileKey: String, language: String, voice: String,
                        fallbackVoice: String = "", ignoringTakesOf ignored: String? = nil,
                        context: ModelContext) -> TileAudioVariant? {
        let rows = (try? context.fetch(FetchDescriptor<TileAudioVariant>(predicate: #Predicate {
            $0.tileKey == tileKey && $0.languageRaw == language
        }))) ?? []
        for wanted in [voice, fallbackVoice].filter({ !$0.isEmpty }) + [""] {
            if wanted != ignored, let take = takeInUse(rows, voice: wanted), !take.audioData.isEmpty { return take }
            if let hit = rows.first(where: { $0.voiceKey == wanted && !$0.audioData.isEmpty }) { return hit }
        }
        return nil
    }

    /// A voice that has recordings on this device: what the Recorded Voice
    /// setting offers.
    struct Voice: Identifiable, Equatable {
        let voiceKey: String
        let language: String
        let count: Int
        var id: String { voiceKey + "\u{1}" + language }
    }

    /// Every named voice with clips here, most clips first. Universal clips
    /// (no voice) are left out: they always play and need no choosing.
    static func voices(context: ModelContext) -> [Voice] {
        let rows = (try? context.fetch(FetchDescriptor<TileAudioVariant>())) ?? []
        var counts: [String: (language: String, count: Int)] = [:]
        // Not `audioData`: it is external storage, and reading it to count
        // would load every recording on the device.
        // A take is not a voice: it counts for the voice it was made for, once
        // however many takes the word has, and only while one is in use.
        var words = Set<String>()
        for row in rows where !row.voice.isEmpty && (!row.isTake || row.isInUse) {
            guard words.insert("\(row.tileKey)\u{1}\(row.languageRaw)\u{1}\(row.voice)").inserted else { continue }
            let id = row.voice + "\u{1}" + row.languageRaw
            counts[id] = (row.languageRaw, (counts[id]?.count ?? 0) + 1)
        }
        return counts.map { id, value in
            Voice(voiceKey: String(id.split(separator: "\u{1}", omittingEmptySubsequences: false)[0]),
                  language: value.language, count: value.count)
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.voiceKey < $1.voiceKey }
    }
}

// MARK: - Takes

/// Recordings made in the app. docs/design-recorded-audio.md §13.
///
/// A take is its own row, filed under `mine/<id>/<voice>`, on top of whatever
/// clip the voice has from a kit or a board. It never overwrites that clip, so
/// going back to it is always possible, and a kit update never meets a take.
/// The id is in the key because build 16's sync cleanup deletes one of two
/// rows that share a word, a language and a voice.
extension TileAudioVariant {
    static let takePrefix = "mine/"

    var isTake: Bool { voiceKey.hasPrefix(Self.takePrefix) }
    var isInUse: Bool { isTake && chosen > .distantPast }

    /// The voice this clip speaks in: for a take, the one it was made for.
    var voice: String { isTake ? Self.takeParts(voiceKey).voice : voiceKey }

    /// When a take was recorded, from its id. `modified` moves on a trim.
    var recorded: Date {
        guard isTake, let ms = Double(Self.takeParts(voiceKey).id.prefix { $0 != "-" }) else { return modified }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    /// A voice may hold slashes itself (`board:example.org/x`), so only the
    /// first two separate.
    private static func takeParts(_ key: String) -> (id: String, voice: String) {
        let parts = key.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return ("", "") }
        return (String(parts[1]), String(parts[2]))
    }

    static func takeKey(voice: String, at date: Date = .now) -> String {
        let ms = Int64(date.timeIntervalSince1970 * 1000)
        return takeKey(voice: voice, id: "\(ms)-\(UUID().uuidString.prefix(8))")
    }

    static func takeKey(voice: String, id: String) -> String { "\(takePrefix)\(id)/\(voice)" }

    /// A take's own id, the same on every device that has it.
    var takeID: String { Self.takeParts(voiceKey).id }

    /// Who recorded a take, when the device had a name (`addTake`).
    var recordedBy: String? {
        let prefix = "Recorded in BlasterAI by "
        guard provenance.hasPrefix(prefix), let comma = provenance.lastIndex(of: ",") else { return nil }
        let name = provenance[provenance.index(provenance.startIndex, offsetBy: prefix.count)..<comma]
        return name.isEmpty ? nil : String(name)
    }

    static func allTakes(context: ModelContext) -> [TileAudioVariant] {
        let prefix = takePrefix
        return (try? context.fetch(FetchDescriptor<TileAudioVariant>(
            predicate: #Predicate { $0.voiceKey.starts(with: prefix) }))) ?? []
    }

    private static func takeInUse(_ rows: [TileAudioVariant], voice: String) -> TileAudioVariant? {
        rows.filter { $0.isInUse && $0.voice == voice }
            .max { $0.chosen != $1.chosen ? $0.chosen < $1.chosen : $0.voiceKey < $1.voiceKey }
    }

    /// A word's takes for one voice, oldest first.
    static func takes(for tileKey: String, language: String, voice: String,
                      context: ModelContext) -> [TileAudioVariant] {
        ((try? context.fetch(FetchDescriptor<TileAudioVariant>(predicate: #Predicate {
            $0.tileKey == tileKey && $0.languageRaw == language
        }))) ?? [])
            .filter { $0.isTake && $0.voice == voice }
            .sorted { $0.recorded != $1.recorded ? $0.recorded < $1.recorded : $0.voiceKey < $1.voiceKey }
    }

    /// Save a new take, in use unless told otherwise.
    @discardableResult
    static func addTake(tileKey: String, language: String, voice: String, audioData: Data,
                        use: Bool = true, author: String = "", context: ModelContext) -> TileAudioVariant {
        let take = TileAudioVariant(tileKey: tileKey, languageRaw: language,
                                    voiceKey: takeKey(voice: voice), audioData: audioData)
        let day = Date.now.formatted(.iso8601.year().month().day())
        take.provenance = author.isEmpty ? "Recorded in BlasterAI, \(day)"
                                         : "Recorded in BlasterAI by \(author), \(day)"
        context.insert(take)
        if use { choose(take, context: context) }
        return take
    }

    /// Play this take for its word and voice from now on.
    static func choose(_ take: TileAudioVariant, context: ModelContext) {
        useOriginal(for: take.tileKey, language: take.languageRaw, voice: take.voice, context: context)
        take.chosen = .now
    }

    /// Go back to the sound under the takes. Every take is kept.
    static func useOriginal(for tileKey: String, language: String, voice: String, context: ModelContext) {
        for take in takes(for: tileKey, language: language, voice: voice, context: context) where take.isInUse {
            take.chosen = .distantPast
        }
    }

    /// Put a set of words back to their original sounds. Every take is kept.
    static func useOriginals(for keys: Set<String>, language: String, voice: String, context: ModelContext) {
        for key in keys { useOriginal(for: key, language: language, voice: voice, context: context) }
    }

    /// Play recordings for a set of words: the newest take of each word that
    /// is at its original. A word already playing a take keeps that one.
    static func useTakes(for keys: Set<String>, language: String, voice: String, context: ModelContext) {
        for key in keys {
            let takes = takes(for: key, language: language, voice: voice, context: context)
            guard let newest = takes.last, !takes.contains(where: \.isInUse) else { continue }
            choose(newest, context: context)
        }
    }

    /// Delete every take of `keys`: for words that are themselves going.
    /// Clips have no relationship to the word, so they would outlive it and
    /// attach to a later word with the same key.
    static func deleteTakes(of keys: Set<String>, context: ModelContext) {
        guard !keys.isEmpty else { return }
        for row in (try? context.fetch(FetchDescriptor<TileAudioVariant>())) ?? []
        where row.isTake && keys.contains(row.tileKey) {
            context.delete(row)
        }
    }
}

/// Where a recording made on a board is filed, and so where it is heard.
struct RecordingVoice: Equatable {
    /// `BoardLanguage.clipLanguage`: `""` is English.
    let language: String
    let voice: String
    enum Origin { case board, recordedVoice, universal }
    let origin: Origin

    /// The board's voice; else the child's Recorded Voice, when it speaks
    /// this language; else none, which every board in the language plays.
    @MainActor
    static func on(_ scene: BlasterScene, kits: [Kit], recordedVoice: String,
                   context: ModelContext) -> RecordingVoice {
        let language = BoardLanguage.clipLanguage(scene.languageRaw)
        let own = scene.speakingVoice(kits: kits)
        if !own.isEmpty { return .init(language: language, voice: own, origin: .board) }
        // A Recorded Voice with nothing in this language is another
        // language's voice; English filed under `ny:mms-1` would be wrong.
        if !recordedVoice.isEmpty,
           TileAudioVariant.voices(context: context).contains(where: {
               $0.voiceKey == recordedVoice && $0.language == language
           }) {
            return .init(language: language, voice: recordedVoice, origin: .recordedVoice)
        }
        return .init(language: language, voice: "", origin: .universal)
    }

    var heard: String {
        switch origin {
        case .board:
            String(localized: "Heard on this board, and on others that use the voice \(voice).",
                   comment: "Under a word's recordings: where they play.")
        case .recordedVoice:
            String(localized: "Heard wherever the Recorded Voice \(voice) plays, this board included.",
                   comment: "Under a word's recordings: where they play.")
        case .universal:
            String(localized: "Heard on every \(BoardLanguage.displayName(language.isEmpty ? "en" : language)) board that has no recording of its own for the word.",
                   comment: "Under a word's recordings: where they play. The placeholder is a language.")
        }
    }
}
