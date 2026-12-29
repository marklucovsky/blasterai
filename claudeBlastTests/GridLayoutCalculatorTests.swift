// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  GridLayoutCalculatorTests.swift
//  claudeBlastTests
//

import Testing
import CoreGraphics
import Foundation
@testable import claudeBlast

extension SerialTests {
@Suite(.serialized)
struct GridLayoutCalculatorTests {

    /// iPad mini portrait, in points.
    private let miniPortrait = CGSize(width: 744, height: 1133)
    /// iPhone 16e portrait — the narrowest current phone.
    private let phonePortrait = CGSize(width: 393, height: 852)

    private func spec(_ screen: CGSize,
                      layout: BoardLayout = .standard,
                      scale: CGFloat = 1) -> GridLayoutSpec {
        GridLayoutCalculator.compute(screenSize: screen,
                                     geo: CGSize(width: screen.width,
                                                 height: screen.height - 200),
                                     layout: layout,
                                     textScale: scale)
    }

    // MARK: - The label band

    /// The label is a caption for a picture, so it tracks the picture's size.
    ///
    /// Compared with a tolerance because 100 * 0.14 is 14.000000000000002 in
    /// binary floating point, and a test that reads as arithmetic should not
    /// fail on the representation.
    @Test func labelTracksTileWidthWithinItsBand() {
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.001 }
        #expect(near(GridLayoutCalculator.labelFontSize(forTile: 40), 9))    // floor
        #expect(near(GridLayoutCalculator.labelFontSize(forTile: 100), 14))  // 0.14x
        #expect(near(GridLayoutCalculator.labelFontSize(forTile: 200), 16))  // ceiling
    }

    /// The whole point of the change: a caregiver who turned text up sees
    /// bigger labels on the board, not a board that ignores the setting.
    @Test func labelHonoursTextScale() {
        let normal = GridLayoutCalculator.labelFontSize(forTile: 85)
        let large  = GridLayoutCalculator.labelFontSize(forTile: 85, scale: 2)
        #expect(large > normal)
        #expect(large == normal * 2)
    }

    /// A scale below 1 is not a licence to shrink below the legible band —
    /// the band's floor exists for the child, who is not the one who changed
    /// the setting.
    @Test func textScaleNeverShrinksTheLabel() {
        let normal = GridLayoutCalculator.labelFontSize(forTile: 85)
        #expect(GridLayoutCalculator.labelFontSize(forTile: 85, scale: 0.5) == normal)
    }

    /// Past roughly half the picture's width a label has stopped captioning and
    /// started competing, so the ceiling is relative to the tile.
    @Test func labelCannotOvergrowItsTile() {
        let tiny = GridLayoutCalculator.labelFontSize(forTile: 64, scale: 5)
        #expect(tiny <= 64 * 0.42)
    }

    // MARK: - Flow-through to the grid

    /// Bigger labels mean taller cells, and taller cells mean fewer rows. This
    /// is the response the app owes a caregiver who turned text up: the board
    /// changes, rather than the label being quietly clipped.
    @Test func largerTextYieldsFewerRows() {
        let normal = spec(miniPortrait)
        let large  = spec(miniPortrait, scale: 2.5)
        #expect(large.labelFontSize > normal.labelFontSize)
        #expect(large.rows < normal.rows)
        #expect(large.perPage < normal.perPage)
    }

    /// Only the *rows* give way. Tile size is the one thing the caregiver
    /// dialled in deliberately, so text scale must not quietly override it.
    @Test func textScaleLeavesTileSizeAlone() {
        let normal = spec(miniPortrait)
        let large  = spec(miniPortrait, scale: 2.5)
        #expect(large.tileSize == normal.tileSize)
        #expect(large.cols == normal.cols)
    }

    /// A phone has the least height to give, so it is where this is most
    /// likely to collapse. It must still produce a usable board.
    @Test func phoneStillRendersRowsAtAccessibilitySizes() {
        let large = spec(phonePortrait, scale: 3)
        #expect(large.rows >= 1)
        #expect(large.cols >= 1)
        #expect(large.labelHeight == GridLayoutCalculator.labelHeight(forFont: large.labelFontSize))
    }

