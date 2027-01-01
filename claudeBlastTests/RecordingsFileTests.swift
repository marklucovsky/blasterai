// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  RecordingsFileTests.swift
//  claudeBlastTests
//
//  Save Recordings: the `.blastersounds` file out and back, and what a board's
//  recordings are.
//

import Testing
import Foundation
import SwiftData
@testable import claudeBlast

extension SerialTests {
@MainActor
@Suite(.serialized)
struct RecordingsFileTests {
    private static let clip: Data = tone(0.4)
    private static let other: Data = tone(0.6)

    private static func tone(_ seconds: Double) -> Data {
        let samples = (0..<Int(seconds * ClipAudio.rate)).map { Float(0.3 * sin(Double($0) * 0.06)) }
        return try! ClipAudio(samples: samples).encoded()
    }

    private func store(_ words: String...) -> ModelContext {
        let context = TestStore.freshContext()
        for word in words { context.insert(TileModel(key: word, wordClass: "actions")) }
        return context
    }

    @discardableResult
    private func take(_ key: String, _ data: Data = clip, language: String = "", voice: String = "",
                      use: Bool = true, author: String = "", in context: ModelContext) -> TileAudioVariant {
        TileAudioVariant.addTake(tileKey: key, language: language, voice: voice, audioData: data,
                                 use: use, author: author, context: context)
    }

    private func saved(_ context: ModelContext) throws -> Data {
        try RecordingsFile.archive(SavedRecording.all(context: context), title: "Test recordings")
    }

    @discardableResult
    private func open(_ data: Data, useFile: Bool = false, in context: ModelContext) throws -> RecordingsImport {
        let plan = RecordingsImport(try RecordingsFile.read(data).recordings, context: context)
        plan.apply(useFile: useFile)
        return plan
    }

    private func facts(_ context: ModelContext) -> Set<String> {
        Set(TileAudioVariant.allTakes(context: context).map {
            "\($0.tileKey)|\($0.languageRaw)|\($0.voiceKey)|\($0.isInUse)|\($0.provenance)|\($0.audioData.hashValue)|\($0.sourceID)"
        })
    }

    private func plays(_ key: String, _ context: ModelContext) -> Data? {
        TileAudioVariant.clip(for: key, language: "", voice: "", context: context)
    }

    // MARK: - The file

    @Test func everythingComesBackOnAnEmptyDevice() throws {
        var context = store("eat", "go")
        take("eat", Self.clip, author: "Ana, SLP", in: context)
        take("eat", Self.other, use: false, in: context)
        take("go", language: "ny", voice: "board:example.org/x", in: context)
        let before = facts(context)
        let file = try saved(context)

        context = store("eat", "go")
        let plan = try open(file, in: context)
        #expect(plan.fresh.count == 3 && plan.held.isEmpty && plan.unknown.isEmpty && plan.keeping == 0)
        #expect(facts(context) == before, "same ids, voices, who made them, and which is in use")
        #expect(plays("eat", context) == Self.clip)
    }

    @Test func theManifestReadsAsAKitsSoundFolderDoes() throws {
        let context = store("eat")
        take("eat", author: "Ana, SLP", in: context)
        let zip = try Zip(try saved(context))
        let json = try #require(try zip.file("manifest.json"))
        let manifest = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        let word = try #require((manifest["words"] as? [[String: Any]])?.first)
        #expect(word["key"] as? String == "eat" && word["language"] as? String == "en")
        #expect(word["recordedBy"] as? String == "Ana, SLP")
        #expect(abs((word["ms"] as? Int ?? 0) - 400) < 100)
        #expect(try zip.file(try #require(word["file"] as? String)) == Self.clip, "the clip as it was, playable on its own")
    }

    @Test func openingTwiceChangesNothing() throws {
        let context = store("eat")
        take("eat", in: context)
        let file = try saved(context), before = facts(context)
        let plan = try open(file, in: context)
        #expect(plan.fresh.isEmpty && plan.held.count == 1 && plan.keeping == 0)
        #expect(facts(context) == before)
    }

    @Test func aDeletedTakeReturnsAndATrimmedOneStays() throws {
        let context = store("eat", "go")
        let gone = take("eat", in: context), trimmed = take("go", in: context)
        let file = try saved(context)
        context.delete(gone)
        trimmed.audioData = Self.other
        try open(file, in: context)
        #expect(plays("eat", context) == Self.clip)
        #expect(plays("go", context) == Self.other)
    }

