// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  ArtUpdateImportTests.swift
//  claudeBlastTests
//
//  A board (or pack) can update the pictures it brought, and only those.
//  Before `TileArtVariant.sourceID`, import was fill-if-absent: a redrawn
//  picture in an updated board never reached a device that had the old one.
//

import Testing
import SwiftData
import Foundation
@testable import claudeBlast

extension SerialTests {
@MainActor
@Suite(.serialized)
struct ArtUpdateImportTests {

    private let boardID = "test.example/farm"

    private func art(_ marker: UInt8) -> Data {
        Data([marker, 0xC0, 0xDE] + Array(repeating: marker, count: 48))
    }

    /// A one-word board whose `cow` carries Classic art `marker`.
    private func board(id: String? = nil, marker: UInt8) throws -> Data {
        var json: [String: Any] = [
            "@type": BlasterSceneFormat.mediaType,
            "version": "1.0.0",
            "name": "Farm",
            "description": "",
            "homePageKey": "home",
            "pages": [["key": "home", "tiles": [["key": "cow", "isAudible": true, "link": ""]]]],
            "tiles": [[
                "key": "cow", "wordClass": "animal", "displayName": "cow",
                "art": [["imageSet": ImageSetID.classic.rawValue,
                         "imageData": art(marker).base64EncodedString()]],
            ]],
        ]
        json["id"] = id ?? boardID
        return try JSONSerialization.data(withJSONObject: json)
    }

    private func classicCow(_ context: ModelContext) throws -> TileArtVariant {
        try #require(try context.fetch(FetchDescriptor<TileArtVariant>())
            .first { $0.tileKey == "cow" && $0.imageSetRaw == ImageSetID.classic.rawValue })
    }

    private func analysis(_ data: Data, _ context: ModelContext) throws -> SceneImporter.ImportAnalysis {
        SceneImporter.analyze(try SceneImporter.preview(data),
                              deviceTiles: try context.fetch(FetchDescriptor<TileModel>()),
                              variants: try context.fetch(FetchDescriptor<TileArtVariant>()))
    }

    @Test func boardUpdateReplacesItsOwnPicture() throws {
        let context = TestStore.freshContainer().mainContext
        _ = try SceneImporter.importJSON(try board(marker: 1), context: context)
        #expect(try classicCow(context).sourceID == boardID)

        let update = try board(marker: 2)
        #expect(try analysis(update, context).artChanges.isEmpty, "the board's own picture needs no consent")
        let result = try SceneImporter.importJSON(update, context: context)
        #expect(try classicCow(context).imageData == art(2))
        #expect(result.imageUpdatedKeys.contains("cow"))
    }

    @Test func pictureEditedHereIsKeptAndListed() throws {
        let context = TestStore.freshContainer().mainContext
        _ = try SceneImporter.importJSON(try board(marker: 1), context: context)
        // The caregiver regenerates the picture: no source, so it is theirs now.
        TileArtVariant.upsert(tileKey: "cow", imageSet: .classic, imageData: art(9), context: context)
        #expect(try classicCow(context).sourceID.isEmpty)

        let update = try board(marker: 2)
        #expect(try analysis(update, context).artChanges.map(\.key) == ["cow"])
        _ = try SceneImporter.importJSON(update, context: context)
        #expect(try classicCow(context).imageData == art(9))
    }

    @Test func legacyPictureNeedsConsent() throws {
        let context = TestStore.freshContainer().mainContext
        // Stored before sources were recorded.
        TileArtVariant.upsert(tileKey: "cow", imageSet: .classic, imageData: art(1), context: context)

        _ = try SceneImporter.importJSON(try board(marker: 2), context: context)
        #expect(try classicCow(context).imageData == art(1), "kept without consent")

        _ = try SceneImporter.importJSON(try board(marker: 2), context: context, replaceArt: true)
        let cow = try classicCow(context)
        #expect(cow.imageData == art(2))
        #expect(cow.sourceID == boardID, "now the board's, so its next update flows")
    }

    @Test func identicalLegacyPictureIsAdopted() throws {
        let context = TestStore.freshContainer().mainContext
        TileArtVariant.upsert(tileKey: "cow", imageSet: .classic, imageData: art(1), context: context)
        _ = try SceneImporter.importJSON(try board(marker: 1), context: context)
        #expect(try classicCow(context).sourceID == boardID)

        _ = try SceneImporter.importJSON(try board(marker: 2), context: context)
        #expect(try classicCow(context).imageData == art(2))
    }

    @Test func anotherBoardsPictureIsNotReplaced() throws {
        let context = TestStore.freshContainer().mainContext
        _ = try SceneImporter.importJSON(try board(id: "other.example/zoo", marker: 1), context: context)

        let farm = try board(marker: 2)
        #expect(try analysis(farm, context).artChanges.map(\.key) == ["cow"])
        _ = try SceneImporter.importJSON(farm, context: context)
        #expect(try classicCow(context).imageData == art(1))
    }

    @Test func keepMineLeavesPicturesAlone() throws {
        let context = TestStore.freshContainer().mainContext
        _ = try SceneImporter.importJSON(try board(marker: 1), context: context)
        // Edit the installed copy, so the update is a conflict.
        let scene = try #require(try context.fetch(FetchDescriptor<BlasterScene>())
            .first { $0.sceneID == boardID })
        scene.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "cow"), TileEntry(key: "cow")])]

        let update = try board(marker: 2)
        let pending = try SceneImporter.importJSON(update, context: context)
        #expect(pending.conflict != .none)
        #expect(try classicCow(context).imageData == art(1), "nothing replaced before the choice")

        _ = try SceneImporter.importJSON(update, context: context, resolution: .keepMine)
        #expect(try classicCow(context).imageData == art(1))

        _ = try SceneImporter.importJSON(update, context: context, resolution: .takeUpdate)
        #expect(try classicCow(context).imageData == art(2))
    }

    @Test func packUpdatesOnlyItsOwnPictures() throws {
        let context = TestStore.freshContainer().mainContext
        func pack(_ marker: UInt8) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "@type": BlasterPackFormat.mediaType, "version": "1.0.0",
                "id": "test.example/animals", "slug": "animals", "displayName": "Animals",
                "packVersion": "1",
                "words": [["key": "cow", "wordClass": "animal", "displayName": "cow",
                           "art": [["imageSet": ImageSetID.classic.rawValue,
                                    "imageData": art(marker).base64EncodedString()]]]],
            ] as [String: Any])
        }
        try PackImporter.importJSON(try pack(1), context: context)
        try PackImporter.importJSON(try pack(2), context: context)
        #expect(try classicCow(context).imageData == art(2))

        TileArtVariant.upsert(tileKey: "cow", imageSet: .classic, imageData: art(9), context: context)
        try PackImporter.importJSON(try pack(3), context: context)
        #expect(try classicCow(context).imageData == art(9))
    }
}
}
