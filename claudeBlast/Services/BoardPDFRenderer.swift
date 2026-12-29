// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  BoardPDFRenderer.swift
//  claudeBlast
//
//  A board, printed. Paper AAC is a parallel rendering of the same vocabulary,
//  not a fallback for when the tech isn't available — both practitioners we have
//  contact with deliver laminated paper alongside every electronic deployment.
//  See docs/localization-impact.md §8.
//

import Foundation
import SwiftUI
import UIKit

// MARK: - Naming

/// A page key is a lowercase identifier (`play_activities`); a person reading a
/// printed sheet needs "Play Activities". Several call sites already do this
/// inline — this is the version print and pack export share.
enum PageNaming {
    static func displayName(_ pageKey: String) -> String {
        TileToken.bareKey(pageKey).replacingOccurrences(of: "_", with: " ").capitalized
    }
}

// MARK: - Paper

/// Sizes in points (72/inch), stated portrait. Both are offered because a
/// meaningful share of users are outside the US, and A4 changes every number in
/// the layout.
struct PaperSize: Equatable, Identifiable, Hashable {
    let id: String
    let displayName: String
    /// Portrait dimensions. Callers use `size(in:)`; nothing assumes an orientation.
    let portraitSize: CGSize

    static let usLetter = PaperSize(id: "us_letter", displayName: "US Letter",
                                    portraitSize: CGSize(width: 612, height: 792))
    static let a4 = PaperSize(id: "a4", displayName: "A4",
                              portraitSize: CGSize(width: 595, height: 842))

    static let all: [PaperSize] = [.usLetter, .a4]

    func size(in orientation: PrintOrientation) -> CGSize {
        switch orientation {
        case .portrait: return portraitSize
        case .landscape: return CGSize(width: portraitSize.height, height: portraitSize.width)
        }
    }
}

/// Which way up the sheet prints.
///
/// **An explicit choice, never the device's orientation.** A PDF is a document,
/// not a screen: taking its shape from how the caregiver happened to be holding
/// the iPad would make the same board export differently on two runs, and would
/// surprise anyone who exported one-handed on a phone.
enum PrintOrientation: String, CaseIterable, Identifiable {
    case portrait
    case landscape

    var id: String { rawValue }

    var label: String {
        switch self {
        case .portrait: return "Portrait"
        case .landscape: return "Landscape"
        }
    }
}

// MARK: - Options

/// Which tiles print. Empty/false everywhere means "everything on the page".
struct BoardPrintFilter: Equatable {
    /// Only these word classes. Empty means all.
    var wordClasses: Set<String> = []
    /// Only tiles that speak when tapped — drops navigation chrome.
    var audibleOnly = false
    /// Only caregiver-authored words.
    var customOnly = false

    var isActive: Bool { !wordClasses.isEmpty || audibleOnly || customOnly }
}

struct BoardPrintOptions: Equatable {
    var paper: PaperSize = .usLetter
    /// **Landscape, to match the board.**
    ///
    /// The app's grid is landscape and ten columns wide, and a printed board
    /// that is neither is a second layout for the same vocabulary. A child who
    /// has learned where `want` sits has learned a position, not a word, and a
    /// portrait sheet moves every position on it.
    var orientation: PrintOrientation = .landscape
    /// The density knob. Rows are derived, never set: fixing columns and letting
    /// rows fall out of the paper height keeps tiles square on every paper size
    /// and orientation, without a second control that can contradict the first.
    ///
    /// Zero means "whatever suits this sheet" — see `defaultColumns`.
    ///
    /// **Defaults to the board's ten, not to zero**, because the printed board
    /// should be the same board the app draws. The content-aware default is
    /// still there and still good arithmetic — it just answers a different
    /// question (what fits this paper) from the one that matters most here (what
    /// the child already knows). A caregiver who moves the stepper gets exactly
    /// what they asked for, including the tile size that comes with it.
    var columns: Int = BoardPrintOptions.screenColumns
    /// Dashed guides around every cell, for scissors. The PECS case is this plus
    /// a low density — a setting, not a separate layout.
    var cutLines = false
    var filter = BoardPrintFilter()
    /// The tile the sheet draws: the board's own look, read when the sheet is set up.
    var look: TileLook = TileLook.current()

    /// A tile larger than this outruns the 512 px source art and visibly softens.
    static let maxTileInches: CGFloat = 3.0
    /// The smallest cell the automatic default will choose.
    ///
    /// Calibrated against a commercial laminated core board, which runs **nine
    /// cells across a landscape sheet** — about 1.05" each, 63 to a page. An
    /// earlier 1.5" floor here was guesswork and put that density out of reach
    /// entirely; a core board is meant to be dense, because its whole value is
    /// having the vocabulary in front of the child at once.
    ///
    /// Small is not the same as soft: at 1" a tile still prints near 500 DPI
    /// from 512 px art. Only *large* tiles outrun the source.
    static let minTileInches: CGFloat = 1.0
    static let maxColumns = 14

    /// The fewest columns that still keep a tile under `maxTileInches`.
    ///
    /// **Derived, not a constant.** Landscape US Letter is 10 inches wide, where
    /// three columns yields 3.3-inch tiles — past the very limit this floor
    /// exists to enforce. A hardcoded 3 is right for portrait Letter by
    /// coincidence and wrong the moment the sheet turns or the paper changes.
    var minColumns: Int {
        SheetLayout.fewestColumns(fitting: Self.maxTileInches,
                                  paper: paper, orientation: orientation)
    }

