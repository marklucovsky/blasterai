// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  RecordingsFile.swift
//  claudeBlast
//
//  A `.blastersounds` file: recordings on their own, with no board. What an
//  SLP keeps somewhere safe, hands to another family, or sends to a kit.
//  docs/design-recorded-audio.md §15.
//
//  A zip, so the clips can be played without BlasterAI: `manifest.json`, then
//  one `.m4a` per take. The manifest's field names are those of a kit's sound
//  folders (`kits/*/audio/*/manifest.json`).
//

import Foundation
import AVFoundation
import SwiftData
import UniformTypeIdentifiers

extension UTType {
    static let blasterSounds = UTType(exportedAs: "com.claudeblast.sounds", conformingTo: .archive)
}

nonisolated enum BlasterSoundsFormat {
    static let mediaType = "application/vnd.claudeblast.sounds+zip"
    static let currentVersion = "1.0.0"
    static let fileExtension = "blastersounds"
    static let manifestPath = "manifest.json"
    static let audioFolder = "audio/"

    // Limits on a file from elsewhere.
    static let maxFileSize = 250 * 1024 * 1024
    static let maxManifestSize = 16 * 1024 * 1024
    static let maxRecordings = 20_000
}

/// The manifest.
nonisolated struct RecordingsManifest: Codable, Sendable {
    var type = BlasterSoundsFormat.mediaType
    var comment: String? = "Recordings from BlasterAI. Each clip in the audio folder is an ordinary .m4a file."
    var version = BlasterSoundsFormat.currentVersion
    var title: String
    var saved: Date
    var words: [Entry]

    struct Entry: Codable, Sendable, Equatable {
        /// The word's concept key, and what its tile said.
        var key: String
        var label: String
        /// The page it was found on; absent when saved for the whole device.
        var page: String? = nil
        /// `en`, `ny`: a clip language (`BoardLanguage.clipLanguage`), English written out.
        var language: String
        /// The voice it was recorded for; empty is any board in the language.
        var voice: String
        /// The take's own id, the same on every device that has it.
        var take: String
        var recorded: Date
        var recordedBy: String? = nil
        /// The take the word was playing.
        var inUse: Bool
        var ms: Int = 0
        var file: String = ""
        var provenance: String? = nil
        var license: String? = nil
    }

    enum CodingKeys: String, CodingKey {
        case type = "@type"
        case comment = "_comment"
        case version, title, saved, words
    }
}

/// One recording on its way into or out of a file.
nonisolated struct SavedRecording: Sendable {
    var entry: RecordingsManifest.Entry
    var data: Data
}

nonisolated enum RecordingsFileError: LocalizedError, Equatable {
    case notRecordings, newerVersion(String), tooLarge, nothingToSave

    var errorDescription: String? {
        switch self {
        case .notRecordings: "This isn't a recordings file BlasterAI can read."
        case .newerVersion: "This file was made by a newer BlasterAI. Update the app, then open it again."
        case .tooLarge: "This file is too large to open."
        case .nothingToSave: "There are no recordings here yet."
        }
    }
}

