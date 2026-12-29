// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  BoardPrintTests.swift
//  claudeBlastTests
//
//  Sheet layout and pagination for the printable board.
//

import Testing
import SwiftData
import Foundation
import CoreGraphics
import UIKit
@testable import claudeBlast

extension SerialTests {
@MainActor
@Suite(.serialized)
struct BoardPrintTests {

    private func page(_ key: String, _ count: Int) -> PageSpec {
        PageSpec(key: key, tiles: (0..<count).map { TileEntry(key: "\(key)_\($0)") })
    }

    // MARK: - The printed sheet is the same board

    /// A printed board that is not the app's grid is a second layout for the
    /// same vocabulary, and a child who has learned where `want` sits has
    /// learned a position rather than a word.
    @Test("The default sheet is landscape and ten columns")
    func defaultSheetMatchesTheScreen() {
        let options = BoardPrintOptions()
        #expect(options.orientation == .landscape)
        #expect(options.columns == BoardPrintOptions.screenColumns)
        #expect(options.resolvedColumns == 10)
        #expect(options.matchesScreenLayout)
    }

    /// "For anyone deviating from our standard landscape layout they get what
    /// they asked for" — including no system row, because a row of folders
    /// over columns that are not the board's would be superstition rather than
    /// alignment.
    @Test("Turning the paper or moving the density opts out")
    func deviatingFromTheStandardSheetOptsOut() {
        var turned = BoardPrintOptions()
        turned.orientation = .portrait
        #expect(!turned.matchesScreenLayout)

        var denser = BoardPrintOptions()
        denser.columns = 9
        #expect(!denser.matchesScreenLayout)

        var sparser = BoardPrintOptions()
        sparser.columns = 6
        #expect(!sparser.matchesScreenLayout)
    }

    /// The printed board starts from the grid the scene was designed for, so
    /// paper and screen agree: its columns, and portrait for a phone grid.
    /// Undeclared is the iPad's 10 in landscape.
    @Test("A scene's designed grid seeds the sheet")
    func designedGridSeedsTheSheet() {
        #expect(BoardPrintOptions.forScene(nil) == BoardPrintOptions())

        let pad = BoardPrintOptions.forScene(DesignedLayout(rawValue: "ipad-8x5"))
        #expect(pad.orientation == .landscape)
        #expect(pad.resolvedColumns == 8)
        #expect(pad.matchesScreenLayout)

        let phone = BoardPrintOptions.forScene(DesignedLayout(rawValue: "phone-3x5"))
        #expect(phone.orientation == .portrait)
        #expect(phone.resolvedColumns == 3)
        #expect(phone.matchesScreenLayout)
    }

    /// Paper breaks pages where the screen does.
    ///
    /// The sheet used to hold as many rows as the paper allowed, so a 9×4 board
    /// printed 45 to a sheet against the screen's 36 and every page break after
    /// the first fell on a different word. On the board's own grid the sheet is
    /// exactly one board page: the system row, then `cols × (rows − 1)` words.
    @Test("A sheet on the board's grid is exactly one board page", arguments: [
        "ipad-10x6", "ipad-8x5", "ipad-6x4", "phone-4x6", "phone-3x5",
    ])
    func sheetIsOneBoardPage(_ raw: String) {
        let designed = DesignedLayout(rawValue: raw)!
        var options = BoardPrintOptions.forScene(designed)
        options.matchPageBreaks = true
        let layout = SheetLayout.compute(paper: options.paper, orientation: options.orientation,
                                         columns: options.resolvedColumns,
                                         pinnedRows: options.pinnedRows)
        #expect(layout.columns == designed.grid.cols && layout.rows == designed.grid.rows)

        let page = PageSpec(key: "big", tiles: (0..<100).map { TileEntry(key: "w\($0)") })
        let chrome = Array(BoardChrome.row(inSystemScene: false).prefix(designed.grid.cols))
        let sheets = BoardPagination.paginate([page], perSheet: layout.perSheet, chrome: chrome)
        let wordsPerBoardPage = designed.grid.cols * (designed.grid.rows - 1)
        #expect(sheets.first?.tiles.dropFirst(chrome.count).map(\.key)
                == (0..<wordsPerBoardPage).map { "w\($0)" })
        #expect(sheets.count == Int((100.0 / Double(wordsPerBoardPage)).rounded(.up)))
        // Every card still fits the sheet.
        let gridH = CGFloat(layout.rows) * layout.cellSize.height + CGFloat(layout.rows - 1) * SheetLayout.gutter
        #expect(gridH <= layout.contentSize.height + 0.5)
    }

