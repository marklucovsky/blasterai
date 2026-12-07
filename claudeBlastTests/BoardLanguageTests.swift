// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  BoardLanguageTests.swift
//  claudeBlastTests
//
//  A board in another language (stage 4 PR B), and words that exist only in
//  one language (`ConceptKey`).
//

import Foundation
import SwiftData
import Testing
@testable import claudeBlast

extension SerialTests {
@Suite(.serialized)
@MainActor
struct BoardLanguageTests {

    // MARK: - The board's language

    @Test func emptyIsEnglish() {
        #expect(BoardLanguage.isEnglish(""))
        #expect(BoardLanguage.isEnglish("en-US"))
        #expect(!BoardLanguage.isEnglish("ny"))
        #expect(BoardLanguage.locale(for: "") == nil)
        #expect(BoardLanguage.locale(for: "es")?.identifier == "es")
    }

    /// The language survives export and import, and English writes nothing.
    @Test func languageRoundTripsThroughAFile() throws {
        let context = TestStore.freshContext()
        let eat = TileModel(key: "eat", value: "eat", wordClass: "actions")
        context.insert(eat)
        let scene = BlasterScene(name: "Chichewa", homePageKey: "home")
        scene.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "eat", link: "")])]
        scene.languageRaw = "ny"
        context.insert(scene)

        let file = SceneExporter.export(scene, tileLookup: ["eat": eat])
        #expect(file.language == "ny")
        let data = try SceneExporter.encode(file)
        #expect(String(decoding: data, as: UTF8.self).contains("\"language\" : \"ny\""))

        let imported = try SceneImporter.importJSON(data, context: context)
        #expect(imported.scene.languageRaw == "ny")
        #expect(!imported.scene.isEnglish)

        scene.languageRaw = ""
        let english = try SceneExporter.encode(SceneExporter.export(scene, tileLookup: ["eat": eat]))
        #expect(!String(decoding: english, as: UTF8.self).contains("\"language\""))
    }

    /// An English board's hash is what it was before the field existed; a
    /// language is content.
    @Test func languageIsContentOnlyWhenSet() {
        let scene = BlasterScene(name: "B", homePageKey: "home")
        scene.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "eat", link: "")])]
        let english = scene.contentHash
        scene.languageRaw = ""
        #expect(scene.contentHash == english)
        scene.languageRaw = "es"
        #expect(scene.contentHash != english)
    }

    /// Sentences are English-side, so a board in another language says single words.
    @Test func aNonEnglishBoardNeverGenerates() {
        let engine = SentenceEngine(provider: MockSentenceProvider())
        engine.isMissingKey = false
        #expect(engine.canGenerateSentences)
        engine.boardLanguage = "ny"
        #expect(!engine.canGenerateSentences)
        engine.boardLanguage = "en"
        #expect(engine.canGenerateSentences)
    }

    private let voices: [(identifier: String, language: String, quality: Int)] = [
        ("en.samantha", "en-US", 2),
        ("es.monica", "es-ES", 1),
        ("es.paulina.premium", "es-MX", 3),
    ]

    @Test func aMatchingPreferredVoiceIsKept() {
        #expect(BoardLanguage.voice(for: "es", preferred: "es.monica", voices: voices) == "es.monica")
    }

    @Test func otherwiseTheBestVoiceForTheLanguage() {
        #expect(BoardLanguage.voice(for: "es", preferred: "en.samantha", voices: voices) == "es.paulina.premium")
    }

    /// No Chichewa voice: silence, never English reading Chichewa.
    @Test func noVoiceForTheLanguageIsSilence() {
        #expect(BoardLanguage.voice(for: "ny", preferred: "en.samantha", voices: voices) == nil)
    }

    // MARK: - Words in one language

    @Test func aTaggedWordIsStoredWithAHyphen() {
        #expect(TileModel.normalizeKey("ny:nsima") == "ny-nsima")
        #expect(TileModel.normalizeKey("NY: Nsima") == "ny-nsima")
        #expect(ConceptKey.display("ny-nsima") == "ny:nsima")
        #expect(ConceptKey.language(of: "ny-nsima") == "ny")
        #expect(ConceptKey.base(of: "ny-nsima") == "nsima")
    }

    /// Only a board language counts as a tag.
    @Test func ordinaryKeysAreLeftAlone() {
        #expect(TileModel.normalizeKey("be quiet") == "be_quiet")
        #expect(TileModel.normalizeKey("no_way") == "no_way")
        #expect(TileModel.normalizeKey("t-shirt") == "t-shirt")
        #expect(ConceptKey.display("t-shirt") == "t-shirt")
        #expect(ConceptKey.language(of: "ok-sign") == nil)
        #expect(ConceptKey.name(fromTyped: "ok:go") == "ok:go")
    }

    /// Typed in a cell, `ny:nsima, food` makes a word keyed `ny-nsima`, named
    /// "nsima", and the cell reads back as typed.
    @Test func aTaggedWordTypedInACell() {
        let parsed = BoardCell.parse("ny:nsima, food")
        guard case .cell(.new(let word)?, nil) = parsed else {
            Issue.record("parsed as \(parsed)"); return
        }
        #expect(word.displayName == "nsima")
        guard case .plan(let plan) = BoardCell.resolve(parsed, lookup: [:], scenePages: [], systemPages: []) else {
            Issue.record("did not resolve"); return
        }
        #expect(plan.entry.key == "ny-nsima")
        #expect(BoardCell.format(plan.entry) == "ny:nsima")

        guard case .plan(let bare) = BoardCell.resolve(BoardCell.parse("ny:moni"), lookup: [:],
                                                       scenePages: [], systemPages: []) else {
            Issue.record("bare word did not resolve"); return
        }
        #expect(bare.entry.key == "ny-moni")
        #expect(bare.newWord?.displayName == "moni")
    }

    /// A carried word keeps its part of speech, so its colour survives the trip:
    /// the Chichewa demo's own word `ny-ndiwo` (relish) is a noun.
    @Test func aCarriedWordKeepsItsPartOfSpeech() throws {
        let source = TestStore.freshContext()
        let ndiwo = TileModel(key: "ny-ndiwo", value: "ndiwo", wordClass: "food")
        ndiwo.storedPartOfSpeech = .noun
        source.insert(ndiwo)
        let scene = BlasterScene(name: "Chichewa", homePageKey: "home")
        scene.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "ny-ndiwo", link: "")])]
        source.insert(scene)
        let data = try SceneExporter.encode(SceneExporter.export(scene, tileLookup: ["ny-ndiwo": ndiwo]))
        #expect(String(decoding: data, as: UTF8.self).contains("\"partOfSpeech\" : \"noun\""))

        let target = TestStore.freshContext()
        _ = try SceneImporter.importJSON(data, context: target)
        let imported = try target.fetch(FetchDescriptor<TileModel>()).first { $0.key == "ny-ndiwo" }
        #expect(imported?.storedPartOfSpeech == .noun)
    }

    // MARK: - The kit's source board

    /// BlasterAI 60 exports whole, every page in the file, which is what
    /// `tools/apply_labels.py` labels. With `BLASTER_EXPORT_DIR` set (pass
    /// `TEST_RUNNER_BLASTER_EXPORT_DIR=…` to xcodebuild) it also writes the
    /// file there, so the demo boards can be rebuilt from the shipping board.
    @Test func blasterAI60ExportsWhole() throws {
        let context = TestStore.freshContext()
        let result = BootstrapLoader.loadDefaultVocabulary(context: context)
        let lookup = Dictionary(result.tiles.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let file = SceneExporter.export(result.scene, defaultTileKeys: Set(lookup.keys), tileLookup: lookup)
        #expect(file.pages.count == result.scene.pages.count)
        #expect(file.pages.contains { $0.key == file.homePageKey })
        #expect(file.tiles == nil, "every word is a bundled word")

        if let dir = ProcessInfo.processInfo.environment["BLASTER_EXPORT_DIR"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("BlasterAI60.blasterboard")
            try SceneExporter.encode(file).write(to: url)
        }
    }
}
}
