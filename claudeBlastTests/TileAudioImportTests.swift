// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileAudioImportTests.swift
//  claudeBlastTests
//
//  Recorded word clips: which clip plays, how a strip is split into clips and
//  TTS runs, and how clips travel in a .blasterboard.
//

import Testing
import SwiftData
import Foundation
@testable import claudeBlast

extension SerialTests {
@MainActor
@Suite(.serialized)
struct TileAudioImportTests {

    private let boardID = "test.example/ny-farm"

    private func clip(_ marker: UInt8) -> Data { Data([0x00, 0x00, 0x00, 0x18, marker] + Array(repeating: marker, count: 32)) }

    /// A Chichewa board whose `eat` (a system word) carries one clip.
    private func board(marker: UInt8, voice: String = "ny:tts-1") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "@type": BlasterSceneFormat.mediaType,
            "version": "1.0.0",
            "id": boardID,
            "name": "Famu",
            "description": "",
            "homePageKey": "home",
            "language": "ny",
            "voice": voice,
            "pages": [["key": "home", "tiles": [["key": "eat", "isAudible": true, "link": "", "label": "kudya"]]]],
            "tiles": [[
                "key": "eat", "wordClass": "actions", "displayName": "eat",
                "audio": [["language": "ny", "voiceKey": voice,
                           "audioData": clip(marker).base64EncodedString(),
                           "provenance": "test synth", "license": "CC-BY-NC-4.0"]],
            ]],
        ] as [String: Any])
    }

    private func context() -> ModelContext {
        let context = TestStore.freshContainer().mainContext
        context.insert(TileModel(key: "eat", wordClass: "actions"))
        return context
    }

    // MARK: - Which clip plays

    /// A1 (2026-12-15) replaced build 16's "else the newest clip in the
    /// language", which is how one therapist's recordings played on every
    /// English board. The chain is the board's voice, the child's Recorded
    /// Voice, a universal clip, then speech.
    @Test func boardVoiceThenRecordedVoiceThenUniversal() {
        let context = context()
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "ny:a", audioData: clip(1), context: context)
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "ny:b", audioData: clip(2), context: context)
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "ny:b", context: context) == clip(2))
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "", context: context) == nil,
                "another voice never plays by accident")
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "ny:gone", fallbackVoice: "ny:a",
                                      context: context) == clip(1))
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "ny:b", fallbackVoice: "ny:a",
                                      context: context) == clip(2), "the board's own voice wins")
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "", audioData: clip(3), context: context)
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "ny:gone", context: context) == clip(3))
    }

    /// Montana: an SLP's sung clips on her gestalt board stay hers until a
    /// child's Recorded Voice says otherwise.
    @Test func herClipsStayOnHerBoardUntilChosen() {
        let context = context()
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "", voiceKey: "en:slp-1", audioData: clip(4), context: context)
        #expect(TileAudioVariant.clip(for: "eat", language: "", voice: "", context: context) == nil,
                "BlasterAI 60 stays speech")
        #expect(TileAudioVariant.clip(for: "eat", language: "", voice: "en:slp-1", context: context) == clip(4))
        #expect(TileAudioVariant.clip(for: "eat", language: "", voice: "", fallbackVoice: "en:slp-1",
                                      context: context) == clip(4))
    }

    @Test func voicesListsNamedVoicesWithCounts() {
        let context = context()
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "ny:a", audioData: clip(1), context: context)
        TileAudioVariant.upsert(tileKey: "more", languageRaw: "ny", voiceKey: "ny:a", audioData: clip(1), context: context)
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "", audioData: clip(1), context: context)
        #expect(TileAudioVariant.voices(context: context)
                == [TileAudioVariant.Voice(voiceKey: "ny:a", language: "ny", count: 2)])
    }

    @Test func voicelessClipsFromABoardLandUnderItsVoice() throws {
        let context = context()
        var json = try JSONSerialization.jsonObject(with: try board(marker: 5, voice: "")) as! [String: Any]
        json.removeValue(forKey: "voice")
        var tiles = json["tiles"] as! [[String: Any]]
        var audio = tiles[0]["audio"] as! [[String: Any]]
        audio[0]["voiceKey"] = ""
        tiles[0]["audio"] = audio
        json["tiles"] = tiles
        _ = try SceneImporter.importJSON(try JSONSerialization.data(withJSONObject: json), context: context)
        let derived = SceneImporter.derivedVoice(boardID: boardID)
        let scene = try #require(try context.fetch(FetchDescriptor<BlasterScene>()).first { $0.sceneID == boardID })
        #expect(scene.voiceKey == derived)
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: derived, context: context) == clip(5))
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "", context: context) == nil,
                "not universal")
    }

    // MARK: - A word speaks as the board it came from

    @Test func aMountedBoardBringsItsLanguageAndVoice() {
        #expect(SpeechSource.of(language: "ny-MW", voice: "ny:a") == SpeechSource(language: "ny-MW", voice: "ny:a"))
        #expect(SpeechSource.of(language: "", voice: "en:slp-1") == SpeechSource(language: nil, voice: "en:slp-1"))
        #expect(SpeechSource.of(language: "", voice: "") == nil, "a Me page brings nothing")
        let stamped = BoardLanguage.stampingSpeech([TileEntry(key: "dress"), .spacer()],
                                                   source: SpeechSource(language: "ny-MW", voice: nil))
        #expect(stamped[0].speechSource?.language == "ny-MW")
        #expect(stamped[1].speechSource == nil)
    }

    @Test func aStampedSourceNeverReachesAFile() throws {
        var entry = TileEntry(key: "dress")
        entry.speechSource = SpeechSource(language: "ny-MW", voice: "ny:a")
        let decoded = try JSONDecoder().decode(TileEntry.self, from: try JSONEncoder().encode(entry))
        #expect(decoded.speechSource == nil)
    }

    // MARK: - Copying words between boards

    /// A word picked from a Chichewa board's page onto another Chichewa board
    /// keeps the cell's label and look: the word itself only knows "dress".
    @Test func aWordCopiedBetweenSameLanguageBoardsKeepsItsLabel() {
        let ny = BlasterScene(name: "NY"); ny.languageRaw = "ny"
        let mine = BlasterScene(name: "Mine"); mine.languageRaw = "ny-MW"
        let en = BlasterScene(name: "EN")
        #expect(TilePickerView.sharesLanguage(ny, mine))
        #expect(!TilePickerView.sharesLanguage(ny, en))
        let cell = TileEntry(key: "dress", label: "diresi", artLook: "MW")
        let placed = TilePickerView.placement(key: "dress", from: cell)
        #expect(placed.label == "diresi" && placed.artLook == "MW" && placed.isAudible)
        #expect(TilePickerView.placement(key: "dress", from: nil).label == nil)
    }

    @Test func voicesAreListedWithoutLoadingClips() {
        let context = context()
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "ny:a", audioData: clip(1), context: context)
        #expect(TileAudioVariant.voices(context: context).map(\.voiceKey) == ["ny:a"])
    }

    /// Women of Malawi (ny-MW) mounted on an en-MW host: its words are said in
    /// Chichewa, the host's in English, and the run breaks between them.
    @Test func aLineBreaksWhereTheLanguageChanges() {
        let segments = SpokenSegment.segments([
            (key: "i", text: "I", language: nil),
            (key: "like", text: "like", language: nil),
            (key: "dress", text: "diresi", language: "ny-MW"),
        ]) { _, _ in nil }
        #expect(segments == [.text("I like"), .speech("diresi", language: "ny-MW")])
    }

    @Test func englishBoardKeepsTTSWhenOnlyAChichewaClipExists() {
        let context = context()
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "", audioData: clip(1), context: context)
        #expect(TileAudioVariant.clip(for: "eat", language: "", voice: "", context: context) == nil)
    }

    // MARK: - Strips

    @Test func stripMergesNeighbouringTTSWords() {
        let clips = ["eat": clip(1)]
        let segments = SpokenSegment.segments(
            [("i", "I"), ("want", "want"), ("eat", "eat"), ("more", "more"), ("now", "now")]) { clips[$0] }
        #expect(segments == [.text("I want"), .clip(clip(1)), .text("more now")])
    }

    // MARK: - Transfer

    @Test func importFillsThenUpdatesItsOwnClip() throws {
        let context = context()
        _ = try SceneImporter.importJSON(try board(marker: 1), context: context)
        let held = try #require(TileAudioVariant.held(tileKey: "eat", languageRaw: "ny", voiceKey: "ny:tts-1", context: context))
        #expect(held.audioData == clip(1))
        #expect(held.sourceID == boardID)
        #expect(held.provenance == "test synth")
        #expect(held.license == "CC-BY-NC-4.0")
        let scene = try #require(try context.fetch(FetchDescriptor<BlasterScene>()).first { $0.sceneID == boardID })
        #expect(scene.voiceKey == "ny:tts-1")

        _ = try SceneImporter.importJSON(try board(marker: 2), context: context)
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "ny:tts-1", context: context) == clip(2))
    }

    @Test func importKeepsAClipMadeHere() throws {
        let context = context()
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "ny:tts-1", audioData: clip(9), context: context)
        _ = try SceneImporter.importJSON(try board(marker: 1), context: context)
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "ny:tts-1", context: context) == clip(9))
    }

    @Test func exportCarriesClipsForSystemWords() throws {
        let context = context()
        _ = try SceneImporter.importJSON(try board(marker: 3), context: context)
        let scene = try #require(try context.fetch(FetchDescriptor<BlasterScene>()).first { $0.sceneID == boardID })
        let tiles = try context.fetch(FetchDescriptor<TileModel>())
        let exported = SceneExporter.export(scene, defaultTileKeys: ["eat"],
                                            tileLookup: Dictionary(uniqueKeysWithValues: tiles.map { ($0.key, $0) }),
                                            context: context)
        #expect(exported.voice == "ny:tts-1")
        let eat = try #require(exported.tiles?.first { $0.key == "eat" }, "a system word travels to carry its clip")
        #expect(eat.audio == [ExportableTileAudio(language: "ny", voiceKey: "ny:tts-1",
                                                  audioData: clip(3).base64EncodedString(),
                                                  provenance: "test synth", license: "CC-BY-NC-4.0")])

        // And the hand-written CodingKeys keep it on the wire.
        let decoded = try JSONDecoder().decode(ExportableScene.self, from: try SceneExporter.encode(exported))
        #expect(decoded.tiles?.first { $0.key == "eat" }?.audio == eat.audio)
        #expect(decoded.voice == "ny:tts-1")
    }
}
}
