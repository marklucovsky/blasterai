// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileArtCellLookTests.swift
//  claudeBlastTests
//
//  Looks per page and per cell: cell → page → board → universal, a mounted
//  topic's own look, a look smaller than a country, and choosing a picture by
//  look. docs/design-language-art.md (stage 8).
//

import Testing
import SwiftData
import UIKit
import Foundation
@testable import claudeBlast

extension SerialTests {
@MainActor
@Suite(.serialized)
struct TileArtCellLookTests {

    /// A tiny PNG whose side tells the pictures apart (bundled art is 512).
    private func png(_ side: Int) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: side, height: side),
                                format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            .pngData { ctx in UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: side, height: side)) }
    }

    private func side(_ image: UIImage?) -> Int? { image.map { Int($0.size.width * $0.scale) } }

    private func withResolver(_ body: (TileImageResolver, ModelContext) throws -> Void) throws {
        let container = try ModelContainer(
            for: Schema(versionedSchema: BlasterSchemaV1.self),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let resolver = TileImageResolver()
        resolver.configure(modelContext: container.mainContext)
        try body(resolver, container.mainContext)
        withExtendedLifetime(container) {}
    }

    // MARK: - Resolution

    @Test func aCellPinnedToUniversalShowsTheRedDressOnAMalawiBoard() throws {
        try withResolver { resolver, ctx in
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                                  imageData: png(7), context: ctx)
            resolver.activeSet = .classic
            resolver.setLook("MW")
            #expect(side(resolver.image(for: "dress")) == 7, "the neighbouring cell follows the board")
            #expect(side(resolver.image(for: "dress", look: "")) == 512, "the pinned cell: bundled art")
            if case .ready(let image) = resolver.peekImage(for: "dress", look: "") {
                #expect(side(image) == 512)
            } else if case .loading = resolver.peekImage(for: "dress", look: "") {
                // Bundled art not decoded yet is the universal path too.
            } else {
                Issue.record("a universal cell found no picture")
            }
            #expect(side(resolver.image(for: "dress")) == 7, "the two answers are cached apart")
        }
    }

    @Test func aMalawiPageOnAnAmericanBoardShowsMalawiPictures() throws {
        try withResolver { resolver, ctx in
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                                  imageData: png(7), context: ctx)
            resolver.activeSet = .classic
            resolver.setLook(BoardLanguage.look("en-US"))
            let malawi = BoardLanguage.stamping([TileEntry(key: "dress")], pageLook: "MW")
            let home = BoardLanguage.stamping([TileEntry(key: "dress")], pageLook: nil)
            #expect(malawi.first?.artLook == "MW")
            #expect(home.first?.artLook == nil, "an ordinary page keeps following the board")
            #expect(side(resolver.image(for: "dress", look: malawi.first?.artLook)) == 7)
            #expect(side(resolver.image(for: "dress", look: home.first?.artLook)) == 512)
        }
    }

    @Test func aCellOverridesItsPage() {
        let cells = BoardLanguage.stamping([TileEntry(key: "dress", artLook: ""),
                                            TileEntry(key: "mom"),
                                            TileEntry.spacer()], pageLook: "MW")
        #expect(cells.map(\.artLook) == ["", "MW", nil], "a spacer has no picture to stamp")
        #expect(BoardLanguage.effectiveLook(cell: "", page: "MW", board: "MW") == "")
        #expect(BoardLanguage.effectiveLook(cell: nil, page: "MW", board: "") == "MW")
        #expect(BoardLanguage.effectiveLook(cell: nil, page: nil, board: "MW") == "MW")
    }

    @Test func aMountedTopicBringsItsBoardsLook() {
        #expect(BoardLanguage.mountedLook("ny-MW") == "MW")
        #expect(BoardLanguage.mountedLook("ny") == "MW", "a plain Chichewa topic is Malawi's")
        #expect(BoardLanguage.mountedLook("ny-001") == "", "a World topic: universal pictures")
        #expect(BoardLanguage.mountedLook("en-US") == "US",
                "its own region — universal pictures wherever there are no US ones")
        #expect(BoardLanguage.mountedLook("") == nil, "no language set: follow the host")
    }

    @Test func aRegionalLookFallsBackToItsCountryThenUniversal() throws {
        #expect(BoardLanguage.lookChain("JP-HKD") == ["JP-HKD", "JP"])
        #expect(BoardLanguage.lookChain("MW") == ["MW"])
        #expect(BoardLanguage.lookChain("").isEmpty)
        try withResolver { resolver, ctx in
            resolver.activeSet = .classic
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "JP",
                                  imageData: png(5), context: ctx)
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                                  imageData: png(7), context: ctx)
            #expect(side(resolver.image(for: "dress", look: "JP-HKD")) == 5, "Hokkaido falls back to Japan")
            #expect(side(resolver.image(for: "dress", look: "JP-OKI")) == 5)
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "JP-HKD",
                                  imageData: png(6), context: ctx)
            resolver.invalidateVariants(for: "dress")
            #expect(side(resolver.image(for: "dress", look: "JP-HKD")) == 6)
            #expect(side(resolver.image(for: "dress", look: "JP-OKI")) == 5)
            #expect(side(resolver.image(for: "dress", look: "KE")) == 512, "never another look's")

            // A word with no bundled art: the cross-set fallback walks the chain too.
            TileArtVariant.upsert(tileKey: "zebu", imageSet: .playful3D, look: "JP",
                                  imageData: png(4), context: ctx)
            #expect(side(resolver.image(for: "zebu", look: "JP-HKD")) == 4)
            #expect(resolver.image(for: "zebu", look: "MW") == nil)
        }
    }

    @Test func invalidatingClearsALookThatIsNotTheBoards() throws {
        try withResolver { resolver, ctx in
            resolver.activeSet = .classic
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                                  imageData: png(7), context: ctx)
            #expect(side(resolver.image(for: "dress", look: "MW")) == 7)
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                                  imageData: png(8), context: ctx)
            resolver.invalidateVariants(for: "dress")
            #expect(resolver.look == "")
            #expect(side(resolver.image(for: "dress", look: "MW")) == 8)
        }
    }

    // MARK: - Storage and transfer

    @Test func cellAndPageLooksRoundTripAndOldBytesStayTheSame() throws {
        // Sorted keys: JSONEncoder promises no key order, so bytes compare only sorted.
        let sorted = JSONEncoder()
        sorted.outputFormatting = .sortedKeys
        let plain = try sorted.encode(TileEntry(key: "dress"))
        #expect(!String(decoding: plain, as: UTF8.self).contains("look"))
        let old = Data(#"{"key":"dress","link":"","isAudible":true,"isConcealed":false,"linkColorIsAuto":true}"#.utf8)
        let decoded = try JSONDecoder().decode(TileEntry.self, from: old)
        #expect(decoded.artLook == nil)
        #expect(try sorted.encode(decoded) == plain, "an old placement re-encodes byte for byte")

        let universal = try JSONDecoder().decode(
            TileEntry.self, from: try JSONEncoder().encode(TileEntry(key: "dress", artLook: "")))
        #expect(universal.artLook == "", "universal, chosen, is not inherit")

        let page = PageSpec(key: "malawi", tiles: [], artLook: "MW")
        let pageBytes = try JSONEncoder().encode(page)
        #expect(String(decoding: pageBytes, as: UTF8.self).contains(#""look":"MW""#))
        #expect(try JSONDecoder().decode(PageSpec.self, from: pageBytes).artLook == "MW")
        let plainPage = try JSONEncoder().encode(PageSpec(key: "home", tiles: []))
        #expect(!String(decoding: plainPage, as: UTF8.self).contains("look"))
    }

    @Test func aBoardFileCarriesPageAndCellLooksAndTheirPictures() throws {
        let source = TestStore.freshContext()
        let dress = TileModel(key: "dress", wordClass: "clothing")
        dress.isSystem = true
        let mom = TileModel(key: "mom", wordClass: "people")
        mom.isSystem = true
        source.insert(dress)
        source.insert(mom)
        TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                              imageData: png(7), context: source)
        TileArtVariant.upsert(tileKey: "mom", imageSet: .classic, look: "MW",
                              imageData: png(6), context: source)
        let scene = BlasterScene(name: "Our Class", homePageKey: "home")
        scene.languageRaw = "en-US"
        scene.sceneID = "test.example/us-class"
        scene.pages = [
            PageSpec(key: "home", tiles: [TileEntry(key: "mom", link: "")]),
            PageSpec(key: "malawi", tiles: [TileEntry(key: "dress", link: ""),
                                            TileEntry(key: "mom", link: "", artLook: "")],
                     artLook: "MW"),
        ]
        source.insert(scene)

        let exported = SceneExporter.export(scene, defaultTileKeys: ["dress", "mom"],
                                            tileLookup: ["dress": dress, "mom": mom], context: source)
        #expect(exported.pages.first { $0.key == "malawi" }?.look == "MW")
        #expect(exported.pages.first { $0.key == "home" }?.look == nil)
        #expect(exported.pages.first { $0.key == "malawi" }?.tiles.map(\.look) == [nil, ""])
        #expect(exported.tiles?.first { $0.key == "dress" }?.art?.map(\.look) == ["MW"],
                "the Malawi page's dress travels with its picture")
        #expect(exported.tiles?.first { $0.key == "mom" } == nil,
                "mom is drawn universal everywhere on this board: nothing to carry")

        let target = TestStore.freshContext()
        target.insert(TileModel(key: "dress", wordClass: "clothing"))
        target.insert(TileModel(key: "mom", wordClass: "people"))
        let imported = try SceneImporter.importJSON(try SceneExporter.encode(exported), context: target)
        let page = try #require(imported.scene.pages.first { $0.key == "malawi" })
        #expect(page.artLook == "MW")
        #expect(page.tiles.map(\.artLook) == [nil, ""])
        let held = try target.fetch(FetchDescriptor<TileArtVariant>())
        #expect(held.map(\.tileKey) == ["dress"])
        #expect(held.first?.lookRaw == "MW")
    }

    // MARK: - Choosing

    @Test func thePickerOffersTheWordsOwnUniversalPictureAndFiltersByLook() {
        let dress = TileModel(key: "dress", wordClass: "clothing")
        let mom = TileModel(key: "mom", wordClass: "people")
        let hat = TileModel(key: "hat", wordClass: "clothing")
        let looks: [String: Set<String>] = ["dress": ["MW"], "mom": ["MW", "JP"]]
        let all = WordChoice.lookChoices([dress, mom, hat], looksByKey: looks,
                                         ownKey: "dress", ownLook: "MW", filter: nil)
        #expect(all.map(\.id) == ["|dress", "|mom", "JP|mom", "MW|mom", "|hat"],
                "the red dress is offered; the cell's own Malawi dress is not")
        let malawi = WordChoice.lookChoices([dress, mom, hat], looksByKey: looks,
                                            ownKey: "dress", ownLook: "MW", filter: "MW")
        #expect(malawi.map(\.id) == ["MW|mom"])
        let universal = WordChoice.lookChoices([dress, mom, hat], looksByKey: looks,
                                               ownKey: "dress", ownLook: "MW", filter: "")
        #expect(universal.map(\.key) == ["dress", "mom", "hat"])
    }

    @Test func anInlinedTopicWordKeepsItsLook() {
        let home = [TileEntry(key: "hello", link: "")]
        let item = TileEntry(key: "page_malawi", link: "<scene:abc>:malawi", inline: TileEntry.inlineAll)
        let words = BoardLanguage.stamping([TileEntry(key: "dress", link: "")], pageLook: "MW")
        let composed = MeScene.compose(home, items: [item], rowKeys: [], words: { _ in words })
        #expect(composed.first { $0.key == "dress" }?.artLook == "MW")
    }

    // MARK: - Spreadsheet and OBZ

    @Test func aWorkbookCarriesTheBoardsLanguageAndAPagesPictures() throws {
        let ctx = TestStore.freshContext()
        for key in ["dress", "mom"] { ctx.insert(TileModel(key: key, wordClass: "object")) }
        let source = BlasterScene(name: "Our Class", homePageKey: "home")
        source.languageRaw = "en-US"
        source.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "mom")]),
                        PageSpec(key: "malawi", tiles: [TileEntry(key: "dress")], artLook: "MW"),
                        PageSpec(key: "plain", tiles: [TileEntry(key: "mom")], artLook: "")]
        let tabs = BoardWorkbook.tabs(for: source.pages, homeKey: "home", cols: 10,
                                      details: BoardWorkbook.details(name: source.name, description: "",
                                                                     isTemplate: false, builtOn: nil,
                                                                     language: source.languageRaw))
        #expect(tabs.first { $0.name == "malawi" }?.rows.first == ["Pictures:", "MW"])
        #expect(tabs.first { $0.name == "plain" }?.rows.first == ["Pictures:", "Universal"])
        #expect(tabs.first { $0.name == "home" }?.rows.contains(["Language:", "en-US"]) == true)

        let target = BlasterScene(name: "Imported")
        ctx.insert(target)
        try ctx.save()
        let lookup = Dictionary(try ctx.fetch(FetchDescriptor<TileModel>()).map { ($0.key, $0) },
                                uniquingKeysWith: { a, _ in a })
        let preview = BoardWorkbook.preview(tabs, cols: 10, scenePages: [], lookup: lookup, systemPages: [])
        // The fixture has no page-link words, so only covers complain.
        #expect(preview.problems.allSatisfy { $0.page == BoardWorkbook.coversTab })
        BoardWorkbook.apply(preview, to: target, cols: 10, replacing: [], systemPages: [], context: ctx)
        #expect(target.languageRaw == "en-US")
        #expect(target.page(withKey: "malawi")?.artLook == "MW")
        #expect(target.page(withKey: "plain")?.artLook == "")
        #expect(target.page(withKey: "home")?.artLook == nil)
        #expect(target.page(withKey: "malawi")?.tiles.map(\.key) == ["dress"])
    }

    @Test func aWorkbooksBadLanguageOrPicturesLineIsAProblem() {
        let tabs = [SpreadsheetTab(name: "home", rows: [["Language:", "not a tag!"], [], ["#board"], ["mom"]]),
                    SpreadsheetTab(name: "farm", rows: [["Pictures:", "purple stripes"], [], ["#board"], ["mom"]])]
        let preview = BoardWorkbook.preview(tabs, cols: 10, scenePages: [],
                                            lookup: ["mom": TileModel(key: "mom", wordClass: "people")],
                                            systemPages: [])
        #expect(preview.problems.contains { $0.text == "not a tag!" })
        #expect(preview.problems.contains { $0.page == "farm" && $0.text == "purple stripes" })
        #expect(BoardWorkbook.pictures("board") == .some(nil))
        #expect(BoardWorkbook.pictures("Universal") == .some(""))
        #expect(BoardWorkbook.pictures("jp-hkd") == .some("JP-HKD"))
        #expect(BoardLanguage.tag("NY-mw") == "ny-MW")
        #expect(BoardLanguage.tag("es-419") == "es-419")
        #expect(BoardLanguage.normalizedLook("M") == nil)
    }

    @Test func anOBZCarriesEachCellsPictureInItsLook() {
        let dress = TileModel(key: "dress", wordClass: "clothing")
        let scene = BlasterScene(name: "Zovala", homePageKey: "home")
        scene.languageRaw = "ny-MW"
        scene.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "dress", link: "")]),
                       PageSpec(key: "red", tiles: [TileEntry(key: "dress", link: "")], artLook: "")]
        let built = OBFExporter.boards(for: scene, tileLookup: ["dress": dress])
        #expect(Set(built.imageKeys) == ["dress", "dress@universal"])
        let red = built.boards.first { $0.ext_blasterai_page_key == "red" }
        #expect(red?.buttons.first { $0.ext_blasterai_tile_key == "dress" }?.image_id == "dress@universal")
        #expect(OBFExporter.picture(ofImageID: "dress@universal", boardLook: "MW") == ("dress", "") as (String, String))
        #expect(OBFExporter.picture(ofImageID: "dress", boardLook: "MW") == ("dress", "MW") as (String, String))
        #expect(OBFExporter.picture(ofImageID: "dress@JP-HKD", boardLook: "MW") == ("dress", "JP-HKD") as (String, String))
    }
}
}