    /// The densest grid still above `minTileInches` — the core-board end of the
    /// range.
    var maxUsefulColumns: Int {
        let usable = (minColumns...Self.maxColumns).filter { columns in
            SheetLayout.cellWidth(columns: columns, paper: paper, orientation: orientation)
                >= Self.minTileInches * 72
        }
        return usable.last ?? minColumns
    }

    /// The default, given how many tiles the board's biggest page actually holds.
    ///
    /// **Density should answer to the content, not only the paper.** A page of
    /// fourteen words printed at core-board density is fourteen stamps in the
    /// corner of a mostly blank sheet; the same density is exactly right for a
    /// hundred-word `describe` page. So the default is the *largest* tile that
    /// still gets the biggest page onto one sheet, and only when nothing does
    /// does it fall back to the densest usable grid.
    ///
    /// Rows make this non-obvious: they change in steps, so a slightly smaller
    /// tile can buy a whole extra row.
    func defaultColumns(fittingLargestPage tileCount: Int) -> Int {
        let range = minColumns...max(minColumns, maxUsefulColumns)
        if tileCount > 0 {
            for columns in range {
                let layout = SheetLayout.compute(paper: paper, orientation: orientation,
                                                 columns: columns)
                if layout.perSheet >= tileCount { return columns }
            }
        }
        return range.upperBound
    }

    /// Paper-only fallback for callers with no content in hand.
    var defaultColumns: Int { maxUsefulColumns }

    /// The count actually used. Because the floor moves with paper and
    /// orientation, a density chosen in portrait is re-clamped rather than
    /// carried into landscape where it would print soft.
    var resolvedColumns: Int {
        let requested = columns > 0 ? columns : defaultColumns
        return min(max(requested, minColumns), Self.maxColumns)
    }

    /// The columns the app draws on every iPad at the Standard layout (10×6).
    /// See `BoardLayout`.
    static let screenColumns = BoardLayout.standard.grid(phone: false).cols

    /// The grid the board itself is drawn on, which the printed board should
    /// match: iPad 10×6 in landscape unless the scene declares otherwise. See
    /// `forScene`.
    var screenGridColumns: Int = BoardPrintOptions.screenColumns
    var screenGridRows: Int = BoardLayout.standard.grid(phone: false).rows
    var screenGridOrientation: PrintOrientation = .landscape

    /// Break sheets where the screen breaks pages: each sheet exactly one board
    /// page, rows and all.
    ///
    /// **Off by default.** Columns are what keep a word in its place across a
    /// row; rows only decide where a long page is cut. A home page fits one
    /// sheet either way. A 100-word `describe` page does not, and a therapist
    /// printing it usually wants the most words per sheet rather than the
    /// screen's cut points. Those who do want the cuts turn this on.
    var matchPageBreaks = false

    /// The sheet's rows: the screen grid's, when this sheet is that grid and
    /// `matchPageBreaks` is on, so the paper breaks pages where the screen does.
    /// Otherwise nil — rows then fall out of the paper height.
    var pinnedRows: Int? { matchesScreenLayout && matchPageBreaks ? screenGridRows : nil }

    /// True when this sheet is the same grid the app draws.
    ///
    /// Only then does each sheet open with the system row — see
    /// `BoardPagination.paginate`.
    /// Anyone who turns the paper or moves the density stepper has asked for a
    /// different layout and gets it, gap and all removed: reserving a cell for a
    /// button that is not where they put it would be superstition rather than
    /// alignment.
    var matchesScreenLayout: Bool {
        orientation == screenGridOrientation && resolvedColumns == screenGridColumns
    }

    /// Options that start from the grid a scene was designed for, so the paper
    /// board matches the screen one: its columns, and portrait for a phone grid.
    /// Undeclared, the iPad's 10×6 in landscape.
    ///
    /// The paper's tile-size limits still apply. A phone's 2×4 would print
    /// 3.75-inch tiles in portrait, past `maxTileInches`, so it clamps to the
    /// fewest columns the paper allows and no system row is printed.
    static func forScene(_ designed: DesignedLayout?) -> BoardPrintOptions {
        var options = BoardPrintOptions()
        guard let designed else { return options }
        options.orientation = designed.phone ? .portrait : .landscape
        options.columns = designed.grid.cols
        options.screenGridColumns = designed.grid.cols
        options.screenGridRows = designed.grid.rows
        options.screenGridOrientation = options.orientation
        return options
    }
}

// MARK: - Layout

/// The geometry of one sheet, derived from paper + density.
struct SheetLayout: Equatable {
    let columns: Int
    let rows: Int
    /// The whole card — label band and picture together. This is what a
    /// caregiver cuts out and laminates, so it is what "tile size" means.
    let cellSize: CGSize
    /// The square picture inside the card.
    let imageSide: CGFloat
    /// The label band across the top of the card.
    let labelBand: CGFloat
    let contentOrigin: CGPoint
    let contentSize: CGSize
    let paper: PaperSize
    let orientation: PrintOrientation

    /// The sheet's own dimensions, already turned.
    var paperSize: CGSize { paper.size(in: orientation) }

    var perSheet: Int { columns * rows }

    /// Printed width of one card, in inches — the laminating-pouch number.
    var tileInches: Double { Double(cellSize.width) / 72.0 }

    /// Effective resolution of the picture, given 512 px source art.
    ///
    /// Only *large* tiles are a resolution problem. A dense board prints
    /// sharper, not softer, which is why the density guard is a floor on columns
    /// rather than a ceiling.
    var effectiveDPI: Double {
        imageSide > 0 ? 512.0 / (Double(imageSide) / 72.0) : 0
    }

    static let margin: CGFloat = 36          // 0.5"
    static let headerHeight: CGFloat = 34
    static let footerHeight: CGFloat = 20
    static let gutter: CGFloat = 6