    /// Default behaviour is unchanged — the scale parameter defaults to 1, so
    /// every existing call site keeps the layout it had.
    @Test func defaultScaleMatchesExplicitOne() {
        let implicit = GridLayoutCalculator.compute(
            screenSize: miniPortrait,
            geo: CGSize(width: 744, height: 933))
        let explicit = spec(miniPortrait, scale: 1)
        #expect(implicit == explicit)
    }

    // MARK: - Column parity across the iPad sizes

    /// An 11" Pro and a 13" Pro, landscape, with the sentence tray taken off
    /// the top — the geometry the board actually gets.
    private func landscapeBoard(_ screen: CGSize,
                                layout: BoardLayout = .standard,
                                look: TileLook = .classic,
                                rail: RailPlacement = .none) -> GridLayoutSpec {
        GridLayoutCalculator.compute(
            screenSize: screen,
            geo: CGSize(width: max(screen.width, screen.height),
                        height: min(screen.width, screen.height) - 134),
            layout: layout,
            look: look,
            rail: rail)
    }

    /// An iPhone 17 board, portrait, as measured on the simulator.
    private func iPhone17Board(_ layout: BoardLayout = .standard,
                               look: TileLook = .classic) -> GridLayoutSpec {
        GridLayoutCalculator.compute(screenSize: CGSize(width: 402, height: 874),
                                     geo: CGSize(width: 402, height: 674),
                                     layout: layout,
                                     look: look)
    }

    private let iPad11 = CGSize(width: 834, height: 1210)
    private let iPad13 = CGSize(width: 1032, height: 1376)

    /// **The same board should reach the same way on both iPads.**
    ///
    /// Tile position is motor planning: a child learns where a word *is*. When
    /// the 13" laid out 14 columns against the 11"'s 12, every row after the
    /// first held different words on the two devices, and a home page whose
    /// links fill the top row exactly on one wrapped on the other.
    ///
    /// Rows are pinned too. The 13" could fit a sixth row, and used to show
    /// one — which moved every page break, so word 61 was on page 1 of one iPad
    /// and page 2 of the other. Its extra height is now spacing.
    @Test func bothIPadSizesAgreeOnColumnCount() {
        #expect(landscapeBoard(iPad11).cols == landscapeBoard(iPad13).cols)
        #expect(landscapeBoard(iPad11).rows == landscapeBoard(iPad13).rows)
    }

    /// The bigger screen's room goes into bigger tiles, not more of them.
    @Test func largeIPadGetsBiggerTilesNotMoreOfThem() {
        let eleven = landscapeBoard(iPad11, look: .square, rail: .side).tileSize
        let thirteen = landscapeBoard(iPad13, look: .square, rail: .side).tileSize
        #expect(thirteen > eleven)
        #expect(thirteen / eleven < 1.25)
    }

    /// **The mini reaches the same way too.**
    ///
    /// At a base of 88 the mini fit 13 columns at 79pt — 0.4pt inside the
    /// bottom of its acceptance band — and 13×5 out-counted 12×5, so every tile
    /// after the first row sat one place off from the other iPads.
    ///
    /// Rows are pinned as well, because they are what the fix could have cost:
    /// wider tiles are taller cells, and a mini that dropped to four rows would
    /// push the 59-tile home page onto a second screen. Five is what the
    /// simulator measured at 92.
    @Test func miniMatchesTheOtherIPadsColumnCount() {
        let mini = landscapeBoard(miniPortrait)
        #expect(mini.cols == landscapeBoard(iPad11).cols)
        #expect(mini.rows == BoardLayout.standard.grid(phone: false).rows)
    }

    /// The per-device base sizes still matter off the designed orientation,
    /// where the board sizes tiles rather than pinning a grid.
    ///
    /// Compared at *identical* geometry, so the only variable is the device
    /// class. A portrait canvas, because in landscape every iPad now pins the
    /// same 12 columns and the base no longer enters into it.
    @Test func miniKeepsItsOwnSmallerBase() {
        let geo = CGSize(width: 744, height: 1000)
        func tile(_ screen: CGSize) -> CGFloat {
            GridLayoutCalculator.compute(screenSize: screen, geo: geo).tileSize
        }
        #expect(tile(miniPortrait) < tile(iPad11))
        #expect(tile(iPad11) < tile(iPad13))
    }