    @Test func aWordKeepsWhatItPlaysUnlessTold() throws {
        var context = store("eat")
        take("eat", Self.clip, in: context)
        let file = try saved(context)

        context = store("eat")
        take("eat", Self.other, in: context)
        let plan = try open(file, in: context)
        #expect(plan.keeping == 1 && plan.fresh.count == 1)
        #expect(plays("eat", context) == Self.other && TileAudioVariant.allTakes(context: context).count == 2)

        try open(file, useFile: true, in: context)
        #expect(plays("eat", context) == Self.clip, "a take already here can be switched to")
        #expect(TileAudioVariant.allTakes(context: context).count == 2)
    }

    @Test func aWordPutBackToItsOriginalStaysThere() throws {
        let context = store("eat")
        take("eat", in: context)
        let file = try saved(context)
        TileAudioVariant.useOriginals(for: ["eat"], language: "", voice: "", context: context)
        #expect(try open(file, in: context).keeping == 1)
        #expect(plays("eat", context) == nil)
    }

    @Test func aWordThisDeviceLacksIsNamed() throws {
        var context = store("eat", "grandpa_joe")
        take("eat", in: context)
        take("grandpa_joe", in: context)
        let file = try saved(context)
        context = store("eat")
        let plan = try open(file, in: context)
        #expect(plan.unknown.count == 1 && plan.fresh.count == 1)
        #expect(TileAudioVariant.allTakes(context: context).map(\.tileKey) == ["eat"])
    }

    @Test func onlyRecordingsMadeHereAreSaved() throws {
        let context = store("eat")
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "ny:mms-1", audioData: Self.clip,
                                source: "kit:ny-MW", context: context)
        #expect(throws: RecordingsFileError.nothingToSave) { try saved(context) }
    }

    /// A file by hand: a manifest edited, a clip swapped.
    private func forged(_ entry: (inout RecordingsManifest.Entry) -> Void = { _ in }, clip: Data = clip,
                        version: String = "1.0.0", at path: String? = nil) throws -> Data {
        var word = RecordingsManifest.Entry(key: "eat", label: "eat", language: "en", voice: "", take: "17-ABCDEF01",
                                            recorded: .now, inUse: true, file: "audio/eat-1.m4a")
        entry(&word)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = try encoder.encode(RecordingsManifest(version: version, title: "T", saved: .now, words: [word]))
        return ZipWriter.archive([("manifest.json", json), (path ?? word.file, clip)])
    }

    @Test func badClipsAreSkippedAndCounted() throws {
        #expect(try RecordingsFile.read(forged()).recordings.count == 1)
        let bad = [
            try forged(clip: Data("not audio".utf8)),
            try forged(clip: Self.clip + Data(count: TileAudioVariant.maxClipSize)),
            try forged({ $0.file = "../eat.m4a" }),
            try forged({ $0.file = "audio/../../eat.m4a" }),
            try forged({ $0.take = "a/b" }),
            try forged(at: "audio/elsewhere.m4a"),
        ]
        for (index, file) in bad.enumerated() {
            let contents = try RecordingsFile.read(file)
            #expect(contents.recordings.isEmpty && contents.unreadable == 1, "file \(index)")
        }
    }

    @Test func otherFilesAreRefused() throws {
        #expect(throws: RecordingsFileError.newerVersion("2.0.0")) { try RecordingsFile.read(forged(version: "2.0.0")) }
        #expect(throws: RecordingsFileError.notRecordings) { try RecordingsFile.read(Data("hello".utf8)) }
        #expect(throws: RecordingsFileError.notRecordings) { try RecordingsFile.read(ZipWriter.archive([("a.txt", Data())])) }
    }

    /// Renamed to `.zip`, or its extension lost on the way.
    @Test func aZipOfRecordingsIsNotASpreadsheet() throws {
        func kind(_ data: Data) throws -> String {
            switch try ImportSource.kind(of: data, fileExtension: "zip") {
            case .blaster(let ext), .spreadsheet(let ext): ext
            }
        }
        #expect(try kind(forged()) == BlasterSoundsFormat.fileExtension)
        #expect(try kind(XLSX.write([SpreadsheetTab(name: "A", rows: [["eat"]])])) == "xlsx")
    }

    // MARK: - A board's recordings