    /// Card padding and label band, both proportional so a 1" core-board cell and
    /// a 2.5" PECS card are the same object at different sizes.
    static func cardPadding(cellWidth: CGFloat) -> CGFloat { max(1.5, cellWidth * 0.045) }
    static func labelBand(cellWidth: CGFloat) -> CGFloat { max(7, cellWidth * 0.21) }

    /// How short a card may get relative to its width. Measured off a commercial
    /// core board, whose cells run about 1.11" x 0.89".
    static let minCardAspect: CGFloat = 0.78

    /// Width of one cell at `columns` columns, in points.
    static func cellWidth(columns: Int, paper: PaperSize, orientation: PrintOrientation) -> CGFloat {
        guard columns > 0 else { return 0 }
        let contentW = paper.size(in: orientation).width - margin * 2
        return (contentW - gutter * CGFloat(columns - 1)) / CGFloat(columns)
    }

    /// The fewest columns whose tile fits within `inches`.
    static func fewestColumns(fitting inches: CGFloat,
                              paper: PaperSize,
                              orientation: PrintOrientation) -> Int {
        let limit = inches * 72
        for columns in 1...BoardPrintOptions.maxColumns
        where cellWidth(columns: columns, paper: paper, orientation: orientation) <= limit {
            return columns
        }
        return BoardPrintOptions.maxColumns
    }

    /// - Parameter pinnedRows: lay the sheet out as exactly this many rows,
    ///   rather than as many as the paper holds. Used when the sheet is the
    ///   board's own grid: the board's page holds `columns × rows` cells, and a
    ///   sheet holding more or fewer breaks its pages at different words — every
    ///   break drifting further from the screen's. The tile shrinks if it must
    ///   so that every row fits, and the grid is centred across the sheet.
    static func compute(paper: PaperSize,
                        orientation: PrintOrientation = .portrait,
                        columns rawColumns: Int,
                        pinnedRows: Int? = nil) -> SheetLayout {
        let paperSize = paper.size(in: orientation)
        let floor = fewestColumns(fitting: BoardPrintOptions.maxTileInches,
                                  paper: paper, orientation: orientation)
        let columns = min(max(rawColumns, floor), BoardPrintOptions.maxColumns)

        var contentX = margin
        let contentY = margin + headerHeight
        let contentW = paperSize.width - margin * 2
        let contentH = paperSize.height - margin * 2 - headerHeight - footerHeight

        var cellW = (contentW - gutter * CGFloat(columns - 1)) / CGFloat(columns)
        if let pinnedRows, pinnedRows > 0 {
            // The tallest card each pinned row can have; a card may compress to
            // `minCardAspect` of its width, so the width follows if it must.
            let rowHeight = (contentH - gutter * CGFloat(pinnedRows - 1)) / CGFloat(pinnedRows)
            if rowHeight < cellW * Self.minCardAspect {
                cellW = rowHeight / Self.minCardAspect
                let gridW = cellW * CGFloat(columns) + gutter * CGFloat(columns - 1)
                contentX = margin + (contentW - gridW) / 2
            }
        }
        let padding = cardPadding(cellWidth: cellW)
        let band = labelBand(cellWidth: cellW)

        // Cards may be shorter than they are wide, and that is what makes real
        // board density reachable.
        //
        // Forcing a square card — a full-width picture with the label band added
        // on top — makes every card ~1.15x taller than wide, and the rows it
        // costs are the difference between 45 cells on a landscape sheet and 63.
        // A commercial core board's cells are about 1.11" x 0.89"; letting the
        // card compress toward the sheet reproduces that grid exactly.
        //
        // Rows are taken first, then the height is divided evenly among them, so
        // the grid fills the page instead of leaving a band at the bottom.
        let minCardHeight = cellW * Self.minCardAspect
        // At least one row even on paper too short to hold one — the sheet then
        // overflows rather than dividing by zero or producing an empty document.
        let rows = pinnedRows.map { max(1, $0) }
            ?? max(1, Int((contentH + gutter) / (minCardHeight + gutter)))
        let evenHeight = (contentH - gutter * CGFloat(rows - 1)) / CGFloat(rows)
        // Never *taller* than square: past that the card is mostly empty padding.
        let cellH = min(cellW, evenHeight)

        // The picture is the largest square that fits under the label band.
        let imageSide = max(1, min(cellW - padding * 2, cellH - band - padding))

        return SheetLayout(columns: columns,
                           rows: rows,
                           cellSize: CGSize(width: cellW, height: cellH),
                           imageSide: imageSide,
                           labelBand: band,
                           contentOrigin: CGPoint(x: contentX, y: contentY),
                           contentSize: CGSize(width: contentW, height: contentH),
                           paper: paper,
                           orientation: orientation)
    }
}

// MARK: - Pagination

/// One physical piece of paper.
struct BoardSheet: Equatable {
    /// The board page this sheet belongs to.
    let pageKey: String
    /// 1-based position within that board page.
    let sheetIndex: Int
    /// How many sheets this board page takes in total.
    let sheetCount: Int
    let tiles: [TileEntry]

    /// The page's name as the caregiver sees it. Empty falls back to the key's
    /// derived form, which is what every page had before rename existed.
    var pageTitle: String = ""

    /// "Describe · 3 of 12" — numbered **within** the board page, never as a
    /// running count across the scene, so one sheet can be reprinted without
    /// renumbering the set.
    var caption: String {
        let name = pageTitle.isEmpty ? PageNaming.displayName(pageKey) : pageTitle
        return sheetCount > 1 ? "\(name) · \(sheetIndex) of \(sheetCount)" : name
    }
}

enum BoardPagination {

