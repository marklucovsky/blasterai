// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileArtLookTests.swift
//  claudeBlastTests
//
//  Pictures per look: a Malawi board's (`ny-MW`, `en-MW`) `dress` shows its
//  own picture without becoming a new word, and no other board sees it.
//  docs/design-language-art.md.
//

import Testing
import SwiftData
import UIKit
import Foundation
@testable import claudeBlast

extension SerialTests {
@MainActor
@Suite(.serialized)
struct TileArtLookTests {

    /// A tiny PNG whose side tells the pictures apart (bundled art is 512).
    private func png(_ side: Int) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: side, height: side),
                                format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            .pngData { ctx in UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: side, height: side)) }
    }

    private func side(_ image: UIImage?) -> Int? { image.map { Int($0.size.width * $0.scale) } }

    /// The container has to outlive the body (see ArtAliasRenderingTests).
    private func withResolver(_ body: (TileImageResolver, ModelContext) throws -> Void) throws {
        let container = try ModelContainer(
            for: Schema(versionedSchema: BlasterSchemaV1.self),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let resolver = TileImageResolver()
        resolver.configure(modelContext: container.mainContext)
        try body(resolver, container.mainContext)
        withExtendedLifetime(container) {}
    }

    // MARK: - Locale → look

    @Test func theRegionIsTheLookAndTheLanguageIsTheRest() {
        #expect(BoardLanguage.look("ny-MW") == "MW")
        #expect(BoardLanguage.look("en-mw") == "MW")
        #expect(BoardLanguage.look("es-419") == "419")
        #expect(BoardLanguage.look("ny") == "MW", "a bare language takes its likely region")
        #expect(BoardLanguage.look("ja") == "JP")
        #expect(BoardLanguage.look("ny-001") == "", "the World: universal pictures")
        #expect(BoardLanguage.look("") == "", "the English default board stays universal")
        #expect(BoardLanguage.look("zh-Hant") == "TW", "a script is not a region; its likely one is")
        #expect(BoardLanguage.look("zh-Hant-HK") == "HK")
        #expect(BoardLanguage.normalizedLook("001") == "")
        #expect(BoardLanguage.clipLanguage("ny-MW") == "ny")
        #expect(BoardLanguage.clipLanguage("en-MW") == "")
        #expect(BoardLanguage.base("ny-MW") == "ny")
        #expect(!BoardLanguage.isEnglish("ny-MW"))
        #expect(BoardLanguage.isEnglish("en-MW"))
    }

    @Test func aMalawiChichewaBoardPlaysItsChichewaClips() throws {
        let ctx = TestStore.freshContext()
        TileAudioVariant.upsert(tileKey: "dress", languageRaw: "ny", voiceKey: "ny:mms-1",
                                audioData: Data("clip".utf8), context: ctx)
        let played = TileAudioVariant.clip(for: "dress", language: BoardLanguage.clipLanguage("ny-MW"),
                                           voice: "ny:mms-1", context: ctx)
        #expect(played == Data("clip".utf8))
    }

    // MARK: - Lookup

    @Test func anEnglishBoardInMalawiSeesTheMalawiPicture() throws {
        try withResolver { resolver, ctx in
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                                  imageData: png(7), context: ctx)
            resolver.activeSet = .classic
            resolver.setLook(BoardLanguage.look("en-MW"))
            #expect(side(resolver.image(for: "dress")) == 7)
            resolver.setLook(BoardLanguage.look("ny-001"))
            #expect(side(resolver.image(for: "dress")) == 512, "Chichewa for the World: universal")
            resolver.setLook(BoardLanguage.look("ny"))
            #expect(side(resolver.image(for: "dress")) == 7, "plain Chichewa is Malawi's")
        }
    }

    @Test func aMalawiPictureBeatsBundledArtOnlyOnAMalawiBoard() throws {
        try withResolver { resolver, ctx in
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                                  imageData: png(7), context: ctx)
            resolver.activeSet = .classic
            #expect(side(resolver.image(for: "dress")) == 512, "board with no look: the bundled dress")
            resolver.setLook("MW")
            #expect(side(resolver.image(for: "dress")) == 7)
            if case .ready(let image) = resolver.peekImage(for: "dress") {
                #expect(side(image) == 7)
            } else {
                Issue.record("peekImage did not return the MW picture")
            }
            resolver.setLook("")
            #expect(side(resolver.image(for: "dress")) == 512, "switching back drops the cached MW answer")
        }
    }

    @Test func oneClassicDrawingServesEveryClassicTone() throws {
        try withResolver { resolver, ctx in
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                                  imageData: png(7), context: ctx)
            resolver.activeSet = .classicMediumDark
            resolver.setLook("MW")
            #expect(side(resolver.image(for: "dress")) == 7)
            #expect(side(resolver.resolved("dress", in: .classicMedium)) == 7)
        }
    }

    @Test func anotherLooksPictureNeverShows() throws {
        try withResolver { resolver, ctx in
            // A word with no bundled art, drawn only for Malawi.
            TileArtVariant.upsert(tileKey: "zebu", imageSet: .classic, look: "MW",
                                  imageData: png(7), context: ctx)
            resolver.activeSet = .playful3D
            #expect(resolver.image(for: "zebu") == nil)
            #expect(!resolver.hasResolvedArt(for: "zebu"))
            resolver.setLook("JP")
            #expect(resolver.image(for: "zebu") == nil)

            // Given a universal picture too, a board with no look gets that
            // one, and the Malawi board its own (via the cross-set fallback).
            TileArtVariant.upsert(tileKey: "zebu", imageSet: .classic, imageData: png(9), context: ctx)
            resolver.setLook("")
            resolver.invalidateVariants(for: "zebu")
            #expect(side(resolver.image(for: "zebu")) == 9)
            resolver.setLook("MW")
            #expect(side(resolver.image(for: "zebu")) == 7)
        }
    }

    // MARK: - Storage

    @Test func theLayersAreSeparateRowsAndDedupKeepsBoth() throws {
        try withResolver { _, ctx in
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, imageData: png(9), context: ctx)
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                                  imageData: png(7), context: ctx)
            TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                                  imageData: png(8), context: ctx)
            try ctx.save()
            #expect(try ctx.fetchCount(FetchDescriptor<TileArtVariant>()) == 2)
            #expect(TileArtVariant.held(tileKey: "dress", imageSetRaw: "classic", look: "MW",
                                        context: ctx)?.imageData == png(8))
            _ = CloudKitDedupReconciler.reconcile(context: ctx)
            #expect(try ctx.fetchCount(FetchDescriptor<TileArtVariant>()) == 2)
        }
    }

    // MARK: - Transfer

    @Test func aBoardCarriesItsOwnLooksPictureForASystemWord() throws {
        let source = TestStore.freshContext()
        let dress = TileModel(key: "dress", wordClass: "clothing")
        dress.isSystem = true
        source.insert(dress)
        TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, imageData: png(9), context: source)
        TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "MW",
                              imageData: png(7), context: source)
        TileArtVariant.upsert(tileKey: "dress", imageSet: .classic, look: "JP",
                              imageData: png(5), context: source)
        let scene = BlasterScene(name: "Zovala", homePageKey: "home")
        scene.languageRaw = "ny-MW"
        scene.sceneID = "test.example/ny-clothes"
        scene.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "dress", link: "")])]
        source.insert(scene)

        let exported = SceneExporter.export(scene, defaultTileKeys: ["dress"],
                                            tileLookup: ["dress": dress], context: source)
        let carried = try #require(exported.tiles?.first { $0.key == "dress" },
                                   "a system word travels to carry its Malawi picture")
        #expect(carried.art?.map(\.look) == ["MW"], "only the board's look; universal is bundled")

        let target = TestStore.freshContext()
        target.insert(TileModel(key: "dress", wordClass: "clothing"))
        _ = try SceneImporter.importJSON(try SceneExporter.encode(exported), context: target)
        let held = try target.fetch(FetchDescriptor<TileArtVariant>()).filter { $0.tileKey == "dress" }
        #expect(held.map(\.lookRaw) == ["MW"])
        #expect(held.first?.imageData == png(7))
        #expect(held.first?.sourceID == "test.example/ny-clothes")
    }

    /// A board from before pictures came by look carries `ny-people` beside
    /// the device's `people`; the import sheet counts those to warn.
    @Test func aStaleFilesLanguageForksAreCounted() {
        let existing: Set<String> = ["people", "mom"]
        #expect(SceneImporter.languageForks(["ny-people", "ny-mom", "ndiwo"], language: "ny-MW",
                                            existing: existing) == 2)
        #expect(SceneImporter.languageForks(["ny-ndiwo"], language: "ny", existing: existing) == 0,
                "a ny- word with nothing under it is a real new word")
        #expect(SceneImporter.languageForks(["en-people"], language: "en-MW", existing: existing) == 0)
        #expect(SceneImporter.languageForks(["ny-people"], language: "", existing: existing) == 0)
    }

    @Test func aFileWithoutLooksImportsAsUniversal() throws {
        let old = """
        {"imageSet": "classic", "imageData": "\(png(9).base64EncodedString())"}
        """
        let art = try JSONDecoder().decode(ExportableTileArt.self, from: Data(old.utf8))
        #expect(art.look == nil)
        let encoded = String(decoding: try JSONEncoder().encode(art), as: UTF8.self)
        #expect(!encoded.contains("look"), "universal art writes no look field")

        let board = try JSONSerialization.data(withJSONObject: [
            "@type": BlasterSceneFormat.mediaType, "version": "1.0.0",
            "id": "test.example/old", "name": "Old", "description": "", "homePageKey": "home",
            "pages": [["key": "home", "tiles": [["key": "zebu", "isAudible": true, "link": ""]]]],
            "tiles": [["key": "zebu", "wordClass": "animal", "displayName": "zebu",
                       "art": [["imageSet": "classic", "imageData": png(9).base64EncodedString()]]]],
        ] as [String: Any])
        let target = TestStore.freshContext()
        _ = try SceneImporter.importJSON(board, context: target)
        let held = try target.fetch(FetchDescriptor<TileArtVariant>()).filter { $0.tileKey == "zebu" }
        #expect(held.map(\.lookRaw) == [""])
    }
}
}