nonisolated enum RecordingsFile {
    struct Contents: Sendable {
        var manifest: RecordingsManifest
        var recordings: [SavedRecording]
        /// Clips that were missing, damaged or too large.
        var unreadable: Int
    }

    // MARK: Writing

    static func archive(_ recordings: [SavedRecording], title: String, saved: Date = .now) throws -> Data {
        guard !recordings.isEmpty else { throw RecordingsFileError.nothingToSave }
        var used: [String: Int] = [:]
        var clips: [(path: String, data: Data)] = []
        var words: [RecordingsManifest.Entry] = []
        for recording in recordings {
            try Task.checkCancellation()
            var entry = recording.entry
            // The key, not the label: a zip's names are only safe in ASCII.
            let name = String(entry.key.lowercased().map { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" ? $0 : "_" })
            used[name, default: 0] += 1
            entry.file = "\(BlasterSoundsFormat.audioFolder)\(name)-\(used[name]!).m4a"
            entry.ms = duration(recording.data).map { Int(($0 * 1000).rounded()) } ?? 0
            clips.append((entry.file, recording.data))
            words.append(entry)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let manifest = try encoder.encode(RecordingsManifest(title: title, saved: saved, words: words))
        return ZipWriter.archive([(BlasterSoundsFormat.manifestPath, manifest)] + clips)
    }

    // MARK: Reading

    /// Whether a zip is one of ours, for a file that lost its extension.
    static func isRecordings(_ data: Data) -> Bool {
        guard let zip = try? Zip(data) else { return false }
        return (try? manifest(in: zip)) != nil
    }

    static func read(_ data: Data) throws -> Contents {
        guard data.count <= BlasterSoundsFormat.maxFileSize else { throw RecordingsFileError.tooLarge }
        guard let zip = try? Zip(data) else { throw RecordingsFileError.notRecordings }
        let manifest = try manifest(in: zip)
        let major = { (version: String) in Int(version.prefix { $0 != "." }) ?? 0 }
        guard major(manifest.version) <= major(BlasterSoundsFormat.currentVersion) else {
            throw RecordingsFileError.newerVersion(manifest.version)
        }
        guard manifest.words.count <= BlasterSoundsFormat.maxRecordings else { throw RecordingsFileError.tooLarge }
        var recordings: [SavedRecording] = []
        var unreadable = 0
        var seen = Set<String>()
        for entry in manifest.words {
            try Task.checkCancellation()
            guard isSound(entry),
                  let size = zip.size(entry.file), (1...TileAudioVariant.maxClipSize).contains(size),
                  let clip = try? zip.file(entry.file), duration(clip) != nil else { unreadable += 1; continue }
            guard seen.insert("\(entry.key)\u{1}\(entry.language)\u{1}\(entry.voice)\u{1}\(entry.take)").inserted else { continue }
            recordings.append(SavedRecording(entry: entry, data: clip))
        }
        return Contents(manifest: manifest, recordings: recordings, unreadable: unreadable)
    }

    private static func manifest(in zip: Zip) throws -> RecordingsManifest {
        guard let size = zip.size(BlasterSoundsFormat.manifestPath) else { throw RecordingsFileError.notRecordings }
        guard size <= BlasterSoundsFormat.maxManifestSize else { throw RecordingsFileError.tooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let json = try? zip.file(BlasterSoundsFormat.manifestPath),
              let manifest = try? decoder.decode(RecordingsManifest.self, from: json),
              manifest.type == BlasterSoundsFormat.mediaType else { throw RecordingsFileError.notRecordings }
        return manifest
    }

    /// The take id becomes part of a stored key, so it is checked, not trusted.
    private static func isSound(_ entry: RecordingsManifest.Entry) -> Bool {
        !entry.key.isEmpty && entry.key.count <= 200 && entry.voice.count <= 300
            && !entry.take.isEmpty && entry.take.count <= 64
            && entry.take.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            && entry.file.hasPrefix(BlasterSoundsFormat.audioFolder) && !entry.file.contains("..")
    }

    /// Nil when it isn't audio the device can play.
    private static func duration(_ data: Data) -> Double? {
        guard let player = try? AVAudioPlayer(data: data), player.duration > 0 else { return nil }
        return player.duration
    }
}

// MARK: - Into and out of the store

extension SavedRecording {
    @MainActor
    init(_ take: TileAudioVariant, label: String, page: String? = nil) {
        self.init(entry: .init(
            key: take.tileKey, label: label, page: page,
            language: take.languageRaw.isEmpty ? "en" : take.languageRaw, voice: take.voice,
            take: take.takeID, recorded: take.recorded, recordedBy: take.recordedBy, inUse: take.isInUse,
            provenance: take.provenance.isEmpty ? nil : take.provenance,
            license: take.license.isEmpty ? nil : take.license), data: take.audioData)
    }

    /// Every take on the device.
    @MainActor
    static func all(context: ModelContext) -> [SavedRecording] {
        let names = Dictionary(((try? context.fetch(FetchDescriptor<TileModel>())) ?? []).map { ($0.key, $0.displayName) },
                               uniquingKeysWith: { first, _ in first })
        return TileAudioVariant.allTakes(context: context)
            .sorted { ($0.tileKey, $0.recorded) < ($1.tileKey, $1.recorded) }
            .map { SavedRecording($0, label: names[$0.tileKey] ?? $0.tileKey) }
    }
}

/// What opening a file would do here, and doing it.
@MainActor
struct RecordingsImport {
    /// Takes this device doesn't have.
    private(set) var fresh: [SavedRecording] = []
    private(set) var held: [SavedRecording] = []
    /// Labels of words this device doesn't have.
    private(set) var unknown: [String] = []
    /// Words that play something other than the file's pick, and would keep it.
    private(set) var keeping = 0

    private let context: ModelContext

    init(_ recordings: [SavedRecording], context: ModelContext) {
        self.context = context
        let words = Set(((try? context.fetch(FetchDescriptor<TileModel>())) ?? []).map(\.key))
        let takes = TileAudioVariant.allTakes(context: context)
        let have = Set(takes.map(Self.slot))
        let playing = Dictionary(grouping: takes.filter(\.isInUse)) { Self.place($0.tileKey, $0.languageRaw, $0.voice) }
            .compactMapValues { rows in rows.max { $0.chosen < $1.chosen }?.takeID }
        for recording in recordings {
            let entry = recording.entry
            guard words.contains(entry.key) else {
                if !unknown.contains(entry.label) { unknown.append(entry.label) }
                continue
            }
            let isHeld = have.contains(Self.slot(entry))
            if isHeld { held.append(recording) } else { fresh.append(recording) }
            if entry.inUse {
                let current = playing[Self.place(entry.key, BoardLanguage.clipLanguage(entry.language), entry.voice)]
                if current != entry.take, current != nil || isHeld { keeping += 1 }
            }
        }
    }

    /// Put the takes back. Nothing already here is changed, except which take
    /// plays when `useFile`. A word with no take in use plays the file's.
    /// Returns how many were added.
    @discardableResult
    func apply(useFile: Bool) -> Int {
        for recording in fresh {
            let entry = recording.entry
            let take = TileAudioVariant(tileKey: entry.key, languageRaw: BoardLanguage.clipLanguage(entry.language),
                                        voiceKey: TileAudioVariant.takeKey(voice: entry.voice, id: entry.take),
                                        audioData: recording.data)
            take.provenance = entry.provenance ?? entry.recordedBy.map { "Recorded by \($0)" } ?? ""
            take.license = entry.license ?? ""
            context.insert(take)
            guard entry.inUse else { continue }
            let current = TileAudioVariant.takes(for: entry.key, language: take.languageRaw, voice: entry.voice,
                                                 context: context).contains(where: \.isInUse)
            if useFile || !current { TileAudioVariant.choose(take, context: context) }
        }
        if useFile {
            for entry in held.map(\.entry) where entry.inUse {
                let take = TileAudioVariant.takes(for: entry.key, language: BoardLanguage.clipLanguage(entry.language),
                                                  voice: entry.voice, context: context).first { $0.takeID == entry.take }
                if let take { TileAudioVariant.choose(take, context: context) }
            }
        }
        try? context.save()
        return fresh.count
    }

    private static func slot(_ take: TileAudioVariant) -> String {
        place(take.tileKey, take.languageRaw, take.voice) + "\u{1}" + take.takeID
    }
    private static func slot(_ entry: RecordingsManifest.Entry) -> String {
        place(entry.key, BoardLanguage.clipLanguage(entry.language), entry.voice) + "\u{1}" + entry.take
    }
    private static func place(_ key: String, _ language: String, _ voice: String) -> String {
        "\(key)\u{1}\(language)\u{1}\(voice)"
    }
}