    /// Lay board pages out across sheets.
    ///
    /// The rule, and the only one that matters here: **a board page always
    /// begins on a fresh sheet, and never shares one with another board page.**
    /// It may run onto as many sheets as it needs — some pages resolve to 100+
    /// tiles by class expansion, so that is the common case rather than an edge.
    ///
    /// An empty board page still gets one sheet. The printed set is meant to
    /// mirror the board's structure, and silently dropping a page the caregiver
    /// can see in the editor would make the two disagree.
    ///
    /// - Parameter chrome: the navigation bar, printed on every sheet where
    ///   the app draws it on every page: the top row, or the bottom one.
    ///
    ///   **On screen, every page carries the bar** — the same folders in the
    ///   same cells, which is motor planning. A sheet without it would print
    ///   every word a row away from where the child knows it.
    /// - Parameter placement: where the bar goes. At the bottom a short sheet
    ///   is filled out with gaps, so the bar lands on the last row.
    static func paginate(_ pages: [PageSpec], perSheet: Int,
                         chrome: [TileEntry] = [],
                         placement: NavBarPlacement = .top) -> [BoardSheet] {
        let capacity = perSheet - chrome.count
        guard capacity > 0 else { return [] }
        var sheets: [BoardSheet] = []

        for page in pages {
            let chunks: [[TileEntry]] = page.tiles.isEmpty
                ? [[]]
                : stride(from: 0, to: page.tiles.count, by: capacity).map {
                    Array(page.tiles[$0 ..< min($0 + capacity, page.tiles.count)])
                }
            for (offset, chunk) in chunks.enumerated() {
                sheets.append(BoardSheet(pageKey: page.key,
                                         sheetIndex: offset + 1,
                                         sheetCount: chunks.count,
                                         tiles: BoardChrome.arrange(content: chunk, chrome: chrome,
                                                                    placement: placement, perScreen: capacity),
                                         pageTitle: page.title))
            }
        }
        return sheets
    }

    /// The pages in the order a child walks them: Home, then each root (the
    /// system row's folders, left to right), each followed by the folders it
    /// opens, depth first in tile order; then Home's own links; then anything
    /// no link reaches, in stored order. Stored order is the order pages were
    /// added, which reads as random on paper (Mark 2026-10-29).
    ///
    /// Each page is titled by its path of folder labels, "Time › Seasons &
    /// months": a page's own name when a caregiver gave it one, otherwise the
    /// label (`label`) of the folder tile that opens it, otherwise its key.
    static func boardOrder(_ pages: [PageSpec], homeKey: String, roots: [TileEntry],
                           label: (TileEntry) -> String? = { _ in nil }) -> [PageSpec] {
        let byKey = Dictionary(pages.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let rootSet = Set(roots.map(\.link))
        // A folder page reached from several pages belongs to the one it shares
        // a key prefix with: Play › Toys, though I's page opens Toys first.
        let prefix = { (key: String) in key.split(separator: "_").first.map(String.init) ?? key }
        var owner: [String: String] = [:]
        for page in pages {
            for entry in page.tiles where !entry.isAudible && !entry.link.isEmpty
                && entry.link != page.key && prefix(entry.link) == prefix(page.key) {
                owner[entry.link] = owner[entry.link] ?? page.key
            }
        }
        var seen: Set<String> = []
        var ordered: [PageSpec] = []

        func visit(_ key: String, path: [String], via folder: TileEntry? = nil, descend: Bool = true) {
            guard var page = byKey[key], seen.insert(key).inserted else { return }
            let name = !page.displayName.isEmpty ? page.displayName
                : folder.flatMap(label).flatMap { $0.isEmpty ? nil : $0 } ?? page.title
            let here = path + [name]
            page.displayName = here.joined(separator: " › ")
            ordered.append(page)
            guard descend else { return }
            // Folders only, and never into a root: a spoken word that also
            // opens a page (go → Places) is a shortcut, not where Places lives.
            for entry in page.tiles where !entry.link.isEmpty && !entry.isAudible
                && entry.link != homeKey && !rootSet.contains(entry.link)
                && (owner[entry.link] ?? page.key) == page.key {
                visit(entry.link, path: here, via: entry)
            }
        }

        visit(homeKey, path: [], descend: false)
        for root in roots { visit(root.link, path: [], via: root) }
        for entry in byKey[homeKey]?.tiles ?? [] where !entry.link.isEmpty {
            visit(entry.link, path: [], via: entry)
        }
        for page in pages { visit(page.key, path: []) }
        return ordered
    }

    /// Apply the caregiver's filters before pagination, so sheet counts reflect
    /// what will actually print.
    static func filtered(_ pages: [PageSpec],
                         filter: BoardPrintFilter,
                         tileLookup: [String: TileModel]) -> [PageSpec] {
        guard filter.isActive else { return pages }
        return pages.map { page in
            var copy = page
            copy.tiles = page.tiles.filter { entry in
                // A gap survives every filter. Dropping it would close the
                // hole and shift every tile after it, so a filtered sheet
                // would no longer match the board it was printed from.
                if entry.isEmptyCell { return true }
                guard let tile = tileLookup[entry.key] else { return false }
                if !filter.wordClasses.isEmpty, !filter.wordClasses.contains(tile.wordClass) { return false }
                if filter.audibleOnly, !entry.isAudible { return false }
                if filter.customOnly, tile.isSystem { return false }
                return true
            }
            return copy
        }
    }
}

// MARK: - Renderer

/// Tile pictures, sized and encoded for embedding in a PDF.
///
/// ## Why this exists
///
/// `UIImage.draw(in:)` inside a PDF context hands CoreGraphics a bitmap, which it
/// embeds losslessly at the image's full pixel size — regardless of how small the
/// image is on the page. At 512² that is roughly 50 KB per *placement*, and a
/// board is hundreds of placements: the 493-word default board came to **41 MB**
/// across 15 sheets, which is slow to open, slow to print, and impossible to send.
///
/// Two changes fix it, and both are things a printer would want anyway:
///
/// 1. **Downsample to the printed size.** A 1-inch tile needs 200 pixels at 200
///    DPI, not 512. Nothing is lost that ink could have shown.
/// 2. **Embed JPEG rather than a bitmap.** A `CGImage` backed by a JPEG data
///    provider is written into the PDF as DCTDecode — the original bytes, no
///    re-compression by CoreGraphics.
///
/// Together they take the same board to a few megabytes.
@MainActor
private final class PrintImageCache {
    /// Print resolution. 200 DPI is past the point where more pixels change what
    /// comes out of a consumer printer, and it is the figure the 2.5-inch tile
    /// decision was made against.
    static let targetDPI: CGFloat = 200
    /// Never upscale past the source art.
    static let sourcePixels: CGFloat = 512