    private func scene(_ name: String, _ pages: [PageSpec], designed: Bool = false, in context: ModelContext) -> BlasterScene {
        let scene = BlasterScene(name: name)
        scene.sceneID = name
        scene.homePageKey = "home"
        if designed { scene.designedFor = PageTemplate.designedFor }
        scene.pages = pages
        context.insert(scene)
        return scene
    }

    private func words(_ board: BlasterScene, _ scenes: [BlasterScene], _ context: ModelContext) -> [String] {
        BoardPages(board, scenes: scenes).recordings(kits: [], recordedVoice: "", context: context).map(\.entry.key)
    }

    /// Our board: Home → Small words → Phrases → Home, in a circle.
    private func system(in context: ModelContext) -> BlasterScene {
        let board = scene("sys", [
            PageSpec(key: "home", tiles: [TileEntry(key: "eat"), TileEntry(key: "small", link: "small_words", isAudible: false)]),
            PageSpec(key: "small_words", tiles: [TileEntry(key: "phrases", link: "phrases", isAudible: false)]),
            PageSpec(key: "phrases", tiles: [TileEntry(key: "all_done"), TileEntry(key: "small", link: "small_words", isAudible: false)]),
            PageSpec(key: "orphan", tiles: [TileEntry(key: "lonely")]),
        ], designed: true, in: context)
        board.isDefault = true
        return board
    }

    @Test func aCopiedBoardReachesOurPagesInACircle() {
        let context = store("eat", "small", "phrases", "all_done", "lonely", "go")
        let system = system(in: context)
        let copy = scene("mine", [PageSpec(key: "home", tiles: [
            TileEntry(key: "go"), TileEntry(key: "small", link: TileToken.systemLink(to: "small_words"), isAudible: false),
        ])], designed: true, in: context)
        for key in ["eat", "all_done", "lonely", "go"] { take(key, in: context) }
        #expect(words(copy, [system, copy], context) == ["go", "all_done"], "one page of its own, and what it opens")
        #expect(Set(words(system, [system, copy], context)) == ["eat", "all_done", "lonely"])
    }

    @Test func itsOwnCopyOfAPageStandsInForOurs() {
        let context = store("go", "small", "phrases", "all_done", "my_phrase", "eat")
        let system = system(in: context)
        let copy = scene("mine", [
            PageSpec(key: "home", tiles: [TileEntry(key: "small", link: TileToken.systemLink(to: "small_words"), isAudible: false)]),
            PageSpec(key: "phrases", tiles: [TileEntry(key: "my_phrase")], shadows: "phrases"),
        ], designed: true, in: context)
        take("all_done", in: context)
        take("my_phrase", in: context)
        #expect(words(copy, [system, copy], context) == ["my_phrase"])
        #expect(BoardPages(copy, scenes: [system, copy]).pages.count { $0.page.key == "phrases" } == 1)
    }

    @Test func aMountedBoardSpeaksInItsOwnVoice() {
        let context = store("eat", "cow")
        let farm = scene("farm", [
            PageSpec(key: "home", tiles: [TileEntry(key: "barn", link: "barn", isAudible: false)]),
            PageSpec(key: "barn", tiles: [TileEntry(key: "cow")]),
        ], in: context)
        farm.voiceKey = "ana"
        let board = scene("board", [PageSpec(key: "home", tiles: [
            TileEntry(key: "eat"), TileEntry(key: "farm", link: TileToken.sceneLink("farm", to: "home"), isAudible: false),
        ])], in: context)
        take("cow", voice: "ana", in: context)
        take("eat", voice: "ana", in: context)
        take("eat", voice: "", in: context)
        let found = BoardPages(board, scenes: [board, farm]).recordings(kits: [], recordedVoice: "", context: context)
        #expect(found.map { "\($0.entry.key)/\($0.entry.voice)" } == ["eat/", "cow/ana"])
    }

    @Test func hiddenWordsCountAndAWordOnTwoPagesIsOnce() {
        let context = store("eat", "stop", "later")
        let board = scene("board", [
            PageSpec(key: "home", tiles: [TileEntry(key: "eat"), TileEntry(key: "stop", isConcealed: true),
                                          TileEntry(key: "later", revealLevel: 3)]),
            PageSpec(key: "two", tiles: [TileEntry(key: "eat")]),
        ], in: context)
        board.applyLevelDeclaration(count: 3, initial: 1)
        for key in ["eat", "stop", "later"] { take(key, in: context) }
        #expect(words(board, [board], context) == ["eat", "stop", "later"])
    }
}
}
