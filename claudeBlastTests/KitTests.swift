// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  KitTests.swift
//  claudeBlastTests
//
//  L3: language and look kits — install, update, uninstall, and labels.
//  docs/design-localization-packs.md.
//

import Testing
import SwiftData
import Foundation
@testable import claudeBlast

extension SerialTests {
@MainActor
@Suite(.serialized)
struct KitTests {

    private func b64(_ marker: UInt8) -> String {
        Data([0x00, 0x00, 0x00, 0x18, marker] + Array(repeating: marker, count: 32)).base64EncodedString()
    }

    /// A kit file as JSON, decoded the way the app reads one.
    private func kitFile(id: String = "ny-MW", kind: String = "language", version: String = "1",
                         language: String? = "ny-MW", look: String? = "MW", extends: String? = nil,
                         voice: String? = nil,
                         labels: [String: [String: String]]? = ["dress": ["label": "diresi", "says": "dilesi"],
                                                                "eat": ["label": "kudya"]],
                         pageTitles: [String: String]? = ["home": "Kunyumba"],
                         tiles: [[String: Any]] = [], boards: [[String: Any]] = []) throws -> ExportableKit {
        var kit: [String: Any] = ["id": id, "kind": kind, "version": version, "name": "Kit \(id)"]
        if let language { kit["language"] = language }
        if let look { kit["look"] = look }
        if let extends { kit["extends"] = extends }
        if let voice { kit["voice"] = voice }
        var file: [String: Any] = ["@type": BlasterKitFormat.mediaType, "version": "1.0.0", "kit": kit]
        if let labels { file["labels"] = labels }
        if let pageTitles { file["pageTitles"] = pageTitles }
        if !tiles.isEmpty { file["tiles"] = tiles }
        if !boards.isEmpty { file["boards"] = boards }
        return try JSONDecoder().decode(ExportableKit.self, from: JSONSerialization.data(withJSONObject: file))
    }

    private func artTile(_ key: String, look: String = "MW", marker: UInt8 = 1, set: String = "classic",
                         newWord: Bool = false, clip: Bool = false) -> [String: Any] {
        var tile: [String: Any] = ["key": key, "wordClass": "object", "displayName": key,
                                   "art": [["imageSet": set, "imageData": b64(marker), "look": look]]]
        if clip {
            tile["audio"] = [["language": "ny", "voiceKey": "ny:k", "audioData": b64(marker + 50)]]
        }
        _ = newWord
        return tile
    }

    private func kitBoard(_ keys: [String], key: String = "core_first") -> [String: Any] {
        ["@type": BlasterSceneFormat.mediaType, "version": "1.0.0", "name": "BlasterAI 60 — Chichewa",
         "description": "", "homePageKey": "home", "slug": key, "language": "ny-MW", "voice": "ny:k",
         "pages": [["key": "home", "tiles": keys.map { ["key": $0, "isAudible": true, "link": ""] }]]]
    }

    private func word(_ key: String, in context: ModelContext) {
        context.insert(TileModel(key: key, wordClass: "object"))
    }

    private func count<M: PersistentModel>(_ model: M.Type, _ context: ModelContext) -> Int {
        (try? context.fetchCount(FetchDescriptor<M>())) ?? -1
    }

    private func board(_ name: String, language: String, kits: [String], keys: [String],
                       in context: ModelContext) -> BlasterScene {
        let scene = BlasterScene(name: name)
        scene.sceneID = "test.example/\(name)"
        scene.languageRaw = language
        scene.kitIDs = kits
        scene.pages = [PageSpec(key: "home", tiles: keys.map { TileEntry(key: $0) })]
        context.insert(scene)
        return scene
    }

    // MARK: - Install