    private var cache: [String: CGImage] = [:]
    private let resolver: TileImageResolver

    init(resolver: TileImageResolver) { self.resolver = resolver }

    /// A JPEG-backed image for `key`, sized for a tile `pointSize` points wide.
    func image(for key: String, in set: ImageSetID, look: String, pointSize: CGFloat) -> CGImage? {
        let pixels = min(Self.sourcePixels, max(48, (pointSize / 72) * Self.targetDPI))
        let bucket = Int(ceil(pixels / 32) * 32)      // reuse across near-equal sizes
        let id = "\(set.rawValue):\(look):\(key):\(bucket)"
        if let hit = cache[id] { return hit }
        guard let source = resolver.resolved(key, in: set, look: look) else { return nil }
        guard let made = Self.encode(source, pixels: CGFloat(bucket)) else { return nil }
        cache[id] = made
        return made
    }

    /// Encode every distinct picture up front, yielding between them.
    ///
    /// The drawing pass itself is quick — it composites pictures that are already
    /// encoded — but it runs inside `UIGraphicsPDFRenderer.pdfData`, a
    /// synchronous closure with nowhere to await. Doing the expensive half here
    /// lets the whole board report progress and stay responsive, and leaves the
    /// blocking part brief.
    func warm(keys: [(key: String, look: String)], in set: ImageSetID, pointSize: CGFloat,
              progress: @MainActor (Int, Int) -> Void) async throws {
        var seen = Set<String>()
        let unique = keys.filter { seen.insert("\($0.look)|\($0.key)").inserted }
        progress(0, unique.count)
        for (index, item) in unique.enumerated() {
            try Task.checkCancellation()
            _ = image(for: item.key, in: set, look: item.look, pointSize: pointSize)
            progress(index + 1, unique.count)
            await Task.yield()
        }
    }

    private static func encode(_ image: UIImage, pixels: CGFloat) -> CGImage? {
        let side = min(pixels, max(image.size.width, image.size.height))
        let size = CGSize(width: side, height: side)

        // Composited onto white, because JPEG carries no alpha. The shipped art is
        // already opaque, and paper is white, so this changes nothing that prints —
        // but it makes the outcome the same for a transparent tile instead of
        // leaving the alpha channel to be interpreted as black.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let flattened = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let fitted = aspectFit(image.size, in: CGRect(origin: .zero, size: size))
            image.draw(in: fitted)
        }

        guard let jpeg = flattened.jpegData(compressionQuality: 0.82),
              let provider = CGDataProvider(data: jpeg as CFData) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The largest rect with `size`'s aspect ratio that fits inside `bounds`.
    static func aspectFit(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: bounds.midX - fitted.width / 2,
                      y: bounds.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }
}

@MainActor
enum BoardPDFRenderer {

