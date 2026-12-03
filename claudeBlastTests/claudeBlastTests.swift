// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  claudeBlastTests.swift
//  claudeBlastTests
//
//  Created by MARK LUCOVSKY on 2/16/26.
//

import Testing
import SwiftData
import Foundation
@testable import claudeBlast

extension SerialTests {
@MainActor
@Suite(.serialized)
struct claudeBlastTests {

    private func makeTestContainer() throws -> ModelContainer {
        return TestStore.freshContainer()
    }

    @Test func tileModelKeyNormalization() throws {
        let tile = TileModel(key: "Graham_Cracker", wordClass: "food")
        #expect(tile.key == "graham_cracker")
        #expect(tile.displayName == "graham cracker")
        #expect(tile.value == "graham cracker")
        #expect(tile.bundleImage == "graham_cracker")
        #expect(tile.wordClass == "food")
    }

    @Test func metricEventCreation() throws {
        let event = MetricEvent(subjectType: "tile", subjectKey: "eat", eventType: .selected)
        #expect(event.subjectType == "tile")
        #expect(event.subjectKey == "eat")
        #expect(event.eventType == .selected)
    }

    @Test func metricEventInsertAndQuery() throws {
        let container = try makeTestContainer()
        let context = container.mainContext

        context.insert(MetricEvent(subjectType: "tile", subjectKey: "eat", eventType: .selected))
        context.insert(MetricEvent(subjectType: "tile", subjectKey: "eat", eventType: .selected))
        context.insert(MetricEvent(subjectType: "tile", subjectKey: "pizza", eventType: .selected))
        context.insert(MetricEvent(subjectType: "cache", subjectKey: "eat,mom", eventType: .hit))

        let eatSelected = try context.fetch(
            FetchDescriptor<MetricEvent>(predicate: #Predicate {
                $0.subjectKey == "eat" && $0.subjectType == "tile"
            })
        )
        #expect(eatSelected.count == 2)