    // MARK: - Board layouts

    /// The whole point: a layout is the same grid on every device of a kind.
    @Test func everyLayoutIsExactOnEveryDevice() {
        for layout in BoardLayout.allCases {
            let pad = layout.grid(phone: false), phone = layout.grid(phone: true)
            for board in [landscapeBoard(miniPortrait, layout: layout),
                          landscapeBoard(iPad11, layout: layout),
                          landscapeBoard(iPad13, layout: layout)] {
                #expect(board.cols == pad.cols && board.rows == pad.rows,
                        "\(layout): \(board.cols)×\(board.rows)")
            }
            for board in [spec(phonePortrait, layout: layout), iPhone17Board(layout)] {
                #expect(board.cols == phone.cols && board.rows == phone.rows,
                        "\(layout): \(board.cols)×\(board.rows)")
            }
        }
    }

    // MARK: - The square look

    /// The look changes how a tile is drawn, never where it is: a child who
    /// learned a board in one look finds every word in the same cell in the
    /// other.
    @Test func squareLookKeepsEveryGrid() {
        for layout in BoardLayout.allCases {
            let pad = layout.grid(phone: false), phone = layout.grid(phone: true)
            for screen in [miniPortrait, iPad11, iPad13] {
                let board = landscapeBoard(screen, layout: layout, look: .square)
                #expect(board.cols == pad.cols && board.rows == pad.rows,
                        "\(layout): \(board.cols)×\(board.rows)")
            }
            let board = iPhone17Board(layout, look: .square)
            #expect(board.cols == phone.cols && board.rows == phone.rows,
                    "\(layout): \(board.cols)×\(board.rows)")
        }
    }

    /// The word sits inside the square, so its band is the square's, and the
    /// tiles sit a hairline apart in both directions with no row boost.
    @Test func squareTilesCarryTheirWordAndSitTwoPointsApart() {
        let board = landscapeBoard(iPad13, look: .square)
        #expect(board.labelHeight == GridLayoutCalculator.squareLabelHeight(forFont: board.labelFontSize))
        #expect(board.verticalSpacing == TileLayout.gap)
    }

    /// A phrase too long for one line at the band's smallest scale gets two;
    /// a word, or a short phrase, keeps the one-line band. Sized at an iPad
    /// 11" landscape tile.
    @Test func onlyPhrasesTooLongForOneLineGetTwo() {
        let board = landscapeBoard(iPad11, look: .square)
        let overflows = { TileFace.labelOverflows($0, fontSize: board.labelFontSize, width: board.tileSize) }
        #expect(overflows("Wanna do something different?"))
        #expect(overflows("What's going to happen next?"))
        #expect(overflows("Let's do something else"))
        #expect(!overflows("hamburger"))
        #expect(!overflows("I love it"))
    }

    /// A translated board's two-word labels get two lines before one line
    /// shrinks them out of reading; a long phrase gets three; a single word
    /// never wraps on its own (Mark 2026-12-19, the Chichewa kit).
    @Test func translatedPhrasesGetTwoLinesAndLongOnesThree() {
        let board = landscapeBoard(iPad11, look: .square)
        let lines = { TileFace.labelLines($0, fontSize: board.labelFontSize, width: board.tileSize) }
        #expect(lines("mmene ndikumvera") == 2)
        #expect(lines("mawu ang'onoang'ono") >= 2)
        #expect(lines("zimenezo ndi zabwino kwambiri ndithu") == 3)
        #expect(lines("pamwamba") == 1)
        #expect(lines("ine") == 1)
    }

    /// Japanese has no spaces to break at: a long label wraps between
    /// characters instead of shrinking.
    @Test func japaneseLabelsWrapBetweenCharacters() {
        let board = landscapeBoard(iPad11, look: .square)
        let lines = { TileFace.labelLines($0, fontSize: board.labelFontSize, width: board.tileSize) }
        #expect(lines("みず") == 1)
        #expect(lines("ありがとうございます") == 2)
        #expect(TileFace.plateText("ありがとうございます", lines: 2, fontSize: 12) == "ありがとう\nございます")
        #expect(TileFace.plateText("mmene ndikumvera", lines: 2, fontSize: 12) == "mmene ndikumvera")
    }

    @Test func aLineNeverStartsWithASmallKanaOrLongVowel() {
        #expect(LabelBreaks.units("きょうしつ").units == ["きょ", "う", "し", "つ"])
        #expect(LabelBreaks.units("ハンバーガー").units == ["ハ", "ン", "バー", "ガー"])
        #expect(LabelBreaks.units("こんにちは・バイバイ").units.contains("は・"))
        #expect(LabelBreaks.units("（あか）").units == ["（あ", "か）"])
        #expect(LabelBreaks.units("go home") == .init(units: ["go", "home"], joiner: " "))
        #expect(LabelBreaks.units("hamburger").units == ["hamburger"])
        #expect(LabelBreaks.units("Tシャツ").units == ["Tシャツ"])
        for label in ["しょうぼうしゃ", "チョコレートケーキ", "こんにちは・バイバイ"] {
            for count in 2...3 {
                let starts = TileFace.plateText(label, lines: count, fontSize: 12)
                    .split(separator: "\n").dropFirst().compactMap(\.first)
                #expect(starts.count == count - 1)
                #expect(starts.allSatisfy { !"ゃゅょョー・".contains($0) }, "\(label): \(starts)")
            }
        }
    }

    /// No label hangs under a square tile, so a height-bound board can only
    /// get bigger tiles from the change, never smaller ones.
    @Test func squareTilesAreNeverSmallerThanClassic() {
        for screen in [miniPortrait, iPad11, iPad13] {
            #expect(landscapeBoard(screen, look: .square).tileSize >= landscapeBoard(screen).tileSize)
        }
        #expect(iPhone17Board(look: .square).tileSize >= iPhone17Board().tileSize)
    }

    /// Mark's choice of grids, pinned so a retune is deliberate.
    @Test func theGridsAreTheChosenOnes() {
        #expect(BoardLayout.allCases.map { $0.gridsDescription } == [
            "iPad 10×6 · iPhone 4×6",
            "iPad 8×5 · iPhone 3×5",
            "iPad 6×4 · iPhone 2×5",
        ])
    }

    @Test func largerLayoutsMakeBiggerTiles() {
        for board in [{ (l: BoardLayout) in self.landscapeBoard(self.iPad11, layout: l, look: .square, rail: .side) },
                      { (l: BoardLayout) in self.iPhone17Board(l, look: .square) }] {
            let sizes = BoardLayout.allCases.map { board($0).tileSize }
            #expect(sizes == sizes.sorted() && Set(sizes).count == sizes.count, "\(sizes)")
        }
    }

    /// Off the designed orientation the board sizes tiles, and a larger layout
    /// still means larger tiles.
    @Test func otherOrientationStillScalesWithLayout() {
        let sizes = BoardLayout.allCases.map { spec(miniPortrait, layout: $0).tileSize }
        #expect(sizes == sizes.sorted() && Set(sizes).count == sizes.count, "\(sizes)")
    }

    /// The stepper this replaced: Auto and everything denser become Standard,
    /// Roomy and Roomier Large, Roomiest Largest.
    @Test func legacyDensityStepsMapOnce() {
        #expect((-3...0).map(BoardLayout.fromLegacyStep) == [.standard, .standard, .standard, .standard])
        #expect(BoardLayout.fromLegacyStep(1) == .large)
        #expect(BoardLayout.fromLegacyStep(2) == .large)
        #expect(BoardLayout.fromLegacyStep(3) == .largest)
    }

    @Test func aChosenLayoutWinsOverTheLegacyStep() {
        let suite = "GridLayoutCalculatorTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        #expect(BoardLayout.current(d) == .standard)
        d.set(3, forKey: AppSettingsKey.tileSizeStep)
        #expect(BoardLayout.current(d) == .largest)
        d.set(BoardLayout.large.rawValue, forKey: AppSettingsKey.boardLayout)
        #expect(BoardLayout.current(d) == .large)
    }

    // MARK: - The rail

    /// The caregiver rail stacks two controls in a slot (Levels over Topics,
    /// Search over Edit). Beside the grid, in the orientation the iPad is
    /// designed for, each half must still be a reasonable target: 44pt is
    /// Apple's minimum, on every iPad and every layout.
    @Test func sideRailHalvesClearTheTouchMinimum() {
        let slots = RailProfile.caregiver.slots.count
        for l in BoardLayout.allCases {
            for screen in [miniPortrait, iPad11, iPad13] {
                let board = landscapeBoard(screen, layout: l, look: .square, rail: .side)
                let slot = GridLayoutCalculator.sideRailSlot(board, slots: slots, cellHeight: board.tileSize)
                #expect((slot.height - board.verticalSpacing) / 2 >= 44,
                        "\(l) on \(Int(screen.height)): \(Int(slot.height))pt slot")
            }
        }
    }

    /// The rail is one more column: the grid keeps its columns and every tile,
    /// the rail's slot included, is the same size.
    @Test func theSideRailIsATileWide() {
        let board = landscapeBoard(iPad11, look: .square, rail: .side)
        #expect(board.cols == BoardLayout.standard.grid(phone: false).cols)
        #expect(board.railSlot == board.tileSize)
        #expect(board.tileSize < landscapeBoard(iPad11, look: .square).tileSize)
    }

    /// Turned to portrait the iPad keeps its grid, with the rail under it:
    /// a word stays in its cell whichever way the iPad is held.
    @Test func portraitIPadKeepsItsGridWithTheRailBelow() {
        let portrait = GridLayoutCalculator.compute(
            screenSize: iPad11, geo: CGSize(width: 834, height: 1000),
            look: .square, rail: .bottom(slots: 6))
        let pad = BoardLayout.standard.grid(phone: false)
        #expect(portrait.cols == pad.cols && portrait.rows == pad.rows)
        #expect(portrait.railSlot > 0)
    }

    /// A half-height control on the caregiver's bottom rail is a whole touch
    /// target: about 38pt in iPad portrait and 29pt on a phone, before the
    /// rail was given a floor.
    @Test func bottomRailHalvesClearTheTouchMinimum() {
        let cases: [(CGSize, CGSize)] = [
            (miniPortrait, CGSize(width: 744, height: 940)),
            (iPad11, CGSize(width: 834, height: 1020)),
            (phonePortrait, CGSize(width: 393, height: 640)),
        ]
        for (screen, geo) in cases {
            let s = GridLayoutCalculator.compute(screenSize: screen, geo: geo, look: .square,
                                                 rail: .bottom(slots: 6, pairs: true))
            let half = (s.railSlot - TileLayout.gap) / 2
            #expect(half >= GridLayoutCalculator.minTarget, "\(screen): half \(half)")
            #expect(s.railSlotWidth * 6 <= geo.width, "\(screen): rail overflows")
        }
    }

    /// The child's rail has no pairs, so it keeps square slots and gives the
    /// grid every point it can.
    @Test func childBottomRailStaysSquare() {
        let s = GridLayoutCalculator.compute(screenSize: phonePortrait,
                                             geo: CGSize(width: 393, height: 640),
                                             look: .square, rail: .bottom(slots: 6))
        #expect(s.railSlot == s.railSlotWidth)
        #expect(RailProfile.caregiver.hasPairs && !RailProfile.child.hasPairs)
    }

    /// The side rail's halves on the smallest iPad, in landscape.
    @Test func sideRailHalvesClearTheTouchMinimumOnTheMini() {
        let s = landscapeBoard(miniPortrait, look: .square, rail: .side)
        let slot = GridLayoutCalculator.sideRailSlot(s, slots: 6, cellHeight: s.tileSize)
        #expect((slot.height - s.verticalSpacing) / 2 >= GridLayoutCalculator.minTarget)
    }

    // MARK: - Degenerate geometry

    /// A zero-height proposal happens during transitions. It must not return a
    /// label size that contradicts the scale in force.
    @Test func degenerateGeometryStillScalesItsLabel() {
        let s = GridLayoutCalculator.compute(screenSize: miniPortrait,
                                             geo: .zero,
                                             textScale: 2)
        #expect(s.labelFontSize > GridLayoutCalculator.labelFontSize(forTile: 88))
        #expect(s.labelHeight == GridLayoutCalculator.labelHeight(forFont: s.labelFontSize))
    }
}
}