    /// Render a scene, or a single page of one, to PDF.
    ///
    /// Art is drawn straight into the PDF context from `ExportArtResolver` —
    /// never serialized to PNG on the way. A printed sheet has to agree with what
    /// the child sees on the board, so it follows the same photo → set →
    /// backfill resolution order, against whichever set the caller names.
    static func render(pages: [PageSpec],
                       scene: BlasterScene,
                       inheritedNavBar: [TileEntry]? = nil,
                       inheritedPlacement: NavBarPlacement? = nil,
                       tileLookup: [String: TileModel],
                       options: BoardPrintOptions,
                       imageSet: ImageSetID,
                       resolver: TileImageResolver,
                       kitLabels: KitLabels = KitLabels(),
                       progress: @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> Data {
        let images = PrintImageCache(resolver: resolver)
        // Every cell carries the look it draws from, as on the board: its own,
        // else its page's, else the board's. And its kit label, and every page
        // its kit title (docs/design-localization-packs.md).
        let boardLook = BoardLanguage.look(scene.languageRaw)
        let pages = kitLabels.titled(pages, board: scene).map { page in
            var page = page
            page.tiles = kitLabels.stamping(BoardLanguage.stamping(page.tiles, pageLook: page.artLook ?? boardLook),
                                            board: scene)
            return page
        }
        let inheritedNavBar = inheritedNavBar.map { kitLabels.stamping($0, board: scene) }
        // A folder's strip names its page as the sheet's own header does: the
        // kit's title where the board has one, so a Chichewa sheet says
        // "→ magulu", not "→ Groups".
        let titles = Dictionary(pages.map { ($0.key, $0.title) }, uniquingKeysWith: { first, _ in first })
        let linkName: (String) -> String = { link in
            let bare = TileToken.systemPageKey(link).map(TileToken.bareKey)
                ?? TileToken.scenePageKey(link)?.page ?? link
            return titles[link] ?? titles[bare]
                ?? kitLabels.title(for: bare, kitIDs: scene.kitIDs, language: scene.languageRaw)
                ?? SystemLinks.pageName(of: link)
        }
        let layout = SheetLayout.compute(paper: options.paper,
                                         orientation: options.orientation,
                                         columns: options.resolvedColumns,
                                         pinnedRows: options.pinnedRows)
        // On another scene that draws the row, its folders' pages are printed
        // in too (`ExportPages`), and walk in the same order.
        let rowPages = Set(BoardChrome.rowPages(of: scene))
        let printed = Set(pages.map(\.key))
        // A scene's own row walks first in its order, as BlasterAI 60's does.
        let rowEntries = (BoardChrome.ownRow(of: scene)?.tiles ?? inheritedNavBar)?.map { entry -> TileEntry in
            var entry = entry
            // As `ExportPages` keys it: a template's `template:random` is `random`.
            entry.link = TileToken.systemPageKey(entry.link).map(TileToken.bareKey) ?? entry.link
            return entry
        } ?? BoardChrome.row(inSystemScene: true)
        let roots = rowEntries.filter {
            rowPages.contains($0.link) || (BoardChrome.inherits(scene) && printed.contains($0.link))
        }
        let walked = BoardPagination.boardOrder(pages, homeKey: scene.homePageKey, roots: roots,
                                                label: { entry in tileLookup[entry.key]?.name(label: entry.shownLabel) ?? entry.shownLabel })
        let visible = BoardPagination.filtered(walked, filter: options.filter, tileLookup: tileLookup)
        let chrome = options.matchesScreenLayout && BoardChrome.inherits(scene)
            ? Array(kitLabels.stamping(BoardChrome.row(for: scene, level: scene.effectiveRevealLevel,
                                                       inherited: inheritedNavBar), board: scene)
                .prefix(options.resolvedColumns))
            : []
        let sheets = BoardPagination.paginate(visible, perSheet: layout.perSheet, chrome: chrome,
                                              placement: BoardChrome.placement(for: scene, inherited: inheritedPlacement))

        try await images.warm(keys: sheets.flatMap { sheet in
                                  sheet.tiles.map { entry in
                                      (key: tileLookup[entry.key].map { $0.bundleImage.isEmpty ? entry.key : $0.bundleImage }
                                          ?? entry.key,
                                       look: entry.artLook ?? boardLook)
                                  }
                              },
                              in: imageSet, pointSize: layout.imageSide,
                              progress: progress)

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: scene.name.isEmpty ? "Blaster Board" : scene.name,
            kCGPDFContextCreator as String: "Blaster",
        ]
        let bounds = CGRect(origin: .zero, size: layout.paperSize)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds, format: format)

        return renderer.pdfData { ctx in
            for sheet in sheets {
                ctx.beginPage()
                draw(sheet: sheet, scene: scene, layout: layout, options: options,
                     tileLookup: tileLookup, imageSet: imageSet, images: images, linkName: linkName)
            }
        }
    }

    // MARK: - One sheet

    private static func draw(sheet: BoardSheet,
                             scene: BlasterScene,
                             layout: SheetLayout,
                             options: BoardPrintOptions,
                             tileLookup: [String: TileModel],
                             imageSet: ImageSetID,
                             images: PrintImageCache,
                             linkName: (String) -> String) {
        drawHeader(sheet: sheet, scene: scene, layout: layout)

        for (index, entry) in sheet.tiles.enumerated() {
            let column = index % layout.columns
            let row = index / layout.columns
            let x = layout.contentOrigin.x + CGFloat(column) * (layout.cellSize.width + SheetLayout.gutter)
            let y = layout.contentOrigin.y + CGFloat(row) * (layout.cellSize.height + SheetLayout.gutter)
            draw(entry: entry,
                 in: CGRect(origin: CGPoint(x: x, y: y), size: layout.cellSize),
                 layout: layout, options: options, scene: scene,
                 tileLookup: tileLookup, imageSet: imageSet, images: images, linkName: linkName)
        }

        drawFooter(scene: scene, layout: layout)
    }

    private static func drawHeader(sheet: BoardSheet, scene: BlasterScene, layout: SheetLayout) {
        let title = sheet.caption
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: UIColor.black,
        ]
        let origin = CGPoint(x: SheetLayout.margin, y: SheetLayout.margin)
        (title as NSString).draw(at: origin, withAttributes: attrs)