        let allTileEvents = try context.fetch(
            FetchDescriptor<MetricEvent>(predicate: #Predicate {
                $0.subjectType == "tile"
            })
        )
        #expect(allTileEvents.count == 3)
    }

    @Test func pageSpecWithOrderedTiles() throws {
        let page = PageSpec(key: "home", tiles: [
            TileEntry(key: "eat", link: "eat", isAudible: true)
        ])
        #expect(page.key == "home")
        #expect(page.tiles.count == 1)
        #expect(page.tiles.first?.key == "eat")
    }

    @Test func tileEntryDefaults() throws {
        let entry = TileEntry(key: "home")
        #expect(entry.link == "")
        #expect(entry.isAudible == true)
    }

    @Test func sentenceCacheOrderIndependentKey() throws {
        let sels = [
            TileSelection(key: "mom", value: "mom", wordClass: "people"),
            TileSelection(key: "eat", value: "eat", wordClass: "actions"),
            TileSelection(key: "pizza", value: "pizza", wordClass: "food"),
        ]
        let cache1 = SentenceCache(tiles: sels, stage: .twoThree, sentence: "test")
        let cache2 = SentenceCache(tiles: sels.reversed(), stage: .twoThree, sentence: "test")
        #expect(cache1.cacheKey == cache2.cacheKey)
        // Key folds in the model/prompt version + stage + per-tile word class; tiles remain sorted.
        #expect(cache1.cacheKey == "\(CacheKeyPolicy.versionToken)/bII-III#eat:actions,mom:people,pizza:food")
    }

    @Test func tileSelectionLogic() throws {
        let eat = TileModel(key: "eat", wordClass: "actions")
        let pizza = TileModel(key: "pizza", wordClass: "food")
        let mom = TileModel(key: "mom", wordClass: "people")
        let drink = TileModel(key: "drink", wordClass: "actions")
        let water = TileModel(key: "water", wordClass: "food")

        let maxTiles = 4
        var selectedTiles: [TileModel] = []

        // Add tiles up to max
        for tile in [eat, pizza, mom, drink] {
            if selectedTiles.count < maxTiles {
                selectedTiles.append(tile)
            }
        }
        #expect(selectedTiles.count == 4)

        // Cannot exceed max
        if selectedTiles.count < maxTiles {
            selectedTiles.append(water)
        }
        #expect(selectedTiles.count == 4)

        // Remove by index (tap-to-remove)
        selectedTiles.remove(at: 1) // removes pizza
        #expect(selectedTiles.count == 3)
        #expect(selectedTiles[0].key == "eat")
        #expect(selectedTiles[1].key == "mom")

        // Clear all
        selectedTiles.removeAll()
        #expect(selectedTiles.isEmpty)
    }

    @Test func navigationTileHasLink() throws {
        let navTile = TileEntry(key: "food", link: "food_page", isAudible: false)
        #expect(!navTile.link.isEmpty)
        #expect(!navTile.isAudible)

        let audibleNavTile = TileEntry(key: "food", link: "food_page", isAudible: true)
        #expect(!audibleNavTile.link.isEmpty)
        #expect(audibleNavTile.isAudible)
    }

    @Test func bootstrapLoaderIntegration() throws {
        let container = try makeTestContainer()
        let result = BootstrapLoader.loadDefaultVocabulary(context: container.mainContext)

        #expect(result.tiles.count > 400)
        #expect(result.pages.count > 5)

        let homePage = result.pages.first { $0.key == "home" }
        #expect(homePage != nil)
        #expect(homePage!.tiles.count > 0)

        let snackTile = result.tiles.first { $0.key == "snack" }
        #expect(snackTile != nil)
        #expect(snackTile!.displayName == "snack")
    }

    @Test func bootstrapCreatesDefaultScene() throws {
        let container = try makeTestContainer()
        let result = BootstrapLoader.loadDefaultVocabulary(context: container.mainContext)

        #expect(result.scene.isDefault)
        #expect(result.scene.isActive)
        // The name carries the system-supplied marker so the caregiver can see
        // at a glance which board is ours; `baseName` is what a copy is named after.
        #expect(result.scene.name == "BlasterAI 60" + BlasterScene.systemSuppliedSuffix)
        #expect(result.scene.baseName == "BlasterAI 60")
        #expect(result.scene.homePageKey == "home")
        // Core-First is sourced from scenes/core_first.json — 14 pages:
        // home + 16 topic pages (people/social/actions/describe/food/drinks/
        // places/play_activities/body_health/colors_shapes/weather/time_when/
        // keyboard/questions/feelings/groups). result.pages is the same
        // materialized list, so the counts match.
        //
        // Was 13. `food_drinks` was removed when `eat` and `drink` got separate
        // home-page links — it was reachable only from the combined link, and
        // `food` and `drinks` are built from class selectors that already hold
        // everything it listed. `time_when` and `keyboard` were added.
        //
        // Then 14 -> 17: `social` was three categories behind one door
        // (`social`/`feeling`/`question`). `questions` and `feelings` split out
        // so both are one tap from home, and `groups` collects the category
        // folders that came off the home page to pay for them.
        #expect(result.scene.pages.count == result.pages.count)
        // 17 -> 21: Animals, Clothes, Things and Vehicles, on Groups (session 8).
        // 21 -> 41: the I and Small words pages, and Actions, Describe and
        // Places split into folders (session 14, tools/board_spec/blasterai60.json).
        // 41 -> 54: Food (5), People (2), Play (5) and Body & health (into Body
        // and Health, so +1) split into folders, the same session.
        // 54 -> 66: the word pass's folders: Helpers & jobs, Sounds, Days, My
        // day, Clock, Seasons & months, Outside & nature, School & tech, and one
        // level deeper, Joining words and Which ones (Small words), Kitchen and
        // Bathroom (House things).
        // 66 -> 67: Phrases on Small words, an SLP's GLP starter phrases
        // (session 15, tools/board_spec/glp_phrases.json).
        // 67 -> 68: `keyboard_abc`, the ABC keyboard (session 20,
        // `KeyboardLayout`).
        // 68 -> 69: `numbers`, the numbers and math page (session 20).
        // 69 -> 70: `calculator`, the calculator keyboard (session 20, E.5).
        // 70 -> 79: family folders, rows as families on Feelings (Happy, Angry,
        // Sad, Worried, Body) and Social (Hello & bye, Reactions, Manners,
        // Respond) (session 21, tools/board_spec/word_pass_2.json).
        #expect(result.scene.pages.count == 79)
        // The bundled scene is tagged as system-defined, which now also means
        // immutable — caregivers edit a clone instead.
        #expect(result.scene.systemSceneKey == "core_first")
        #expect(result.scene.isSystemOwned)
        // Bootstrap no longer creates the "All Tiles (Review)" scene; VocabManagerView
        // replaced it. Core-First should be the only scene bootstrap produces.
        let allScenes = try container.mainContext.fetch(FetchDescriptor<BlasterScene>())
        #expect(allScenes.count == 1)
    }

    /// `<home>` is never rewritten at scene-build time. A tile stores the literal
    /// token and the destination is resolved against the *active* scene's
    /// `homePageKey` at navigation time, so a board stays portable between scenes
    /// with differently-named home pages.
    ///
    /// This used to assert the property against the bundled Core-First scene,
    /// whose topic pages each carried a back-to-home tile. Those were removed
    /// when Home became cell 0 of every page — a pinned control makes an in-grid
    /// back tile redundant. The **mechanism** is still live for caregiver-authored
    /// boards, so the test now exercises it directly instead of relying on a
    /// bundled board that happened to use it.
    @Test func homeLinkTokenIsStoredLiterally() throws {
        let scene = BlasterScene(name: "Therapy", homePageKey: "start")
        scene.pages = [
            PageSpec(key: "start", tiles: [TileEntry(key: "eat")]),
            PageSpec(key: "food", tiles: [TileEntry(key: "home", link: "<home>")]),
        ]
        let backTile = scene.pages
            .first { $0.key == "food" }?
            .tiles.first { $0.key == "home" }
        #expect(backTile?.link == "<home>")
        #expect(backTile?.link != scene.homePageKey)   // not pre-resolved
    }

    /// The bundled scene no longer ships back-to-home tiles: Home is cell 0 of
    /// every page, so an in-grid duplicate is redundant and costs a slot.
    @Test func bundledSceneHasNoBackToHomeTiles() throws {
        let container = try makeTestContainer()
        let result = BootstrapLoader.loadDefaultVocabulary(context: container.mainContext)
        let homeLinks = result.scene.pages.flatMap { page in
            page.tiles.filter { $0.link == "<home>" }
        }
        #expect(homeLinks.isEmpty)
    }

    @Test func userSceneHasNoSystemKey() throws {
        // Only bundled scenes carry a systemSceneKey; hand-built ones don't.
        let scene = BlasterScene(name: "Therapy", homePageKey: "home")
        #expect(scene.systemSceneKey == "")
    }

    @Test func duplicateProducesPeerCopyWithProvenance() throws {
        let container = try makeTestContainer()
        let context = container.mainContext

        let source = BlasterScene(name: "Core-First",
                                   descriptionText: "built-in",
                                   homePageKey: "home",
                                   isDefault: true,
                                   isActive: true)
        source.systemSceneKey = "core_first"
        source.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "eat")])]
        context.insert(source)

        let copy = BlasterScene.duplicate(of: source, in: context, authorID: "test-author", authorName: "Tester")
        #expect(copy.name == "Core-First (1)")
        #expect(copy.descriptionText == "Copied from Core-First")
        #expect(copy.homePageKey == "home")
        // Duplicates are never the active or default scene, and they shed the
        // systemSceneKey so they're not protected by the force-refresh path.
        #expect(copy.isDefault == false)
        #expect(copy.isActive == false)
        #expect(copy.systemSceneKey == "")
        // Deep page copy: same content, independent storage.
        #expect(copy.pages.count == 1)
        #expect(copy.pages.first?.tiles.first?.key == "eat")
    }

    /// Copies are numbered under the source's root name, and a copy of a copy
    /// takes the next number rather than nesting: "(1)" copied, with "(2)"
    /// taken, is "(3)". Its lineage is the "Copied from" line, not the name.
    @Test func duplicateCollisionUsesSuffix() throws {
        let container = try makeTestContainer()
        let context = container.mainContext

        let source = BlasterScene(name: "Core-First", homePageKey: "home")
        context.insert(source)
        try context.save()

        let first = BlasterScene.duplicate(of: source, in: context, authorID: "test-author", authorName: "Tester")
        try context.save()
        #expect(first.name == "Core-First (1)")

        let second = BlasterScene.duplicate(of: source, in: context, authorID: "test-author", authorName: "Tester")
        try context.save()
        #expect(second.name == "Core-First (2)")

        let third = BlasterScene.duplicate(of: first, in: context, authorID: "test-author", authorName: "Tester")
        try context.save()
        #expect(third.name == "Core-First (3)")
        #expect(third.descriptionText == "Copied from Core-First (1)")

        // Gaps are not filled: with (2) deleted, the next copy is (4).
        context.delete(second)
        try context.save()
        let fourth = BlasterScene.duplicate(of: source, in: context, authorID: "test-author", authorName: "Tester")
        #expect(fourth.name == "Core-First (4)")
    }

    @Test func sceneActivationDeactivatesOthers() throws {
        let container = try makeTestContainer()
        let context = container.mainContext

        let scene1 = BlasterScene(name: "Default", isDefault: true, isActive: true)
        let scene2 = BlasterScene(name: "Therapy", isActive: false)
        // Both scenes need a page. Activation now validates before it mutates,
        // and a scene with no pages is refused outright — there is nothing to
        // show and no page to adopt as home. This test is about exclusivity, so
        // it gets the minimum that makes a scene showable.
        scene1.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "eat")])]
        scene2.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "eat")])]
        context.insert(scene1)
        context.insert(scene2)

        _ = try scene2.activate(context: context)

        #expect(!scene1.isActive)
        #expect(scene2.isActive)
    }

    @Test func deactivateRestoresDefault() throws {
        let container = try makeTestContainer()
        let context = container.mainContext

        let defaultScene = BlasterScene(name: "Default", isDefault: true, isActive: false)
        let therapyScene = BlasterScene(name: "Therapy", isActive: true)
        context.insert(defaultScene)
        context.insert(therapyScene)

        try therapyScene.deactivateAndRestoreDefault(context: context)

        #expect(!therapyScene.isActive)
        #expect(defaultScene.isActive)
    }

    @Test func sceneOwnsPages() throws {
        let container = try makeTestContainer()
        let context = container.mainContext

        let tile = TileModel(key: "eat", wordClass: "actions")
        let page = PageSpec(key: "therapy_page",
                            tiles: [TileEntry(key: "eat", link: "", isAudible: true)])

        let scene = BlasterScene(name: "Therapy Session", homePageKey: "therapy_page")
        scene.pages = [page]

        context.insert(tile)
        context.insert(scene)

        #expect(scene.pages.count == 1)
        #expect(scene.pages.first?.key == "therapy_page")
        #expect(scene.homePageKey == "therapy_page")
    }
}
}
