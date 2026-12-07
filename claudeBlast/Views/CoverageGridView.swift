// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  CoverageGridView.swift
//  claudeBlast
//

import SwiftUI
import SwiftData

/// The words behind one coverage row, laid out as tiles — reached ones bright,
/// untouched ones dimmed in place.
///
/// ## Why the untouched tiles keep their space
///
/// Hiding them, or listing only the unused ones, would answer "which words" and
/// lose "where". Left in position and dimmed, the shape of the neglect becomes
/// visible: an untouched bottom row or right-hand column is a *reaching*
/// problem, and a scatter of gaps is a vocabulary one. Those want opposite
/// responses — move the tiles, or change them — and no percentage distinguishes
/// them.
///
/// ## A page is drawn on the board's own grid
///
/// A page is laid out exactly as the board lays it out: the scene's designed
/// grid (10 × 6 on BlasterAI 60), the system row on top, spacers and concealed cells
/// holding their places, broken into screens where the board breaks it. It used
/// to reflow the words to fit, which kept their order but not their places —
/// and on a fixed grid a place is the thing a child learns. A dimmed corner
/// should be the corner.
///
/// A part of speech has no position on the board at all, so its words are
/// alphabetical and the layout reading simply does not apply — the grid is
/// then just a legible list.
struct CoverageGridView: View {
    let title: String
    /// In display order. For a page, its pressable cells in page order.
    let keys: [String]
    let usedKeys: Set<String>
    /// The page as the board draws it. Nil for a part of speech.
    var board: Board? = nil

    /// One page's cells and the grid they are drawn on.
    struct Board {
        /// Every cell in page order, spacers and concealed cells included.
        let entries: [TileEntry]
        let grid: (cols: Int, rows: Int)
        /// The system row over every screen; empty when the scene has none.
        var chrome: [TileEntry] = []
        /// Where the bar sits (`NavBarPlacement`).
        var placement: NavBarPlacement = .top
        /// Links pressed on this page — see `PageCoverage.linksTaken`.
        var linksTaken: Set<String> = []

        /// A system-row folder was pressed from this page: matched on its key
        /// or the page it opens, as the page's own folders are.
        func chromeUsed(_ entry: TileEntry) -> Bool {
            linksTaken.contains(entry.key) || linksTaken.contains(entry.link)
                || TileToken.systemPageKey(entry.link).map(linksTaken.contains) == true
        }
    }

    private var isPositional: Bool { board != nil }

    @Query(sort: \TileModel.key) private var allTiles: [TileModel]

