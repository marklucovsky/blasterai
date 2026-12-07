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

    @Test func boardVoiceWinsThenNewestInLanguage() {
        let context = context()
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "ny:a", audioData: clip(1), context: context)
        let b = TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "ny:b", audioData: clip(2), context: context)
        b.modified = .distantPast
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "ny:b", context: context) == clip(2))
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "", context: context) == clip(1),
                "no voice: the newest clip in the language")
        #expect(TileAudioVariant.clip(for: "eat", language: "ny", voice: "ny:gone", context: context) == clip(1))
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
