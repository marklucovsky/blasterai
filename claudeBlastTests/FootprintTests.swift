// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  FootprintTests.swift
//  claudeBlastTests
//
//  L2: what a board brought, and what goes with it when it is deleted.
//  docs/design-on-device-artifacts.md, "Rules that follow".
//

import Testing
import SwiftData
import Foundation
@testable import claudeBlast

extension SerialTests {
@MainActor
@Suite(.serialized)
struct FootprintTests {

    private let farm = "test.example/ny-farm"
    private let zoo = "test.example/zoo"

    private func bytes(_ marker: UInt8) -> Data { Data([0x00, 0x00, 0x00, 0x18, marker] + Array(repeating: marker, count: 32)) }

    @discardableResult
    private func board(_ id: String, language: String = "ny-MW", voice: String = "ny:a", pages: [PageSpec],
                       row: PageSpec? = nil, in context: ModelContext) -> BlasterScene {
        let scene = BlasterScene(name: id)
        scene.sceneID = id
        scene.languageRaw = language
        scene.voiceKey = voice
        scene.pages = pages
        if let row { scene.ownRow = row }
        context.insert(scene)
        return scene
    }

    @discardableResult
    private func word(_ key: String, owner: String, alias: String = "", in context: ModelContext) -> TileModel {
        let tile = TileModel(key: key, wordClass: "object")
        tile.sourceID = owner
        if !alias.isEmpty { tile.bundleImage = alias }
        context.insert(tile)
        return tile
    }

    private func art(_ key: String, look: String = "MW", owner: String, in context: ModelContext) {
        TileArtVariant.upsert(tileKey: key, imageSet: .classic, look: look, imageData: bytes(1),
                              source: owner, context: context)
    }

    private func clip(_ key: String, voice: String = "ny:a", owner: String, in context: ModelContext) {
        TileAudioVariant.upsert(tileKey: key, languageRaw: "ny", voiceKey: voice, audioData: bytes(2),
                                source: owner, context: context)
    }

    private func count<M: PersistentModel>(_ model: M.Type, _ context: ModelContext) -> Int {
        (try? context.fetchCount(FetchDescriptor<M>())) ?? -1
    }

    // MARK: - Board delete

    @Test func deletingABoardTakesWhatOnlyItBrought() throws {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        word("goat", owner: farm, in: context)
        art("goat", owner: farm, in: context)
        clip("goat", owner: farm, in: context)

        let plan = Footprint.plan(removing: [scene], context: context)
        #expect(plan.tiles.count == 1 && plan.art.count == 1 && plan.clips.count == 1)
        context.delete(scene)
        Footprint.apply(plan, context: context)
        try context.save()

        #expect(count(TileModel.self, context) == 0)
        #expect(count(TileArtVariant.self, context) == 0)
        #expect(count(TileAudioVariant.self, context) == 0)
    }