        if !scene.name.isEmpty {
            let sub: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10),
                .foregroundColor: UIColor.darkGray,
            ]
            let width = (scene.name as NSString).size(withAttributes: sub).width
            (scene.name as NSString).draw(
                at: CGPoint(x: layout.paperSize.width - SheetLayout.margin - width, y: SheetLayout.margin + 3),
                withAttributes: sub)
        }
    }

    /// Attribution rides on **every** sheet, not just the first.
    ///
    /// A printed artifact circulates independently of the app and gets separated
    /// from its cover — a single laminated page ends up on a fridge with no
    /// indication of where the pictures came from. It needs its attribution more
    /// than the screen does, not less.
    private static func drawFooter(scene: BlasterScene, layout: SheetLayout) {
        let text = scene.attribution
        guard !text.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 7),
            .foregroundColor: UIColor.gray,
        ]
        let y = layout.paperSize.height - SheetLayout.margin - SheetLayout.footerHeight + 6
        (text as NSString).draw(
            in: CGRect(x: SheetLayout.margin, y: y,
                       width: layout.paperSize.width - SheetLayout.margin * 2,
                       height: SheetLayout.footerHeight),
            withAttributes: attrs)
    }

    private static func draw(entry: TileEntry,
                             in cell: CGRect,
                             layout: SheetLayout,
                             options: BoardPrintOptions,
                             scene: BlasterScene,
                             tileLookup: [String: TileModel],
                             imageSet: ImageSetID,
                             images: PrintImageCache,
                             linkName: (String) -> String) {
        let card = cell
        let tile = tileLookup[entry.key]
        let navigates = !entry.link.isEmpty

        // An empty cell on paper is the point, not an omission.
        //
        // A gap keeps its place on the printed sheet for the same reason it does
        // on the screen: the laminated board and the iPad have to be the same
        // board, or the child learns two layouts. Drawn before anything else so
        // the cut guide still lands — a caregiver cutting up a sheet needs the
        // blank cell as much as the full ones.
        //
        // It also has to happen here rather than by filtering the entry out
        // upstream, because removing it would close the gap and reflow the sheet.
        if entry.isEmptyCell {
            if options.cutLines {
                let guide = UIBezierPath(rect: cell.insetBy(dx: -SheetLayout.gutter / 2,
                                                           dy: -SheetLayout.gutter / 2))
                guide.setLineDash([4, 3], count: 2, phase: 0)
                guide.lineWidth = 0.5
                UIColor.lightGray.setStroke()
                guide.stroke()
            }
            return
        }

        if options.cutLines {
            let path = UIBezierPath(rect: cell.insetBy(dx: -SheetLayout.gutter / 2,
                                                       dy: -SheetLayout.gutter / 2))
            path.setLineDash([4, 3], count: 2, phase: 0)
            path.lineWidth = 0.5
            UIColor.lightGray.setStroke()
            path.stroke()
        }

        // The printed tile is the app's tile.
        //
        // It used to be a bare picture with a caption under it — no frame, no
        // tint, nothing to say where one tile stopped and the next began. That
        // reads as a contact sheet, not a board, and it throws away the
        // wordClass color a child and caregiver have already learned on screen.
        // The card, its tint and the link indicator mirror `TileFace` so the
        // laminated sheet and the iPad agree. On the square look that is the
        // board's own tint with the picture on a white card, the way a square
        // tile holds a picture that was not cut out, and no border: the colour
        // is the edge. The word stays on top and the link names its page —
        // those are for paper, not for the look.
        let square = options.look == .square
        let radius = square ? max(2, card.width * 0.06) : max(3, card.width * 0.09)
        let border = max(1.0, card.width * 0.028)
        let accentColor = navigates
            ? TileColorResolver.linkColor(slotRawValue: entry.linkColor, isAudible: entry.isAudible)
            : TileColorResolver.color(for: tile)
        let accent = UIColor(accentColor)

        let cardPath = UIBezierPath(roundedRect: card, cornerRadius: radius)
        (square ? UIColor(TileColorResolver.tint(accentColor, mix: TileLayout.tintMix))
                : accent.withAlphaComponent(0.14)).setFill()
        cardPath.fill()

        // Label across the top, inside the card.
        //
        // It used to sit outside and underneath, which made a contact sheet of
        // captioned pictures rather than a board of tiles. Every commercial AAC
        // board puts the word above the picture inside the same bordered cell,
        // and for a good reason: a finger resting on the tile covers the picture
        // and not the word.
        // The placement's own name beats the word's (`TileModel.name(label:)`).
        let label = tile?.name(label: entry.shownLabel)
            ?? entry.shownLabel.flatMap { $0.isEmpty ? nil : $0 }
            ?? PageNaming.displayName(entry.key)
        // Shrink to fit before truncating, exactly as `TileView` does on screen
        // with `minimumScaleFactor(0.6)`, and for the same reason — a whole word
        // slightly smaller beats half a word at the size asked for. It matters
        // more on paper: at core-board density the label band is about an inch,
        // which "graham crackers" overruns, and a caregiver reading the sheet
        // gets nothing at all from "graham crac…".
        //
        // Below the floor the word is too small to read anyway, so `centered`
        // (which truncates tail) stays the last resort rather than the first.
        let requested = max(5, layout.labelBand * 0.62)
        let lines = labelLines(label, requested: requested, available: card.width - 4)
        let labelSize = lines.count > 1
            ? lines.map { fittedLabelSize($0, requested: requested * 0.7, available: card.width - 4) }.min() ?? requested
            : fittedLabelSize(label, requested: requested, available: card.width - 4)
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: labelSize, weight: .semibold),
            .foregroundColor: UIColor.black,
            .paragraphStyle: centered,
        ]
        let lineHeight = labelSize * 1.15
        let top = card.minY + (layout.labelBand - lineHeight * CGFloat(lines.count)) / 2
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(
                in: CGRect(x: card.minX + 2, y: top + CGFloat(index) * lineHeight,
                           width: card.width - 4, height: labelSize * 1.25),
                withAttributes: labelAttrs)
        }

        // Clip the art to the card so a picture with its own painted background
        // cannot square off the rounded corners.
        UIGraphicsGetCurrentContext()?.saveGState()
        cardPath.addClip()

        // Centered horizontally: the card is usually wider than the square
        // picture, so anchoring left leaves a tinted gutter down one side of
        // every cell on the sheet.
        let artRect = CGRect(x: card.midX - layout.imageSide / 2,
                             y: card.minY + layout.labelBand,
                             width: layout.imageSide, height: layout.imageSide)
        // Art resolves through `bundleImage`, never the placement key.
        //
        // They are the same for an ordinary word, which is why this looked right
        // everywhere until a page-link tile turned up: a page cover aliases
        // another asset (`page_vehicles` → `packcover_vehicles`), so resolving by
        // key found nothing and the cover printed blank — while the app and the
        // OBZ, which both go through `bundleImage`, showed it correctly.
        let artKey = tile?.bundleImage.isEmpty == false ? tile!.bundleImage : entry.key
        if square {
            UIColor.white.setFill()
            UIBezierPath(roundedRect: artRect, cornerRadius: 1.5).fill()
        }
        if let text = GlyphTile.translatedText(key: artKey, label: label),
           let cg = GlyphTile.textTile(text, in: imageSet).cgImage,
           let ctx = UIGraphicsGetCurrentContext() {
            // A function word drawn as a word draws the kit's word ("ndi", not
            // "and"), as the board does on screen.
            ctx.saveGState()
            ctx.translateBy(x: artRect.minX, y: artRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cg, in: CGRect(origin: .zero, size: artRect.size))
            ctx.restoreGState()
        } else if let cg = images.image(for: artKey, in: imageSet,
                                 look: entry.artLook ?? BoardLanguage.look(scene.languageRaw),
                                 pointSize: layout.imageSide),
           let ctx = UIGraphicsGetCurrentContext() {
            // CoreGraphics draws images bottom-up; a UIKit PDF context is
            // top-down, so the y axis is flipped for the duration of the draw.
            // (`UIImage.draw` hides this, but it is what embeds the oversized
            // bitmap this cache exists to avoid.)
            ctx.saveGState()
            ctx.translateBy(x: artRect.minX, y: artRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cg, in: CGRect(origin: .zero, size: artRect.size))
            ctx.restoreGState()
        }

        // A link becomes a printed *reference to a board page by name* — never a
        // sheet number. The target spans however many sheets its density
        // requires, and that count shifts the moment the caregiver reprints at a
        // different density, so a number would be wrong on the next run.
        //
        // On screen this is a corner arrow badge, because a tap already takes you
        // there. Paper has no tap: the destination has to be legible, or the
        // reader is holding a card that says "go somewhere" but not where. So the
        // badge grows into a strip carrying the page name — same blue, same
        // meaning, inside the card rather than floating beneath it.
        if navigates {
            let target = entry.link == "<home>" ? scene.homePageKey : entry.link
            let stripHeight = max(7, card.width * 0.19)
            let strip = CGRect(x: card.minX, y: card.maxY - stripHeight,
                               width: card.width, height: stripHeight)
            UIColor(TileColorResolver.linkColor(slotRawValue: entry.linkColor, isAudible: entry.isAudible))
                .withAlphaComponent(0.92).setFill()
            UIBezierPath(rect: strip).fill()

            let text = "→ " + linkName(target)
            let size = max(5, stripHeight * 0.55)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size, weight: .semibold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: centered,
            ]
            (text as NSString).draw(
                in: strip.insetBy(dx: 2, dy: max(0, (stripHeight - size * 1.2) / 2)),
                withAttributes: attrs)
        }
        UIGraphicsGetCurrentContext()?.restoreGState()

        guard !square else { return }
        accent.withAlphaComponent(0.75).setStroke()
        let borderPath = UIBezierPath(roundedRect: card.insetBy(dx: border / 2, dy: border / 2),
                                      cornerRadius: radius)
        borderPath.lineWidth = border
        borderPath.stroke()
    }

    /// Largest point size at or below `requested` that draws `label` inside
    /// `available`, floored at 60% of `requested` — the same factor
    /// `TileView.minimumScaleFactor` uses on screen.
    ///
    /// A ratio gets the first guess, then it is verified and walked down.
    ///
    /// The ratio alone is not enough, and assuming it was is what made the first
    /// version of this wrong: San Francisco is optically sized, so it tracks
    /// *wider* per point as the point size falls. Scaling by `available / width`
    /// therefore lands slightly over the band rather than on it — a small error,
    /// but it reintroduces exactly the ellipsis this exists to prevent. The
    /// verify-and-step loop runs a couple of iterations at most, on a string
    /// that already overflowed.
    static func fittedLabelSize(_ label: String,
                                requested: CGFloat,
                                available: CGFloat) -> CGFloat {
        guard available > 0, !label.isEmpty else { return requested }

        func width(at size: CGFloat) -> CGFloat {
            let font = UIFont.systemFont(ofSize: size, weight: .semibold)
            return (label as NSString).size(withAttributes: [.font: font]).width
        }

        let full = width(at: requested)
        guard full > available else { return requested }

        let floor = requested * 0.6
        var size = max(floor, requested * available / full)
        while size > floor, width(at: size) > available {
            size = max(floor, size - 0.25)
        }
        return size
    }

    /// The label as one line, or two balanced ones when one line would shrink
    /// a phrase below 85% of the size asked for. Two lines at 70% fill the band
    /// a single line uses, and read better than one line at the 60% floor.
    /// A single word stays whole on one line, as on screen; one written without
    /// spaces breaks where `LabelBreaks` allows.
    static func labelLines(_ label: String, requested: CGFloat, available: CGFloat) -> [String] {
        let breaks = LabelBreaks.units(label)
        let words = breaks.units, joiner = breaks.joiner
        guard words.count > 1,
              fittedLabelSize(label, requested: requested, available: available) < requested * 0.85
        else { return [label] }
        func width(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: requested, weight: .semibold)]).width
        }
        let splits = (1..<words.count).map { cut in
            [words[..<cut].joined(separator: joiner), words[cut...].joined(separator: joiner)]
        }
        return splits.min { max(width($0[0]), width($0[1])) < max(width($1[0]), width($1[1])) } ?? [label]
    }

    private static let centered: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        return style
    }()
}