    /// Off by default: the columns are the scene's, the rows are the paper's,
    /// so a long page prints the most words per sheet. The system row still
    /// opens each sheet, because the columns — and so the first row — match.
    @Test("By default only columns follow the scene")
    func rowsFollowThePaperByDefault() {
        let options = BoardPrintOptions.forScene(DesignedLayout(rawValue: "ipad-6x4"))
        #expect(!options.matchPageBreaks)
        #expect(options.pinnedRows == nil)
        #expect(options.matchesScreenLayout)
        let layout = SheetLayout.compute(paper: options.paper, orientation: options.orientation,
                                         columns: options.resolvedColumns,
                                         pinnedRows: options.pinnedRows)
        #expect(layout.columns == 6)
        #expect(layout.rows > 4, "the paper holds more than the board's four rows")
    }

    /// Two columns on portrait paper would be 3.75-inch tiles, past what the
    /// 512 px art holds. The paper's limit wins, and since the sheet is then not
    /// the screen's grid, no system row is printed on it.
    @Test("A grid the paper cannot hold clamps and opts out")
    func aGridThePaperCannotHoldClamps() {
        let phone = BoardPrintOptions.forScene(DesignedLayout(rawValue: "phone-2x5"))
        #expect(phone.resolvedColumns > 2)
        #expect(!phone.matchesScreenLayout)
    }