    @Test func whatAnotherBoardStillUsesStays() throws {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        // Same word, same look, same language: the zoo needs all three.
        board(zoo, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        word("goat", owner: farm, in: context)
        art("goat", owner: farm, in: context)
        clip("goat", owner: farm, in: context)

        #expect(Footprint.plan(removing: [scene], context: context).isEmpty)
    }

    @Test func aPictureInALookNoBoardShowsGoes() {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        // An English zoo shows universal goats, not Malawian ones; an English
        // board's clips are filed under "" not "ny".
        board(zoo, language: "", pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        word("goat", owner: farm, in: context)
        art("goat", owner: farm, in: context)
        clip("goat", owner: farm, in: context)

        let plan = Footprint.plan(removing: [scene], context: context)
        #expect(plan.tiles.isEmpty, "the zoo still places the word")
        #expect(plan.art.count == 1)
        #expect(plan.clips.count == 1)
    }

    @Test func localAndOtherOwnersRowsAreNeverTouched() {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat"), TileEntry(key: "cow")])],
                          in: context)
        word("goat", owner: "", in: context)          // edited here
        word("cow", owner: zoo, in: context)          // someone else's
        art("goat", owner: "", in: context)
        clip("cow", owner: zoo, in: context)

        #expect(Footprint.plan(removing: [scene], context: context).isEmpty)
    }

    @Test func aWordWithAPictureMadeHereStays() {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        word("goat", owner: farm, in: context)
        art("goat", look: "", owner: "", in: context)   // Generate on this device

        let plan = Footprint.plan(removing: [scene], context: context)
        #expect(plan.tiles.isEmpty)
    }

    @Test func editingAWordMakesItLocal() {
        let context = TestStore.freshContainer().mainContext
        let goat = word("goat", owner: farm, in: context)
        let cow = word("cow", owner: farm, in: context)
        TileArtBorrow.use(cow, on: goat)
        #expect(goat.sourceID.isEmpty)
    }

    @Test func aStayingWordsAliasKeepsItsSource() {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        board(zoo, language: "", pages: [PageSpec(key: "home", tiles: [TileEntry(key: "kid")])], in: context)
        word("goat", owner: farm, in: context)
        word("kid", owner: "", alias: "goat", in: context)  // draws goat's picture
        art("goat", look: "", owner: farm, in: context)

        let plan = Footprint.plan(removing: [scene], context: context)
        #expect(plan.tiles.isEmpty, "kid's picture is goat's")
        #expect(plan.art.isEmpty, "the zoo shows it, through kid")
    }

    /// A1: a clip in a voice no remaining board names would never play, so it
    /// goes even though the language matches. Build 16 kept it, because
    /// playback fell back to any voice in the language.
    @Test func aClipInAVoiceNoBoardNamesGoes() {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        board(zoo, voice: "ny:z", pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        clip("goat", voice: "ny:a", owner: farm, in: context)
        #expect(Footprint.plan(removing: [scene], keepVoices: [], context: context).clips.count == 1)
    }

    @Test func aProfilesRecordedVoiceIsKept() {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        let kid = ChildProfile(displayName: "A")
        kid.recordedVoiceKey = "ny:a"
        context.insert(kid)
        clip("goat", voice: "ny:a", owner: farm, in: context)
        #expect(Footprint.plan(removing: [scene], context: context).clips.isEmpty)
    }

    @Test func aUniversalClipStaysWhileTheWordIsPlaced() {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        board(zoo, voice: "", pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        clip("goat", voice: "", owner: farm, in: context)
        #expect(Footprint.plan(removing: [scene], context: context).clips.isEmpty)
    }

    @Test func theFallbackVoiceIsKept() {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        clip("goat", voice: "ny:a", owner: farm, in: context)
        clip("goat", voice: "ny:b", owner: farm, in: context)

        let plan = Footprint.plan(removing: [scene], keepVoices: ["ny:b"], context: context)
        #expect(plan.clips.map(\.voiceKey) == ["ny:a"])
    }

    @Test func theRowAndCoversCountAsUse() {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        board(zoo, pages: [PageSpec(key: "animals", tiles: [], cover: "goat")],
              row: PageSpec(key: "row", tiles: [TileEntry(key: "hen")]), in: context)
        word("goat", owner: farm, in: context)
        word("hen", owner: farm, in: context)

        #expect(Footprint.plan(removing: [scene], context: context).tiles.isEmpty)
    }

    @Test func applyClearsCachedSentencesWithAGoneWord() throws {
        let context = TestStore.freshContainer().mainContext
        let scene = board(farm, pages: [PageSpec(key: "home", tiles: [TileEntry(key: "goat")])], in: context)
        word("goat", owner: farm, in: context)
        context.insert(SentenceCache(tiles: [TileSelection(key: "goat", value: "goat", wordClass: "object")],
                                     stage: .twoThree, sentence: "a goat"))
        Footprint.apply(Footprint.plan(removing: [scene], context: context), context: context)
        try context.save()
        #expect(count(SentenceCache.self, context) == 0)
    }

    // MARK: - Import undo

    private func importedFarm() throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "@type": BlasterSceneFormat.mediaType,
            "version": "1.0.0",
            "id": farm,
            "name": "Famu",
            "description": "",
            "homePageKey": "home",
            "language": "ny",
            "voice": "ny:a",
            "pages": [["key": "home", "tiles": [["key": "mbuzi", "isAudible": true, "link": ""]]]],
            "tiles": [[
                "key": "mbuzi", "wordClass": "animals", "displayName": "mbuzi",
                "audio": [["language": "ny", "voiceKey": "ny:a",
                           "audioData": bytes(3).base64EncodedString()]],
            ]],
        ] as [String: Any])
    }

