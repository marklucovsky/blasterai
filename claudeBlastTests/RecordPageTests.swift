// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  RecordPageTests.swift
//  claudeBlastTests
//
//  Record This Page: which words it goes through, in what order, and where it
//  picks up again.
//

import Testing
import Foundation
import SwiftData
@testable import claudeBlast

extension SerialTests {
@MainActor
@Suite(.serialized)
struct RecordPageTests {
    private func vocabulary(_ keys: [String], hidden: Set<String> = []) -> [String: TileModel] {
        Dictionary(uniqueKeysWithValues: keys.map { key in
            let tile = TileModel(key: key, wordClass: "actions")
            tile.isRetired = hidden.contains(key)
            return (key, tile)
        })
    }

    private func page(_ keys: String...) -> PageRecording {
        PageRecording(tiles: keys.map { TileEntry(key: $0) }, vocabulary: vocabulary(keys))
    }

    @Test func wordsGoInBoardOrderAndCountOnlyWhatTheBoardSpeaks() {
        let tiles = [
            TileEntry(key: "want"),
            .spacer(),
            TileEntry(key: "food", link: "food", isAudible: false),
            TileEntry(key: "eat"),
            TileEntry(key: "stop", isConcealed: true),
            TileEntry(key: "go", link: "places", isAudible: true),
            TileEntry(key: "old"),
            TileEntry(key: "missing"),
        ]
        let order = PageRecording(tiles: tiles, vocabulary: vocabulary(["want", "food", "eat", "stop", "go", "old"],
                                                                       hidden: ["old"]))
        #expect(order.words.map(\.key) == ["want", "eat", "go"], "a word that also opens a page is a word")
        #expect(order.others.map(\.key) == ["food", "stop", "old"])
        #expect(order.recordedCount(["eat", "food", "elsewhere"]) == 1)
    }

    @Test func aWordInTwoCellsIsOneRowAndTheOneShownWins() {
        let order = PageRecording(tiles: [TileEntry(key: "eat", isConcealed: true), TileEntry(key: "want"),
                                          TileEntry(key: "eat"), TileEntry(key: "want")],
                                  vocabulary: vocabulary(["eat", "want"]))
        #expect(order.words.map(\.key) == ["want", "eat"])
        #expect(order.others.isEmpty)
    }

    @Test func itResumesAtTheFirstWordNotRecorded() {
        let order = page("a", "b", "c", "d")
        #expect(order.start(recorded: []) == "a")
        #expect(order.start(recorded: ["a", "c"]) == "b")
        #expect(order.start(recorded: ["a", "b", "c", "d"]) == nil)
    }

    @Test func nextPassesOverRecordedWordsAndBackDoesNot() {
        let order = page("a", "b", "c", "d")
        #expect(order.next(after: "a", recorded: ["b"]) == "c")
        #expect(order.next(after: "c", recorded: ["d"]) == nil, "an earlier gap is for Continue, not Next")
        #expect(order.previous(before: "c") == "b")
        #expect(order.previous(before: "a") == nil)
        #expect(order.next(after: "elsewhere", recorded: []) == nil)
        #expect(order.position(of: "c") == 3)
    }

    @Test func aSetGoesBackToItsOriginalsAndForwardAgainLosingNothing() {
        let context = TestStore.freshContainer().mainContext
        func add(_ key: String, _ marker: UInt8, voice: String = "", use: Bool = true) -> TileAudioVariant {
            TileAudioVariant.addTake(tileKey: key, language: "", voice: voice, audioData: Data([marker]),
                                     use: use, context: context)
        }
        func plays(_ key: String) -> Data? {
            TileAudioVariant.clip(for: key, language: "", voice: "", context: context)
        }
        TileAudioVariant.upsert(tileKey: "a", languageRaw: "", voiceKey: "", audioData: Data([1]), context: context)
        _ = add("a", 2)
        _ = add("b", 3)
        _ = add("outside", 4)
        let other = add("a", 5, voice: "other")

        TileAudioVariant.useOriginals(for: ["a", "b"], language: "", voice: "", context: context)
        #expect(plays("a") == Data([1]) && plays("b") == nil)
        #expect(plays("outside") == Data([4]), "only the set")
        #expect(other.isInUse, "only this voice")

        TileAudioVariant.useTakes(for: ["a", "b", "never recorded"], language: "", voice: "", context: context)
        #expect(plays("a") == Data([2]) && plays("b") == Data([3]))
    }

    @Test func usingRecordingsLeavesATakeAlreadyPicked() {
        let context = TestStore.freshContainer().mainContext
        for (marker, use) in [(UInt8(1), true), (2, false)] {
            TileAudioVariant.addTake(tileKey: "a", language: "", voice: "", audioData: Data([marker]),
                                     use: use, context: context)
        }
        TileAudioVariant.useTakes(for: ["a"], language: "", voice: "", context: context)
        #expect(TileAudioVariant.clip(for: "a", language: "", voice: "", context: context) == Data([1]))
    }

    @Test func aSelectionGoesThroughEverythingPicked() {
        let order = PageRecording(tiles: [TileEntry(key: "a"), TileEntry(key: "food", link: "food", isAudible: false),
                                          TileEntry(key: "b", isConcealed: true), TileEntry(key: "a")],
                                  vocabulary: vocabulary(["a", "food", "b"]), isSelection: true)
        #expect(order.words.map(\.key) == ["a", "food", "b"], "picked folders and hidden words count")
        #expect(order.others.isEmpty)
        #expect(order.next(after: "a", recorded: ["food"]) == "food", "a recorded word that was picked is not passed over")
        #expect(order.start(recorded: ["a"]) == "food")
        #expect(order.start(recorded: ["a", "food", "b"]) == "a", "all recorded: start again")
    }
}
}