    /// On screen the system row is row 1 of **every** board page, so the
    /// printed sheet opens with it too — otherwise every tile on paper sits a
    /// row higher than the same tile on the iPad.
    @Test("The system row opens every sheet")
    func systemRowOpensEverySheet() {
        let chrome = Array(BoardChrome.row(inSystemScene: false).prefix(4))
        let sheets = BoardPagination.paginate([page("describe", 40)], perSheet: 16, chrome: chrome)
        // 12 words per sheet under a 4-cell row, so 40 words need 4 sheets.
        #expect(sheets.count == 4)
        for sheet in sheets {
            #expect(Array(sheet.tiles.prefix(4).map(\.key)) == chrome.map(\.key),
                    "sheet \(sheet.sheetIndex) does not open with the system row")
            #expect(sheet.tiles.count <= 16)
        }
        // Nothing is lost to the row — every word still prints.
        let words = sheets.flatMap { $0.tiles.dropFirst(4) }
        #expect(words.count == 40)
    }

    /// A bar at the bottom of the board closes every sheet, on the last row
    /// even when the sheet's words run short.
    @Test("A bottom bar closes every sheet")
    func bottomBarClosesEverySheet() {
        let chrome = Array(BoardChrome.row(inSystemScene: false).prefix(4))
        let sheets = BoardPagination.paginate([page("describe", 40)], perSheet: 16, chrome: chrome,
                                              placement: .bottom)
        #expect(sheets.count == 4)
        for sheet in sheets {
            #expect(sheet.tiles.count == 16)
            #expect(Array(sheet.tiles.suffix(4).map(\.key)) == chrome.map(\.key))
        }
        #expect(sheets.flatMap { $0.tiles.dropLast(4) }.filter { !$0.isSpacer }.count == 40)
    }

    /// Off by default, so a sheet that is not the board's grid gets no row it
    /// did not ask for.
    @Test("Without the system row a sheet is unchanged")
    func reservationIsOptIn() {
        let sheets = BoardPagination.paginate([page("describe", 40)], perSheet: 16)
        #expect(sheets.count == 3)
        #expect(sheets[0].tiles.count == 16)
        #expect(sheets.allSatisfy { $0.tiles.allSatisfy { !$0.isEmptyCell } })
    }

    /// The case this exists for: the bundled home page is 50 tiles, and under
    /// the system row it lands on one sheet in the same columns the app draws —
    /// row 1 the folders, row 2 the pronouns, and so on.
    @Test("The bundled home page prints in the same columns it draws in")
    func bundledHomePagePrintsInScreenColumns() throws {
        let container = TestStore.freshContainer()
        let result = BootstrapLoader.loadDefaultVocabulary(context: container.mainContext)
        let home = try #require(result.pages.first { $0.key == "home" })

        let options = BoardPrintOptions()
        let layout = SheetLayout.compute(paper: options.paper,
                                         orientation: options.orientation,
                                         columns: options.resolvedColumns)
        let chrome = Array(BoardChrome.row(inSystemScene: true).prefix(options.resolvedColumns))
        let sheets = BoardPagination.paginate([home], perSheet: layout.perSheet, chrome: chrome)

        #expect(sheets.count == 1, "the home page should not spill onto a second sheet")
        let printed = try #require(sheets.first).tiles
        #expect(printed.first?.key == "people")
        // Row 1 is the system row, so the first word prints at index 10 —
        // exactly where it sits on the board.
        #expect(printed.count == home.tiles.count + 10)
        #expect(printed[10].key == home.tiles[0].key)
        #expect(printed[20].key == home.tiles[10].key, "column 1 of row 3 has moved")
    }

    // MARK: - Pagination

    /// The rule the whole renderer is built around.
    @Test("A board page never shares a sheet with another board page")
    func pagesNeverShareASheet() {
        // Two pages that would comfortably fit together on one sheet.
        let sheets = BoardPagination.paginate([page("home", 3), page("food", 3)], perSheet: 16)

        #expect(sheets.count == 2)
        #expect(sheets[0].pageKey == "home")
        #expect(sheets[1].pageKey == "food")
        for sheet in sheets {
            #expect(Set(sheet.tiles.map { $0.key.split(separator: "_").first! }).count == 1)
        }
    }

    @Test("A large board page runs onto as many sheets as it needs")
    func largePageSpansSheets() {
        let sheets = BoardPagination.paginate([page("describe", 104)], perSheet: 16)

        #expect(sheets.count == 7)                       // 104 / 16 → 6 full + 1
        #expect(sheets.map(\.tiles.count).reduce(0, +) == 104)
        #expect(sheets.last?.tiles.count == 8)
    }

    /// Numbered within the board page, so one sheet can be reprinted without
    /// renumbering the set.
    @Test("Continuation sheets are numbered within their board page")
    func continuationNumberingIsPerPage() {
        let sheets = BoardPagination.paginate([page("home", 3), page("describe", 40)], perSheet: 16)

        #expect(sheets[0].caption == "Home")             // single sheet → no counter
        #expect(sheets[1].caption == "Describe · 1 of 3")
        #expect(sheets[2].caption == "Describe · 2 of 3")
        #expect(sheets[3].caption == "Describe · 3 of 3")
    }

    @Test("Page keys are title-cased for print")
    func pageNamesAreReadable() {
        let sheets = BoardPagination.paginate([page("play_activities", 2)], perSheet: 16)
        #expect(sheets[0].caption == "Play Activities")
    }

    /// The printed set mirrors the board's structure; silently dropping a page
    /// the caregiver can see in the editor would make the two disagree.
    @Test("An empty board page still gets one sheet")
    func emptyPageStillPrints() {
        let sheets = BoardPagination.paginate([page("home", 2), page("empty", 0)], perSheet: 16)

        #expect(sheets.count == 2)
        #expect(sheets[1].pageKey == "empty")
        #expect(sheets[1].tiles.isEmpty)
        #expect(sheets[1].sheetCount == 1)
    }

    @Test("A page that exactly fills a sheet does not spill onto a second")
    func exactFitDoesNotAddASheet() {
        let sheets = BoardPagination.paginate([page("home", 16)], perSheet: 16)
        #expect(sheets.count == 1)
        #expect(sheets[0].sheetCount == 1)
    }

    // MARK: - Layout

    @Test("Three columns on portrait US Letter gives ~2.4-inch tiles")
    func letterAtThreeColumns() {
        let layout = SheetLayout.compute(paper: .usLetter, orientation: .portrait, columns: 3)

        #expect(abs(layout.tileInches - 2.4) < 0.15)
        #expect(layout.columns == 3)
        #expect(layout.effectiveDPI > 190)
    }

    @Test("Landscape turns the sheet")
    func landscapeSwapsDimensions() {
        let portrait = SheetLayout.compute(paper: .usLetter, orientation: .portrait, columns: 5)
        let landscape = SheetLayout.compute(paper: .usLetter, orientation: .landscape, columns: 5)

        #expect(portrait.paperSize == CGSize(width: 612, height: 792))
        #expect(landscape.paperSize == CGSize(width: 792, height: 612))
        // Same columns on a shorter sheet: wider cells, fewer rows.
        #expect(landscape.cellSize.width > portrait.cellSize.width)
        #expect(landscape.rows < portrait.rows)
    }

    /// A card may be shorter than it is wide, but never taller — past square it
    /// is mostly empty padding.
    @Test("Cards stay within the aspect band, and the picture fits inside")
    func cardAspectIsBounded() {
        for paper in PaperSize.all {
            for orientation in PrintOrientation.allCases {
                let options = BoardPrintOptions(paper: paper, orientation: orientation)
                for columns in options.minColumns...options.maxUsefulColumns {
                    let l = SheetLayout.compute(paper: paper, orientation: orientation,
                                                columns: columns)
                    let where_ = "\(paper.displayName) \(orientation.label) at \(columns)"
                    #expect(l.cellSize.height <= l.cellSize.width + 0.01, "\(where_) taller than wide")
                    #expect(l.imageSide > 0, "\(where_) no room for a picture")
                    #expect(l.imageSide <= l.cellSize.height - l.labelBand + 0.01, "\(where_) picture overflows card")
                }
            }
        }
    }

    /// The floor is derived from the printable width, not hardcoded — a constant
    /// 3 is right for portrait Letter by coincidence and wrong the moment the
    /// sheet turns. Landscape Letter is 10 inches wide, where 3 columns would
    /// give 3.3-inch tiles.
    @Test("The column floor moves with paper and orientation")
    func columnFloorIsDerived() {
        let portrait = BoardPrintOptions(paper: .usLetter, orientation: .portrait)
        let landscape = BoardPrintOptions(paper: .usLetter, orientation: .landscape)

        #expect(portrait.minColumns == 3)
        #expect(landscape.minColumns > portrait.minColumns)

        // The floor it rejects really would have been too big.
        let tooFew = SheetLayout.cellWidth(columns: portrait.minColumns - 1,
                                           paper: .usLetter, orientation: .portrait) / 72
        #expect(tooFew > BoardPrintOptions.maxTileInches)
    }

    /// Density answers to the content, not only the paper: a fourteen-word page
    /// printed at core-board density is fourteen stamps on a blank sheet.
    @Test("The default gives the largest tile that still fits the page on one sheet")
    func defaultFitsThePageOnOneSheet() {
        for paper in PaperSize.all {
            for orientation in PrintOrientation.allCases {
                let options = BoardPrintOptions(paper: paper, orientation: orientation)
                let where_ = "\(paper.displayName) \(orientation.label)"

                for count in [6, 14, 30, 63] {
                    let columns = options.defaultColumns(fittingLargestPage: count)
                    let layout = SheetLayout.compute(paper: paper, orientation: orientation,
                                                     columns: columns)
                    #expect(columns >= options.minColumns, "\(where_) at \(count)")
                    // Fits on one sheet — or, when the sheet physically cannot
                    // hold that many cells at a usable size, went as dense as it
                    // is allowed to. A4 is narrower than Letter, so 63 cells at
                    // 1" genuinely does not fit on it.
                    #expect(layout.perSheet >= count || columns == options.maxUsefulColumns,
                            "\(where_): \(count) tiles, chose \(columns) columns holding \(layout.perSheet)")

                    // And it is the *largest* such tile — one column fewer would
                    // not have fitted.
                    if columns > options.minColumns {
                        let looser = SheetLayout.compute(paper: paper, orientation: orientation,
                                                         columns: columns - 1)
                        #expect(looser.perSheet < count, "\(where_): \(columns) is denser than needed for \(count)")
                    }
                }
            }
        }
    }

    /// A commercial laminated core board runs nine cells across a landscape
    /// sheet, ~1.05" each. An earlier 1.5" floor put that out of reach — a core
    /// board is meant to be dense.
    @Test("Real core-board density is reachable")
    func coreBoardDensityIsReachable() {
        let options = BoardPrintOptions(paper: .usLetter, orientation: .landscape)
        #expect(options.maxUsefulColumns >= 9)

        let layout = SheetLayout.compute(paper: .usLetter, orientation: .landscape, columns: 9)
        #expect(abs(layout.tileInches - 1.11) < 0.15)
        // The reference board fits 63 cells on this sheet; so must we.
        #expect(layout.perSheet >= 63, "9x\(layout.rows) = \(layout.perSheet)")
        // Dense prints sharper, not softer.
        #expect(layout.effectiveDPI > 400)
    }

    @Test("A page too big for any one sheet falls back to the densest usable grid")
    func oversizePageUsesDensestGrid() {
        let options = BoardPrintOptions(paper: .usLetter, orientation: .portrait)
        #expect(options.defaultColumns(fittingLargestPage: 5000) == options.maxUsefulColumns)
    }

    @Test("Every automatic density keeps cells at a usable size")
    func automaticDensityStaysUsable() {
        for paper in PaperSize.all {
            for orientation in PrintOrientation.allCases {
                let options = BoardPrintOptions(paper: paper, orientation: orientation)
                for count in [6, 14, 30, 63, 200] {
                    let layout = SheetLayout.compute(
                        paper: paper, orientation: orientation,
                        columns: options.defaultColumns(fittingLargestPage: count))
                    let where_ = "\(paper.displayName) \(orientation.label) at \(count)"
                    #expect(layout.tileInches >= Double(BoardPrintOptions.minTileInches) - 0.01, "\(where_)")
                    #expect(layout.tileInches <= Double(BoardPrintOptions.maxTileInches), "\(where_)")
                }
            }
        }
    }

    /// Denser is sharper, so the guard is a floor on columns rather than a
    /// ceiling — the opposite of what a resolution limit usually implies.
    @Test("Every reachable density stays legible, on every sheet")
    func densityFloorKeepsArtSharp() {
        for paper in PaperSize.all {
            for orientation in PrintOrientation.allCases {
                let options = BoardPrintOptions(paper: paper, orientation: orientation)
                #expect(BoardPrintOptions(paper: paper, orientation: orientation, columns: 1)
                            .resolvedColumns == options.minColumns)
                #expect(BoardPrintOptions(paper: paper, orientation: orientation, columns: 99)
                            .resolvedColumns == BoardPrintOptions.maxColumns)

                for columns in options.minColumns...BoardPrintOptions.maxColumns {
                    let layout = SheetLayout.compute(paper: paper, orientation: orientation,
                                                     columns: columns)
                    let where_ = "\(paper.displayName) \(orientation.label) at \(columns)"
                    #expect(layout.tileInches <= Double(BoardPrintOptions.maxTileInches), "\(where_)")
                    #expect(layout.effectiveDPI >= 150, "\(where_)")
                }
            }
        }
    }

    @Test("Denser grids fit strictly more tiles per sheet")
    func densityIncreasesCapacity() {
        for orientation in PrintOrientation.allCases {
            let options = BoardPrintOptions(paper: .usLetter, orientation: orientation)
            var previous = 0
            for columns in options.minColumns...BoardPrintOptions.maxColumns {
                let layout = SheetLayout.compute(paper: .usLetter, orientation: orientation,
                                                 columns: columns)
                #expect(layout.perSheet > previous, "\(orientation.label) at \(columns) columns")
                previous = layout.perSheet
            }
        }
    }

    @Test("Every paper and orientation produces a usable grid")
    func everySheetLaysOut() {
        for paper in PaperSize.all {
            for orientation in PrintOrientation.allCases {
                let options = BoardPrintOptions(paper: paper, orientation: orientation)
                let layout = SheetLayout.compute(paper: paper, orientation: orientation,
                                                 columns: options.resolvedColumns)
                #expect(layout.rows >= 2, "\(paper.displayName) \(orientation.label)")
                #expect(layout.perSheet >= 10, "\(paper.displayName) \(orientation.label)")
            }
        }
    }

    // MARK: - Filters

    @Test("Filters apply before pagination, so sheet counts reflect what prints")
    func filtersChangeSheetCount() {
        TestStore.reset()
        let context = TestStore.container.mainContext

        var lookup: [String: TileModel] = [:]
        for index in 0..<20 {
            let tile = TileModel(key: "w\(index)",
                                 value: "w\(index)",
                                 wordClass: index < 5 ? "food" : "actions")
            tile.isSystem = true
            context.insert(tile)
            lookup[tile.key] = tile
        }
        let spec = PageSpec(key: "home", tiles: (0..<20).map { TileEntry(key: "w\($0)") })

        var filter = BoardPrintFilter()
        filter.wordClasses = ["food"]
        let filtered = BoardPagination.filtered([spec], filter: filter, tileLookup: lookup)

        #expect(filtered[0].tiles.count == 5)
        #expect(BoardPagination.paginate(filtered, perSheet: 9).count == 1)
        #expect(BoardPagination.paginate([spec], perSheet: 9).count == 3)
    }

    @Test("Audible-only drops navigation tiles")
    func audibleOnlyDropsNavigation() {
        TestStore.reset()
        let context = TestStore.container.mainContext

        let word = TileModel(key: "eat", value: "eat", wordClass: "actions")
        let link = TileModel(key: "page_food", value: "Food", wordClass: PageLink.wordClass)
        context.insert(word); context.insert(link)

        let spec = PageSpec(key: "home", tiles: [
            TileEntry(key: "eat", link: "", isAudible: true),
            TileEntry(key: "page_food", link: "food", isAudible: false),
        ])

        var filter = BoardPrintFilter()
        filter.audibleOnly = true
        let filtered = BoardPagination.filtered([spec], filter: filter,
                                                tileLookup: ["eat": word, "page_food": link])

        #expect(filtered[0].tiles.map(\.key) == ["eat"])
    }

    // MARK: - Rendering

    /// The bundled board is the worst case: 493 words, pages defined by class
    /// expansion, fifteen sheets.
    ///
    /// It first rendered at **41 MB** — `UIImage.draw(in:)` inside a PDF context
    /// embeds a losslessly-compressed bitmap at the image's full 512², once per
    /// placement, however small the tile is on the page. Downsampling to the
    /// printed size and embedding JPEG took the same document to under 4 MB.
    ///
    /// The budget below is deliberately loose: it is guarding against a return to
    /// per-placement bitmaps, not policing a few kilobytes.
    @Test("The whole default board stays a sendable size")
    func defaultBoardPDFStaysSmall() async throws {
        TestStore.reset()
        let context = TestStore.container.mainContext
        _ = BootstrapLoader.loadDefaultVocabulary(context: context)
        try context.save()

        let scenes = try context.fetch(FetchDescriptor<BlasterScene>())
        let scene = try #require(scenes.first { $0.isDefault } ?? scenes.first)
        let tiles = try context.fetch(FetchDescriptor<TileModel>())
        let lookup = Dictionary(tiles.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })

        var options = BoardPrintOptions()
        options.columns = options.defaultColumns(
            fittingLargestPage: scene.pages.map(\.tiles.count).max() ?? 0)
        let layout = SheetLayout.compute(paper: options.paper, orientation: options.orientation,
                                         columns: options.resolvedColumns)
        let sheets = BoardPagination.paginate(scene.pages, perSheet: layout.perSheet).count

        let data = try await BoardPDFRenderer.render(pages: scene.pages, scene: scene,
                                           tileLookup: lookup, options: options,
                                           imageSet: .classic,
                                           resolver: TileImageResolver())

        let perSheet = data.count / max(1, sheets)
        #expect(perSheet < 800_000,
                "\(sheets) sheets, \(data.count / 1_048_576) MB — \(perSheet / 1024) KB per sheet")
        // Sanity: it did render the pictures, not just the frames.
        #expect(data.count > 200_000)
    }

    /// A placement key is not always an art key.
    ///
    /// A page-link tile aliases another asset through `bundleImage` — a page
    /// cover, `page_vehicles` → `packcover_vehicles`. The print renderer resolved
    /// art by placement key, found nothing, and printed the cover blank, while
    /// the app and the OBZ (both of which go through `bundleImage`) showed it.
    @Test("Art resolves through bundleImage, not the placement key")
    func aliasedArtIsResolved() async throws {
        TestStore.reset()
        let context = TestStore.container.mainContext

        // A page-link tile whose art lives under a different key entirely.
        let link = TileModel(key: "page_vehicles", value: "Vehicles",
                             wordClass: PageLink.wordClass)
        link.bundleImage = "packcover_vehicles"
        link.isSystem = true
        context.insert(link)

        let scene = BlasterScene(name: "Aliased", homePageKey: "home")
        scene.pages = [PageSpec(key: "home", tiles: [TileEntry(key: link.key, link: "vehicles")])]
        context.insert(scene)
        try context.save()

        let resolver = TileImageResolver()
        // The premise: the picture lives under the alias, not the placement key.
        #expect(resolver.image(for: link.key, in: .classic) == nil,
                "the placement key is not an asset name")
        #expect(resolver.image(for: link.bundleImage, in: .classic) != nil,
                "the alias is where the picture lives")

        // A sheet that resolved the cover is materially bigger than one that drew
        // an empty card, so the rendered size is the observable difference.
        let withArt = try await BoardPDFRenderer.render(
            pages: scene.pages, scene: scene, tileLookup: [link.key: link],
            options: BoardPrintOptions(), imageSet: .classic, resolver: resolver)

        var noLookup = scene.pages
        noLookup[0].tiles = [TileEntry(key: "nothing_here")]
        let blank = try await BoardPDFRenderer.render(
            pages: noLookup, scene: scene, tileLookup: [:],
            options: BoardPrintOptions(), imageSet: .classic, resolver: resolver)

        #expect(withArt.count > blank.count + 2_000, "the aliased cover did not draw")
    }

    @Test("Rendering produces a real PDF with one page per sheet")
    func renderProducesAPDFPerSheet() async throws {
        TestStore.reset()
        let context = TestStore.container.mainContext

        var lookup: [String: TileModel] = [:]
        for index in 0..<20 {
            let tile = TileModel(key: "w\(index)", value: "word \(index)", wordClass: "actions")
            context.insert(tile)
            lookup[tile.key] = tile
        }
        let scene = BlasterScene(name: "Print Me", homePageKey: "home")
        scene.pages = [
            PageSpec(key: "home", tiles: (0..<20).map { TileEntry(key: "w\($0)") }),
            PageSpec(key: "food", tiles: [TileEntry(key: "w0")]),
        ]
        context.insert(scene)
        try context.save()

        // The densest grid this sheet allows, so the 20-tile page is forced to
        // spill and the second page still starts fresh.
        var options = BoardPrintOptions()
        options.columns = BoardPrintOptions.maxColumns
        let layout = SheetLayout.compute(paper: options.paper,
                                         orientation: options.orientation,
                                         columns: options.resolvedColumns)
        let sheets = BoardPagination.paginate(scene.pages, perSheet: layout.perSheet)

        let data = try await BoardPDFRenderer.render(pages: scene.pages, scene: scene,
                                           tileLookup: lookup, options: options,
                                           imageSet: .classic,
                                           resolver: TileImageResolver())

        #expect(!data.isEmpty)
        let document = try #require(CGPDFDocument(CGDataProvider(data: data as CFData)!))
        #expect(document.numberOfPages == sheets.count)
        // Two board pages, so never fewer than two sheets however dense the grid.
        #expect(sheets.count >= 2)
        #expect(Set(sheets.map(\.pageKey)) == ["home", "food"])
    }

    // MARK: - Label fitting

    /// A translated phrase ("mmene ndikumvera") printed tiny on one line; two
    /// balanced lines read better. A single word, or a phrase that fits, stays put.
    @Test("A phrase that would shrink hard prints on two balanced lines")
    func longPhrasePrintsOnTwoLines() {
        let lines = BoardPDFRenderer.labelLines("mmene ndikumvera", requested: 12, available: 60)
        #expect(lines == ["mmene", "ndikumvera"])
        #expect(BoardPDFRenderer.labelLines("kusonyeza mmene ndikumvera", requested: 12, available: 80).count == 2)
        #expect(BoardPDFRenderer.labelLines("eat", requested: 12, available: 80) == ["eat"])
        #expect(BoardPDFRenderer.labelLines("zachilengedwe", requested: 12, available: 40) == ["zachilengedwe"])
        #expect(BoardPDFRenderer.labelLines("go home", requested: 12, available: 80) == ["go home"])
    }

    @Test("A long Japanese label prints on two lines, broken as on screen")
    func japaneseLabelPrintsOnTwoLines() {
        #expect(BoardPDFRenderer.labelLines("ありがとうございます", requested: 12, available: 80) == ["ありがとう", "ございます"])
        #expect(BoardPDFRenderer.labelLines("ハンバーガー", requested: 12, available: 50) == ["ハン", "バーガー"])
        #expect(BoardPDFRenderer.labelLines("みず", requested: 12, available: 80) == ["みず"])
    }

    @Test("A label that fits is drawn at the size asked for")
    func shortLabelKeepsItsSize() {
        #expect(BoardPDFRenderer.fittedLabelSize("eat", requested: 12, available: 80) == 12)
    }

    /// The case from the 9-across core board: "graham crac…" told the caregiver
    /// nothing. A whole word slightly smaller beats half a word at full size.
    ///
    /// The band is derived from the label's own measured width rather than
    /// hardcoded, so the test exercises the fit and not the floor whatever the
    /// system font's metrics do.
    @Test("A long label shrinks to fit rather than truncating")
    func longLabelShrinksToFit() {
        let label = "graham crackers"
        let requested: CGFloat = 12
        func width(at size: CGFloat) -> CGFloat {
            (label as NSString).size(
                withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: .semibold)]
            ).width
        }

        let available = width(at: requested) * 0.8
        let fitted = BoardPDFRenderer.fittedLabelSize(label,
                                                      requested: requested,
                                                      available: available)
        #expect(fitted < requested)
        #expect(fitted > requested * 0.6)
        // Within a rounding hair of the band: the fit is computed from a ratio,
        // not searched, so it lands on the boundary rather than under it.
        #expect(width(at: fitted) <= available + 0.5)
    }

    /// Below the floor the word is too small to read, so truncation becomes the
    /// better failure and `centered` (which truncates tail) takes over.
    @Test("Shrinking stops at the floor rather than vanishing")
    func shrinkingHoldsAFloor() {
        let requested: CGFloat = 12
        let fitted = BoardPDFRenderer.fittedLabelSize(String(repeating: "m", count: 200),
                                                      requested: requested,
                                                      available: 20)
        #expect(fitted == requested * 0.6)
    }

    @Test("An empty label does not divide by zero")
    func emptyLabelIsSafe() {
        #expect(BoardPDFRenderer.fittedLabelSize("", requested: 9, available: 40) == 9)
        #expect(BoardPDFRenderer.fittedLabelSize("eat", requested: 9, available: 0) == 9)
    }

    /// Mark 2026-10-29: the PDF follows the board, not the order pages were
    /// stored — Home, the row's folders left to right, each with its own
    /// folders under it and titled by path.
    @Test func printedPagesFollowTheBoard() {
        func folder(_ to: String) -> TileEntry { TileEntry(key: "f_\(to)", link: to, isAudible: false) }
        let pages = [
            PageSpec(key: "orphan", tiles: []),
            PageSpec(key: "time_seasons", displayName: "Seasons & months", tiles: []),
            PageSpec(key: "people", tiles: []),
            PageSpec(key: "time", tiles: [folder("time_seasons"), folder("home")]),
            PageSpec(key: "food", tiles: []),
            PageSpec(key: "home", tiles: [folder("food")]),
        ]
        let walked = BoardPagination.boardOrder(pages, homeKey: "home",
                                                roots: [folder("people"), folder("time")])
        #expect(walked.map(\.key) == ["home", "people", "time", "time_seasons", "food", "orphan"])
        #expect(walked[3].title == "Time › Seasons & months")
        #expect(walked[2].title == "Time")
    }

    /// A page's name in print is the label on the folder that opens it, and a
    /// folder shared by two pages belongs to the one with its key's prefix.
    @Test func printedPathsUseFolderLabelsAndOwners() {
        func folder(_ to: String) -> TileEntry { TileEntry(key: "f_\(to)", link: to, isAudible: false) }
        let pages = [
            PageSpec(key: "home", tiles: [TileEntry(key: "i", link: "i_page", isAudible: true),
                                          TileEntry(key: "play", link: "play_activities", isAudible: true)]),
            PageSpec(key: "i_page", tiles: [folder("play_toys")]),
            PageSpec(key: "play_activities", tiles: [folder("play_toys")]),
            PageSpec(key: "play_toys", tiles: []),
        ]
        let labels = ["f_play_toys": "Toys", "play": "Play", "i": "I"]
        let walked = BoardPagination.boardOrder(pages, homeKey: "home", roots: [],
                                                label: { labels[$0.key] })
        #expect(walked.map(\.title) == ["Home", "I", "Play", "Play › Toys"])
    }
}
}
