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
    static let maxClipSize = 200 * 1024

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

    /// The clip to play for a word on a board in `language` with voice `voice`:
    /// that voice's clip, else the newest clip in the language, else nil (TTS).
    ///
    /// Fetched on every call rather than cached: one indexed fetch per tap is
    /// cheap, and with no cache there is nothing to invalidate after an import.
    static func clip(for tileKey: String, language: String, voice: String,
                     context: ModelContext) -> Data? {
        let rows = (try? context.fetch(FetchDescriptor<TileAudioVariant>(predicate: #Predicate {
            $0.tileKey == tileKey && $0.languageRaw == language
        }))) ?? []
        let usable = rows.filter { !$0.audioData.isEmpty }
        if let exact = usable.first(where: { $0.voiceKey == voice }) { return exact.audioData }
        return usable.max(by: { $0.modified < $1.modified })?.audioData
    }
}