    @Test func importStampsNewWordsAndUndoTakesClips() throws {
        let context = TestStore.freshContainer().mainContext
        let result = try SceneImporter.importJSON(try importedFarm(), context: context)
        let mbuzi = try #require(try context.fetch(FetchDescriptor<TileModel>()).first { $0.key == "mbuzi" })
        #expect(mbuzi.sourceID == farm)
        #expect(count(TileAudioVariant.self, context) == 1)

        try SceneImporter.undo(result, context: context)
        try context.save()
        #expect(count(BlasterScene.self, context) == 0)
        #expect(count(TileModel.self, context) == 0)
        #expect(count(TileAudioVariant.self, context) == 0, "undo used to leave the clips")
    }

    // MARK: - Profile delete

    @Test func deletingAProfileTakesItsMePageCacheAndHistory() throws {
        let context = TestStore.freshContainer().mainContext
        let kid = ChildProfile(displayName: "A")
        let other = ChildProfile(displayName: "B")
        context.insert(kid); context.insert(other)
        board(MeScene.sceneID(forProfileID: kid.id), language: "",
              pages: [PageSpec(key: "home", tiles: [])], in: context)
        board(MeScene.sceneID(forProfileID: other.id), language: "",
              pages: [PageSpec(key: "home", tiles: [])], in: context)
        let eat = [TileSelection(key: "eat", value: "eat", wordClass: "actions")]
        context.insert(SentenceCache(tiles: eat, stage: .twoThree, sentence: "a", childID: kid.id))
        context.insert(SentenceCache(tiles: eat, stage: .twoThree, sentence: "b", childID: other.id))
        context.insert(LoggedUtterance(tileKeys: ["eat"], sentence: "a", childID: kid.id))
        context.insert(LoggedNavigation(fromPageKey: "home", toPageKey: "food", linkKey: "food", childID: kid.id))
        try context.save()

        ProfileRemoval.remove(kid, context: context)
        try context.save()

        #expect(count(ChildProfile.self, context) == 1)
        #expect(try context.fetch(FetchDescriptor<BlasterScene>()).map(\.sceneID)
                == [MeScene.sceneID(forProfileID: other.id)])
        #expect(try context.fetch(FetchDescriptor<SentenceCache>()).map(\.childID) == [other.id])
        #expect(count(LoggedUtterance.self, context) == 0)
        #expect(count(LoggedNavigation.self, context) == 0)
    }

    // MARK: - Dedup

    @Test func dedupCollapsesClipsAndReceivedPacks() throws {
        let context = TestStore.freshContainer().mainContext
        for _ in 0..<2 {
            let row = TileAudioVariant(tileKey: "goat", languageRaw: "ny", voiceKey: "ny:a", audioData: bytes(4))
            context.insert(row)
            context.insert(ReceivedPack(packID: "p1", slug: "p1", displayName: "Pack"))
        }
        try context.save()
        CloudKitDedupReconciler.reconcile(context: context)
        #expect(count(TileAudioVariant.self, context) == 1)
        #expect(count(ReceivedPack.self, context) == 1)
    }
}
}