    private var lookup: [String: TileModel] {
        Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @Environment(\.horizontalSizeClass) private var sizeClass

    /// The board's gap between tiles, for its look.
    private var gap: CGFloat { TileLook.current() == .square ? TileLayout.gap : 4 }

    /// The board's own width, so a word is about the size it is on the board.
    /// A phone cannot fit ten readable tiles, so there it is as many as fit.
    private var columns: [GridItem] {
        sizeClass == .compact
            ? [GridItem(.adaptive(minimum: 64, maximum: 96), spacing: gap)]
            : Array(repeating: GridItem(.flexible(), spacing: gap), count: PageTemplate.cols)
    }

    /// The header's measured height, so a screen of the board can be fitted
    /// into what is left under it.
    @State private var headerHeight: CGFloat = 60

    var body: some View {
        GeometryReader { geo in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }

                if let board {
                    boardScreens(board, fitting: CGSize(
                        width: geo.size.width - 32,
                        height: geo.size.height - 32 - 14 - headerHeight
                            - (screenCount(board) > 1 ? 22 : 0)))
                } else {
                    LazyVGrid(columns: columns, spacing: gap) {
                        ForEach(keys, id: \.self) { key in
                            cell(for: key)
                        }
                    }
                }

                if !footnote.isEmpty {
                    Text(footnote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            .padding(16)
        }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var header: some View {
        let used = keys.filter { usedKeys.contains($0) }.count
        // Split by function, not by length.
        //
        // Whatever governs *how to read* the grid has to arrive before it. On a
        // long page the note underneath is a scroll away, so a caregiver forms a
        // reading, reaches the caveat, and has to unform it — and the caveat
        // most worth having is precisely the one that says the arrangement means
        // less than it looks like it does.
        //
        // What stays below is the part you act on after looking, which is a
        // genuine footnote. See `footnote`.
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(used) of \(keys.count) used")
                    .font(.headline.monospacedDigit())
                Text(keys.isEmpty ? "" : "· \(Int((Double(used) / Double(keys.count) * 100).rounded()))%")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Text(readingNote)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// How to read the grid. Above it, always.
    private var readingNote: String {
        if let board {
            return "Dimmed tiles have never been pressed on this page, folders included. Drawn on the board's own \(board.grid.cols) × \(board.grid.rows) grid, under the navigation bar."
        }
        return "Dimmed words have never been pressed. Listed alphabetically — a part of speech can appear anywhere within a board."
    }

    // MARK: - Board layout

    /// The cells the board would draw: retired and unreviewed words, spacers
    /// and concealed cells all keep their place, empty. Same rule as the board.
    private func drawn(_ board: Board) -> [TileEntry] {
        TileEntry.holdingHiddenCells(board.entries) { lookup[$0]?.isHiddenFromChild == true }
    }

    /// Every screen gives one row to the navigation bar, top or bottom, as
    /// on the board.
    private func perScreen(_ board: Board) -> Int {
        max(1, board.grid.cols * board.grid.rows - (board.chrome.isEmpty ? 0 : board.grid.cols))
    }

    private func screenCount(_ board: Board) -> Int {
        max(1, (drawn(board).count + perScreen(board) - 1) / perScreen(board))
    }

    /// Each screen scaled to fit the view, as the board fits the device,
    /// rather than tiles at their full width and a screen to scroll through
    /// (Mark 2026-10-29). Only a page of several screens scrolls, a screen at
    /// a time.
    @ViewBuilder
    private func boardScreens(_ board: Board, fitting space: CGSize) -> some View {
        let screens = drawn(board).chunked(into: perScreen(board))
        let cols = CGFloat(board.grid.cols), rows = CGFloat(board.grid.rows)
        let tile = max(24, min((space.width - (cols - 1) * gap) / cols,
                               (space.height - (rows - 1) * gap) / rows))
        let gridColumns = Array(repeating: GridItem(.fixed(tile), spacing: gap),
                                count: board.grid.cols)
        ForEach(Array(screens.enumerated()), id: \.offset) { index, cells in
            VStack(alignment: .leading, spacing: 6) {
                if screens.count > 1 {
                    Text("Screen \(index + 1) of \(screens.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                let bar = Array(board.chrome.prefix(board.grid.cols))
                let barAtBottom = board.placement == .bottom && !bar.isEmpty
                // Under a bottom bar the screen is filled out, so the bar sits
                // on the last row rather than straight after the last word.
                let shown = barAtBottom
                    ? cells + Array(repeating: TileEntry.spacer(), count: max(0, perScreen(board) - cells.count))
                    : cells
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: gap) {
                    if !barAtBottom { barCells(bar, board: board) }
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, entry in
                        boardCell(entry)
                    }
                    if barAtBottom { barCells(bar, board: board) }
                }
            }
        }
    }

    /// The navigation bar's cells: shown pressed or not, never tappable.
    @ViewBuilder
    private func barCells(_ bar: [TileEntry], board: Board) -> some View {
        ForEach(Array(bar.enumerated()), id: \.offset) { _, entry in
            boardCell(entry, isUsed: board.chromeUsed(entry))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func boardCell(_ entry: TileEntry, isUsed: Bool? = nil) -> some View {
        if entry.isEmptyCell {
            Color.clear.aspectRatio(1, contentMode: .fit)
        } else {
            styledTile(entry, isUsed: isUsed ?? usedKeys.contains(entry.key))
        }
    }

    /// One tile drawn the way the board draws it. Shared by both layouts: a
    /// part of speech has no place on the board, but its words still have their
    /// colours, and the label reads far better in its band than as grey text.
    @ViewBuilder
    private func styledTile(_ entry: TileEntry, isUsed: Bool) -> some View {
        let tile = lookup[entry.key]
        let isLink = !entry.link.isEmpty
        // The board's own tile, because that is the picture a caregiver and an
        // SLP already carry of the board. The scrim lies over the whole tile,
        // colour included, so an unpressed cell still reads as *that* cell,
        // only quieter.
        TileFace(tile: tile, key: entry.key, link: entry.link, linkColor: entry.linkColor,
                 isAudible: entry.isAudible, labelFontSize: 9, labelOverride: entry.label)
            .environment(\.artLook, entry.artLook)
            .overlay {
                if !isUsed {
                    RoundedRectangle(cornerRadius: TileFace.radius(TileLook.current()))
                        .fill(Color(.systemBackground).opacity(0.62))
                }
            }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tile?.displayName ?? entry.key)\(isLink ? ", folder" : ""), \(isUsed ? "used" : "never used")")
    }

    private func cell(for key: String) -> some View {
        styledTile(TileEntry(key: key), isUsed: usedKeys.contains(key))
    }

    /// What to do about it, once you have looked. A real footnote.
    ///
    /// Rows and corners are real again: the grid is the board's, not a reflow.
    private var footnote: String {
        let unused = keys.count - keys.filter { usedKeys.contains($0) }.count
        guard unused > 0 else {
            return isPositional
                ? "Every tile here has been used at least once."
                : "Every word here has been used at least once."
        }
        guard isPositional else { return "" }
        return "A dimmed row, column or corner usually means that part of the page is hard to reach, rather than the wrong words. A dimmed folder is a page nobody opens from here."
    }
}