    @Test func installingAKitStampsWhatItBringsAndMakesItsBoardSystemOwned() throws {
        let context = TestStore.freshContainer().mainContext
        word("dress", in: context); word("eat", in: context)
        let file = try kitFile(tiles: [artTile("dress", clip: true), artTile("ny-nsima", look: "")],
                               boards: [kitBoard(["dress", "eat", "ny-nsima"])])
        let result = try KitInstaller.install(file, context: context)

        #expect(result.kit.kitID == "ny-MW" && result.kit.kind == .language)
        #expect(result.newWords == 1, "ny-nsima is new; dress and eat were here")
        let nsima = try #require(try context.fetch(FetchDescriptor<TileModel>()).first { $0.key == "ny-nsima" })
        #expect(nsima.sourceID == "kit:ny-MW")
        let art = try context.fetch(FetchDescriptor<TileArtVariant>())
        #expect(art.count == 2 && art.allSatisfy { $0.sourceID == "kit:ny-MW" })
        let clips = try context.fetch(FetchDescriptor<TileAudioVariant>())
        #expect(clips.map(\.voiceKey) == ["ny:k"] && clips[0].sourceID == "kit:ny-MW")

        let scene = try #require(result.boards.first)
        #expect(scene.systemSceneKey == "kit:ny-MW/core_first")
        #expect(scene.isSystemOwned && !scene.isFirstParty, "read-only, but the kit's, not BlasterAI's")
        #expect(scene.kitIDs == ["ny-MW"] && scene.owningKitID == "ny-MW")
        #expect(scene.languageRaw == "ny-MW" && scene.voiceKey == "ny:k")
        #expect(KitLabels.load(context: context).label(for: "dress", kitIDs: scene.kitIDs,
                                                        language: scene.languageRaw)?.says == "dilesi")
    }

    @Test func aKitWithoutAVoiceKeepsItsClipsUniversal() throws {
        let context = TestStore.freshContainer().mainContext
        word("eat", in: context)
        var tile = artTile("eat")
        tile["audio"] = [["language": "ny", "voiceKey": "", "audioData": b64(9)]]
        try KitInstaller.install(try kitFile(tiles: [tile]), context: context)
        let clip = try #require(try context.fetch(FetchDescriptor<TileAudioVariant>()).first)
        #expect(clip.voiceKey == "", "a kit is the deliberate route to universal clips")
    }

    @Test func anOlderVersionIsRefusedAndTheSameOneRepairs() throws {
        let context = TestStore.freshContainer().mainContext
        try KitInstaller.install(try kitFile(version: "2026.12.10"), context: context)
        #expect(KitInstaller.standing(try kitFile(version: "2026.12.9"), context: context)
                == .older(installed: "2026.12.10"))
        #expect(throws: KitImportError.olderThanInstalled(installed: "2026.12.10", incoming: "2026.12.9")) {
            try KitInstaller.install(try kitFile(version: "2026.12.9"), context: context)
        }
        #expect(KitInstaller.standing(try kitFile(version: "2026.12.10"), context: context) == .same)
        #expect(KitInstaller.standing(try kitFile(version: "2027.1"), context: context) == .update(from: "2026.12.10"))
        try KitInstaller.install(try kitFile(version: "2026.12.10"), context: context)
        #expect(count(Kit.self, context) == 1)
    }

    @Test func kitFlavorsAreValidated() throws {
        #expect(throws: KitImportError.lookKitCarries(["labels"])) {
            try KitInstaller.validate(try kitFile(id: "ja-modern", kind: "look", language: nil, look: "JP-modern",
                                                  pageTitles: nil))
        }
        #expect(throws: KitImportError.languageKitNeedsLabels) {
            try KitInstaller.validate(try kitFile(labels: [:]))
        }
        #expect(throws: KitImportError.languageKitNeedsLanguage) {
            try KitInstaller.validate(try kitFile(language: nil))
        }
        #expect(throws: KitImportError.unknownKind("voice")) {
            try KitInstaller.validate(try kitFile(kind: "voice"))
        }
    }

    @Test func aLookKitBringsPicturesThatFallBackToItsLanguageKitsLook() throws {
        let context = TestStore.freshContainer().mainContext
        word("dress", in: context); word("kimono", in: context)
        try KitInstaller.install(try kitFile(id: "ja", language: "ja", look: "JP", labels: ["dress": ["label": "ドレス"]],
                                             pageTitles: nil,
                                             tiles: [artTile("dress", look: "JP", marker: 1),
                                                     artTile("kimono", look: "JP", marker: 2)]),
                                 context: context)
        let modern = try kitFile(id: "ja-modern", kind: "look", language: nil, look: "JP-modern", extends: "ja",
                                 labels: nil, pageTitles: nil,
                                 tiles: [artTile("dress", look: "JP-modern", marker: 3)])
        try KitInstaller.install(modern, context: context)

        let looks = Set(try context.fetch(FetchDescriptor<TileArtVariant>()).map { "\($0.tileKey)|\($0.lookRaw)" })
        #expect(looks == ["dress|JP", "kimono|JP", "dress|JP-modern"])
        // A JP-modern board looks for JP-modern, then JP, then universal.
        #expect(BoardLanguage.lookChain("JP-modern") == ["JP-modern", "JP"])
        // Uninstalling ja warns that ja-modern builds on it.
        #expect(KitInstaller.dependents(of: "ja", context: context).kits.map(\.kitID) == ["ja-modern"])
    }

    // MARK: - Update and uninstall

    @Test func anUpdateTakesWhatTheNewVersionNoLongerBrings() throws {
        let context = TestStore.freshContainer().mainContext
        word("dress", in: context); word("eat", in: context)
        try KitInstaller.install(try kitFile(version: "1", tiles: [artTile("dress"), artTile("eat"),
                                                                    artTile("ny-thobwa", look: "")],
                                             boards: [kitBoard(["dress", "ny-thobwa"])]), context: context)
        // A picture made here for `eat` is the device's own.
        TileArtVariant.upsert(tileKey: "eat", imageSet: .playful3D, look: "MW",
                              imageData: Data([7, 7, 7]), source: "", context: context)

        let result = try KitInstaller.install(try kitFile(version: "2", tiles: [artTile("dress", marker: 4)],
                                                          boards: [kitBoard(["dress"])]), context: context)
        #expect(result.wasUpdate)
        let art = try context.fetch(FetchDescriptor<TileArtVariant>())
        #expect(Set(art.map(\.tileKey)) == ["dress", "eat"], "eat's kit picture and ny-thobwa's went")
        #expect(art.first { $0.tileKey == "eat" }?.sourceID == "", "the device's own picture stays")
        #expect(art.first { $0.tileKey == "dress" }?.imageData == Data(base64Encoded: b64(4)))
        #expect(!(try context.fetch(FetchDescriptor<TileModel>()).contains { $0.key == "ny-thobwa" }))
        #expect(KitInstaller.kitBoards("ny-MW", context: context).count == 1, "rewritten in place")
        #expect(try context.fetch(FetchDescriptor<Kit>()).first?.version == "2")
    }

    /// The kit's page is still drawn while it slides away after an uninstall:
    /// it reads the kit only while this says so.
    @Test func anUninstalledKitSaysItIsGone() throws {
        let context = TestStore.freshContainer().mainContext
        try KitInstaller.install(try kitFile(), context: context)
        let kit = try #require(Kit.find("ny-MW", context: context))
        #expect(kit.isInstalled)

        try KitInstaller.uninstall("ny-MW", context: context)
        #expect(!kit.isInstalled)
    }

    @Test func removingTheBoardInUseBringsBackBlasterAIs() throws {
        let context = TestStore.freshContainer().mainContext
        word("dress", in: context)
        let home = board("BlasterAI 60", language: "", kits: [], keys: ["dress"], in: context)
        home.isDefault = true
        let active = { try context.fetch(FetchDescriptor<BlasterScene>()).filter(\.isActive).map(\.name) }

        // Uninstalled while its board is in use.
        try KitInstaller.install(try kitFile(boards: [kitBoard(["dress"])]), context: context)
        try #require(KitInstaller.kitBoards("ny-MW", context: context).first).activate(context: context)
        #expect(try active() != ["BlasterAI 60"])
        try KitInstaller.uninstall("ny-MW", context: context)
        #expect(try active() == ["BlasterAI 60"])

        // Updated to a version without that board.
        try KitInstaller.install(try kitFile(boards: [kitBoard(["dress"])]), context: context)
        try #require(KitInstaller.kitBoards("ny-MW", context: context).first).activate(context: context)
        try KitInstaller.install(try kitFile(version: "2099.1.1"), context: context)
        #expect(try active() == ["BlasterAI 60"])
    }

    @Test func uninstallingWarnsOfDependentsAndKeepsWordsTheyPlace() throws {
        let context = TestStore.freshContainer().mainContext
        word("dress", in: context)
        try KitInstaller.install(try kitFile(tiles: [artTile("dress"), artTile("ny-nsima", look: "", marker: 2)],
                                             boards: [kitBoard(["dress", "ny-nsima"])]), context: context)
        let brandi = board("Brandi", language: "ny-MW", kits: ["ny-MW"], keys: ["ny-nsima"], in: context)
        try context.save()

        let dependents = KitInstaller.dependents(of: "ny-MW", context: context)
        #expect(dependents.boards.map(\.name) == ["Brandi"], "its own board is not a dependent")
        let plan = KitInstaller.uninstallPlan("ny-MW", context: context)
        #expect(plan.boards.count == 1)

        try KitInstaller.uninstall("ny-MW", context: context)
        #expect(count(Kit.self, context) == 0)
        #expect(KitInstaller.kitBoards("ny-MW", context: context).isEmpty)
        let words = Set(try context.fetch(FetchDescriptor<TileModel>()).map(\.key))
        #expect(words.contains("ny-nsima"), "Brandi's board still places it")
        let art = try context.fetch(FetchDescriptor<TileArtVariant>())
        #expect(art.map(\.tileKey) == ["ny-nsima"], "a word that stays keeps its picture; dress's MW one goes")
        #expect(brandi.kitIDs == ["ny-MW"], "the board still names the kit, so a reinstall restores it")
    }

    // MARK: - Labels

    @Test func aCellLabelBeatsTheKitLabelWhichBeatsTheWordsName() throws {
        let labels = KitLabels(tables: [.init(kitID: "ny-MW", language: "ny-MW",
                                              table: KitLabelTable(words: ["eat": KitWordLabel(label: "kudya")]))])
        let tiles = [TileEntry(key: "eat"), TileEntry(key: "eat", label: "idya"), TileEntry(key: "cat")]
        let stamped = labels.stamping(tiles, kitIDs: ["ny-MW"], language: "ny")
        #expect(stamped.map(\.shownLabel) == ["kudya", "idya", nil])
        #expect(stamped[0].shownSays == "kudya" && stamped[1].shownSays == nil)
        let tile = TileModel(key: "eat", value: "eat", wordClass: "actions")
        #expect(tile.name(label: stamped[0].shownLabel) == "kudya")
        #expect(TileSelection(from: tile, label: stamped[0].shownLabel, says: stamped[0].shownSays).value == "kudya")
    }

    @Test func labelsApplyOnlyInTheKitsLanguageAndTheFirstKitWins() throws {
        let labels = KitLabels(tables: [
            .init(kitID: "ny-MW", language: "ny-MW",
                  table: KitLabelTable(words: ["dress": KitWordLabel(label: "diresi")], pages: ["home": "Kunyumba"])),
            .init(kitID: "ny-school", language: "ny",
                  table: KitLabelTable(words: ["dress": KitWordLabel(label: "yunifolomu"),
                                               "book": KitWordLabel(label: "buku")])),
        ])
        // An English board with the Malawi look reads the kit's pictures, not its labels.
        #expect(labels.label(for: "dress", kitIDs: ["ny-MW"], language: "en-MW") == nil)
        #expect(labels.label(for: "dress", kitIDs: ["ny-MW"], language: "") == nil)
        #expect(labels.label(for: "dress", kitIDs: ["ny-MW", "ny-school"], language: "ny")?.label == "diresi")
        #expect(labels.label(for: "dress", kitIDs: ["ny-school", "ny-MW"], language: "ny")?.label == "yunifolomu")
        #expect(labels.label(for: "book", kitIDs: ["ny-MW", "ny-school"], language: "ny-MW")?.label == "buku")
        #expect(labels.label(for: "dress", kitIDs: [], language: "ny") == nil, "a board that lists no kit")
        #expect(labels.title(for: "home", kitIDs: ["ny-MW"], language: "ny") == "Kunyumba")
    }

    @Test func aMountedTopicIsLabelledByItsOwnBoardsKits() throws {
        // The host is English and lists no kit; the topic is Chichewa on the kit.
        let context = TestStore.freshContainer().mainContext
        try KitInstaller.install(try kitFile(), context: context)
        let host = board("Host", language: "", kits: [], keys: ["dress"], in: context)
        let topic = board("Women of Malawi", language: "ny-MW", kits: ["ny-MW"], keys: ["dress"], in: context)
        let labels = KitLabels.load(context: context)
        #expect(labels.stamping(host.pages[0].tiles, board: host)[0].shownLabel == nil)
        #expect(labels.stamping(topic.pages[0].tiles, board: topic)[0].shownLabel == "diresi")
    }

    @Test func aPageTitleComesFromTheKitUnlessThePageNamedItself() throws {
        let labels = KitLabels(tables: [.init(kitID: "ny-MW", language: "ny",
                                              table: KitLabelTable(pages: ["food": "Chakudya", "home": "Kunyumba"]))])
        let scene = BlasterScene(name: "b")
        scene.languageRaw = "ny"
        scene.kitIDs = ["ny-MW"]
        let pages = [PageSpec(key: "food", tiles: []), PageSpec(key: "home", displayName: "Pakhomo", tiles: [])]
        #expect(labels.titled(pages, board: scene).map(\.title) == ["Chakudya", "Pakhomo"])
    }

    @Test func anEnglishSpreadsheetWithALanguageLineLandsInTheKitsLanguage() throws {
        let context = TestStore.freshContainer().mainContext
        word("dress", in: context); word("eat", in: context)
        try KitInstaller.install(try kitFile(), context: context)
        try KitInstaller.install(try kitFile(id: "ny-ZM", language: "ny-ZM", look: "ZM"), context: context)
        let tabs = BoardWorkbook.tabs(for: [PageSpec(key: "home", tiles: [TileEntry(key: "dress"), TileEntry(key: "eat")])],
                                      homeKey: "home", cols: 10,
                                      details: BoardWorkbook.details(name: "Brandi", description: "", isTemplate: false,
                                                                     builtOn: nil, language: "ny-MW"))
        let lookup = Dictionary(try context.fetch(FetchDescriptor<TileModel>()).map { ($0.key, $0) },
                                uniquingKeysWith: { a, _ in a })
        let preview = BoardWorkbook.preview(tabs, cols: 10, scenePages: [], lookup: lookup, systemPages: [])
        let scene = BlasterScene(name: "Brandi", homePageKey: "home")
        context.insert(scene)
        BoardWorkbook.apply(preview, to: scene, cols: 10, replacing: [], systemPages: [], context: context)

        #expect(scene.languageRaw == "ny-MW")
        #expect(scene.kitIDs == ["ny-MW"], "the exact-region kit, not the first ny one")
        let home = try #require(scene.pages.first { $0.key == "home" })
        let shown = KitLabels.load(context: context).stamping(home.tiles, board: scene).compactMap(\.shownLabel)
        #expect(shown == ["diresi", "kudya"])
    }

    @Test func aBoardOnAKitSpeaksInTheKitsVoiceUnlessItNamesItsOwn() throws {
        let context = TestStore.freshContainer().mainContext
        let kit = Kit(kitID: "ny-MW", kind: .language, version: "1", name: "k", language: "ny-MW", voice: "ny:mms-1")
        let look = Kit(kitID: "mw-look", kind: .look, version: "1", name: "l", look: "MW")
        context.insert(kit); context.insert(look)
        let brandi = board("Brandi", language: "ny-MW", kits: ["mw-look", "ny-MW"], keys: ["dress"], in: context)
        #expect(brandi.speakingVoice(kits: [kit, look]) == "ny:mms-1")
        brandi.voiceKey = "ny:brandi"
        #expect(brandi.speakingVoice(kits: [kit, look]) == "ny:brandi", "a voice chosen in Board Setup wins")
        let english = board("Ours", language: "en-MW", kits: ["ny-MW"], keys: ["dress"], in: context)
        #expect(english.speakingVoice(kits: [kit]) == "", "an English board takes the kit's pictures, not its voice")
        #expect(board("Gone", language: "ny-MW", kits: ["ny-MW"], keys: [], in: context)
                    .speakingVoice(kits: []) == "", "a kit not installed gives nothing")

        // The manifest's voice reaches the installed kit, and a look kit may not name one.
        let installed = try KitInstaller.install(try kitFile(id: "ny-ZM", language: "ny-ZM", look: "ZM",
                                                             voice: "ny:zm-1"), context: context)
        #expect(installed.kit.voice == "ny:zm-1")
        #expect(throws: KitImportError.lookKitCarries(["sounds"])) {
            try KitInstaller.validate(try kitFile(id: "x", kind: "look", language: nil, look: "JP-modern",
                                                  voice: "ja:a", labels: nil, pageTitles: nil))
        }
    }

    // MARK: - Files, sync, system scene

    @Test func aKitFileRoundTrips() throws {
        let file = try kitFile(tiles: [artTile("dress", clip: true)], boards: [kitBoard(["dress"])])
        let again = try KitInstaller.decode(KitInstaller.encode(file))
        #expect(again.kit == file.kit)
        #expect(again.labels == file.labels && again.pageTitles == file.pageTitles)
        #expect(again.tiles?.first?.audio?.first?.voiceKey == "ny:k")
        #expect(again.boards?.first?.slug == "core_first")
    }

    @Test func aBoardFileCarriesItsKits() throws {
        let context = TestStore.freshContainer().mainContext
        word("dress", in: context)
        let scene = board("Brandi", language: "ny-MW", kits: ["ny-MW", "ny-school"], keys: ["dress"], in: context)
        let file = SceneExporter.export(scene, defaultTileKeys: ["dress"], tileLookup: [:])
        #expect(file.kits == ["ny-MW", "ny-school"])
        context.delete(scene)
        try context.save()
        let imported = try SceneImporter.importJSON(SceneExporter.encode(file), context: context)
        #expect(imported.scene.kitIDs == ["ny-MW", "ny-school"])
        let copy = BlasterScene.duplicate(of: imported.scene, in: context, authorID: "me", authorName: "")
        #expect(copy.kitIDs == ["ny-MW", "ny-school"], "a copy depends on the same kits")
    }

    @Test func twoDevicesInstallsCollapseToTheNewestKit() throws {
        let context = TestStore.freshContainer().mainContext
        context.insert(Kit(kitID: "ny-MW", kind: .language, version: "2026.12.9", name: "old"))
        context.insert(Kit(kitID: "ny-MW", kind: .language, version: "2026.12.10", name: "new"))
        try context.save()
        _ = CloudKitDedupReconciler.reconcile(context: context)
        let kits = try context.fetch(FetchDescriptor<Kit>())
        #expect(kits.map(\.name) == ["new"])
        #expect(Kit.isNewer("2026.12.10", than: "2026.12.9") && !Kit.isNewer("1", than: "1.0"))
    }

    @Test func aKitsBoardSurvivesTheSystemBoardUpdate() throws {
        let context = TestStore.freshContext()
        _ = BootstrapLoader.loadDefaultVocabulary(context: context)
        let result = try KitInstaller.install(try kitFile(boards: [kitBoard(["dress", "eat"])]), context: context)
        _ = BootstrapLoader.updateSystemScene(context: context)
        let kitBoard = try #require(result.boards.first)
        #expect(kitBoard.systemSceneKey == "kit:ny-MW/core_first")
        #expect(kitBoard.name == "BlasterAI 60 — Chichewa", "the bundled update leaves it alone")
        #expect(KitInstaller.kitBoards("ny-MW", context: context).count == 1)
    }
}
}
