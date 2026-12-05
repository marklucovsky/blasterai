// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileGridEditor.swift
//  claudeBlast
//

import SwiftUI
import UIKit

/// Reusable tile-grid editing surface: renders a page's tiles as the child sees
/// them and supports direct manipulation — multi-select (tap to select, "select
/// all of {class}"), bulk delete / move-to-front / move-to-end, and native
/// drag-and-drop reorder. It is deliberately storage-agnostic: it edits a
/// `Binding<[TileEntry]>`, so the same surface drives both the persistent page
/// editor (bound to a scene page, with undo) and the not-yet-committed page
/// *preview* (bound to transient state, prune before Accept). Every mutation
/// flows through the binding as a single assignment, so the owner records undo
/// and persists however it likes.
///
/// Cell rendering is injected (`cell`) because callers show different chrome
/// (a scene tile vs. a freshly-generated one); the editor only owns the
/// selection overlay, the drop-target ring, and the drag arbitration.
struct TileGridEditor<Cell: View>: View {
    @Binding var tiles: [TileEntry]
    /// Owner-controlled so the container can place the Select/Done toggle in its
    /// own chrome (nav bar vs. preview button row).
    @Binding var isSelecting: Bool

    /// Word class for a tile key — drives the "Select all of {class}" menu. Nil
    /// (unknown tile) is simply excluded from class grouping.
    var wordClassOf: (String) -> String?

    var minTile: CGFloat = 84
    var maxTile: CGFloat = 112

    /// Optional inline add-cell (suppressed in the preview). Only shown outside
    /// select mode.
    var showAddCell: Bool = false
    var onAdd: (() -> Void)? = nil
    /// Optional second action on the Add cell — adding a deliberate gap.
    /// When nil the cell stays a plain button, so callers that only add tiles
    /// are unchanged.
    var onAddSpace: (() -> Void)? = nil

    /// Non-select tap on a tile (e.g. open its properties). No-op if nil.
    var onTapTile: ((String) -> Void)? = nil

    /// Lay the page out on this board grid instead of adaptively: fixed
    /// columns, the system row over every page when the scene inherits it, and
    /// a break wherever the board's pages break. Every word then sits where the
    /// child will find it. The Add cell follows the last word, where a new one
    /// goes. Nil keeps the adaptive layout.
    var boardGrid: (cols: Int, rows: Int)? = nil
    /// The system row the board draws over this page, shown read-only at the
    /// top of each page so every word sits where the child will find it.
    /// Empty for a scene that does not inherit it.
    var chrome: [TileEntry] = []

    /// Graded reveal. When the host passes `onEnableLevels`, Conceal becomes a
    /// visibility menu — Always Shown / Show from Level N / Concealed — so the
    /// level is set from the control caregivers already use. `levelCount` 0
    /// with a handler means the scene has no levels yet: choosing a level asks
    /// to turn them on. No handler keeps the plain conceal toggle (the AI page
    /// preview, which has no scene to level).
    var levelCount: Int = 0
    var onEnableLevels: ((Int) -> Void)? = nil

    @ViewBuilder var cell: (TileEntry) -> Cell

    @State private var selectedKeys: Set<String> = []
    @State private var dropTarget: String? = nil
    /// When set, the next tap on a non-selected tile drops the selection before/
    /// after it (collect-to-anchor). Entered from the Move menu.
    @State private var showMixedConcealHelp = false
    /// A level chosen on a scene without levels, waiting on "turn them on?".
    @State private var pendingLevel: Int?
    @State private var anchorMode: AnchorMove?
    enum AnchorMove { case before, after }

    /// The board's look, so the editor's grid is spaced and shaped like it.
    private var look: TileLook { TileLook.current() }
    private var radius: CGFloat { TileFace.radius(look) }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: minTile, maximum: maxTile), spacing: 10)]
    }

    var body: some View {
        VStack(spacing: 0) {
            if let boardGrid {
                GeometryReader { geo in
                    ScrollView { boardPages(boardGrid, width: geo.size.width) }
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 10) {
                        // Add cell in slot-0 (camera-in-photo-picker pattern) so it's
                        // discoverable without scrolling to the end of a long page.
                        if showAddCell, !isSelecting, let onAdd { addCell(onAdd) }
                        ForEach(tiles, id: \.key) { entry in
                            cellView(entry)
                        }
                    }
                    .padding(16)
                }
            }
            if isSelecting {
                if let mode = anchorMode { anchorHintBar(mode) } else { selectionBar }
            }
        }
        .onChange(of: isSelecting) { _, selecting in
            if !selecting { selectedKeys.removeAll(); anchorMode = nil }
        }
    }

    // MARK: - Board grid

    @ViewBuilder
    private func boardPages(_ grid: (cols: Int, rows: Int), width: CGFloat) -> some View {
        let spec = GridLayoutCalculator.compute(geo: CGSize(width: width, height: 1),
                                                grid: grid, fitHeight: false, look: look)
        let perScreen = max(1, spec.perPage - (chrome.isEmpty ? 0 : spec.cols))
        let chunks = tiles.chunked(into: perScreen)
        let pages = chunks.isEmpty ? [[]] : chunks
        let columns = Array(repeating: GridItem(.fixed(spec.tileSize), spacing: spec.horizontalSpacing),
                            count: spec.cols)
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(pages.enumerated()), id: \.offset) { index, chunk in
                if pages.count > 1 {
                    Text("Page \(index + 1) of \(pages.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, spec.horizontalPadding)
                }
                LazyVGrid(columns: columns, spacing: spec.verticalSpacing) {
                    ForEach(Array(chrome.prefix(spec.cols).enumerated()), id: \.offset) { _, entry in
                        chromeCell(entry)
                    }
                    ForEach(chunk, id: \.key) { entry in
                        cellView(entry)
                    }
                    // After the last word, where a new one will go.
                    if index == pages.count - 1, showAddCell, !isSelecting, let onAdd {
                        addCell(onAdd)
                    }
                }
                .padding(.horizontal, spec.horizontalPadding)
            }
        }
        .padding(.vertical, 16)
    }

    /// A folder of the system row: drawn, not editable. The row belongs to
    /// the core board and every scene inherits it.
    private func chromeCell(_ entry: TileEntry) -> some View {
        cell(entry)
            .opacity(entry.isEmptyCell ? 0 : 0.45)
            .allowsHitTesting(false)
            .accessibilityLabel("Navigation bar: \(entry.key)")
    }

    // MARK: - Cell

    @ViewBuilder
    private func cellView(_ entry: TileEntry) -> some View {
        let key = entry.key
        let selected = isSelecting && selectedKeys.contains(key)
        cell(entry)
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(Color.accentColor,
                                  lineWidth: (dropTarget == key || selected) ? 3 : 0)
            )
            .overlay(alignment: .topTrailing) {
                if isSelecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .background(Circle().fill(.background))
                        .padding(4)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: radius))
            .onTapGesture {
                if let mode = anchorMode {
                    // Anchor pick: only a non-selected tile is a valid drop anchor.
                    if !selectedKeys.contains(key) { moveSelection(anchor: key, before: mode == .before) }
                } else if isSelecting {
                    toggleSelect(key)
                } else {
                    onTapTile?(key)
                }
            }
            // .draggable arbitrates drag-vs-scroll and fires no late system drop
            // haptic, so the synchronous drop haptic below stands alone. Reorder
            // is disabled in select mode (the tap is claimed by selection).
            .draggable(key)
            .dropDestination(for: String.self) { items, _ in
                guard !isSelecting, let moved = items.first else { return false }
                impact(.light)
                // Defer the mutation out of the drop callback so the binding
                // write doesn't re-enter the in-progress view update.
                Task { @MainActor in moveTile(moved, before: key) }
                return true
            } isTargeted: { targeted in
                dropTarget = targeted ? key : (dropTarget == key ? nil : dropTarget)
            }
    }

    /// The face of the Add cell, shared by both of its forms.
    private var addCellFace: some View {
        DashedCell(systemImage: "plus", label: "Add", look: look)
    }

    /// Add, in the grid where the caregiver is already looking.
    ///
    /// A plain button when tiles are the only thing to add, a menu when a gap is
    /// also on offer — rather than a second cell, which would itself take up a
    /// cell, or a toolbar icon, which is both far away and unreadable cold.
    @ViewBuilder
    private func addCell(_ action: @escaping () -> Void) -> some View {
        Group {
            if let onAddSpace {
                Menu {
                    Button { action() } label: {
                        Label("Add Tiles", systemImage: "square.grid.2x2")
                    }
                    Button { onAddSpace() } label: {
                        Label("Add Space", systemImage: "square.dashed")
                    }
                } label: {
                    addCellFace
                }
                .buttonStyle(.plain)
            } else {
                Button(action: action) { addCellFace }
                    .buttonStyle(.plain)
            }
        }
        .dropDestination(for: String.self) { items, _ in   // drop on "+" → move to front
            guard let moved = items.first else { return false }
            impact(.light)
            Task { @MainActor in moveTileToFront(moved) }
            return true
        }
    }

    // MARK: - Selection bar

    private var selectionBar: some View {
        HStack(spacing: 16) {
            Menu {
                Button("Select All") { selectedKeys = Set(tiles.map(\.key)) }
                Button("Deselect All") { selectedKeys.removeAll() }
                if !classesOnPage.isEmpty {
                    Divider()
                    ForEach(classesOnPage, id: \.self) { c in
                        Button("All \(c.capitalized)") { selectClass(c) }
                    }
                }
            } label: { Label("Select", systemImage: "checklist") }

            Spacer()
            Text("\(selectedKeys.count) selected")
                .font(.subheadline).foregroundStyle(.secondary)
                .contentTransition(.numericText())
            Spacer()

            Menu {
                Button { moveKeys(toFront: true) } label: { Label("Move to Front", systemImage: "arrow.up.to.line") }
                Button { moveKeys(toFront: false) } label: { Label("Move to End", systemImage: "arrow.down.to.line") }
                Divider()
                Button { anchorMode = .before } label: { Label("Move Before Tile…", systemImage: "arrow.left.to.line") }
                Button { anchorMode = .after } label: { Label("Move After Tile…", systemImage: "arrow.right.to.line") }
            } label: { Label("Move", systemImage: "arrow.up.arrow.down") }
                .disabled(selectedKeys.isEmpty)

            if onEnableLevels != nil {
                visibilityMenu
            } else {
                concealControl
            }

            Button(role: .destructive) { removeKeys() } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(selectedKeys.isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Bulk conceal

    /// What a bulk conceal action would do to the current selection.
    ///
    /// **A toggle over a mixed selection has no honest answer.** "Conceal" would
    /// hide the already-hidden and change nothing for them; "Reveal" the
    /// converse; a flip-each-one would leave the caregiver with the same mixture
    /// inverted, which is nobody's intent. So the control names the single thing
    /// it will do, and refuses when there is no single thing.
    private enum ConcealAction {
        case conceal, reveal, mixed

        var label: String {
            switch self {
            case .conceal, .mixed: return "Conceal"
            case .reveal: return "Reveal"
            }
        }
        var icon: String {
            switch self {
            case .conceal, .mixed: return "eye.slash"
            case .reveal: return "eye"
            }
        }
    }

    private var concealAction: ConcealAction {
        let selected = tiles.filter { selectedKeys.contains($0.key) }
        guard !selected.isEmpty else { return .conceal }
        if selected.allSatisfy({ $0.isConcealed }) { return .reveal }
        if selected.allSatisfy({ !$0.isConcealed }) { return .conceal }
        return .mixed
    }

    @ViewBuilder
    private var concealControl: some View {
        let action = concealAction
        HStack(spacing: 2) {
            Button {
                setConcealed(action == .conceal)
            } label: {
                Label(action.label, systemImage: action.icon)
            }
            .disabled(selectedKeys.isEmpty || action == .mixed)

            // The explanation only appears when the control is refused, so it
            // never adds noise to the working case — and a disabled control with
            // no reason is the thing that makes people think an app is broken.
            if action == .mixed {
                Button {
                    showMixedConcealHelp = true
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Why is Conceal unavailable?")
            }
        }
        .alert("Mixed selection", isPresented: $showMixedConcealHelp) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Some of the selected tiles are concealed and some are not, so "
                 + "Conceal and Reveal would each do something different to each "
                 + "half.\n\nSelect only concealed tiles to reveal them, or only "
                 + "visible ones to conceal them.")
        }
    }

    // MARK: - Visibility (conceal at level)

    /// Levels a scene without any is offered, and the count it gets when the
    /// caregiver says yes. Five is enough to try the idea; the scene editor
    /// changes it.
    private static var starterLevelCount: Int { 5 }

    private var offeredLevels: ClosedRange<Int> {
        2...(levelCount > 0 ? max(levelCount, 2) : Self.starterLevelCount)
    }

    /// One summary of the selection for the menu's label.
    private var visibilitySummary: (label: String, icon: String) {
        let selected = tiles.filter { selectedKeys.contains($0.key) && !$0.isSpacer }
        guard let first = selected.first else { return ("Visibility", "eye") }
        func state(_ e: TileEntry) -> String {
            e.isConcealed ? "c" : (e.revealLevel > 1 ? "L\(e.revealLevel)" : "a")
        }
        let s0 = state(first)
        guard selected.allSatisfy({ state($0) == s0 }) else { return ("Mixed", "eye.trianglebadge.exclamationmark") }
        if first.isConcealed { return ("Concealed", "eye.slash") }
        if first.revealLevel > 1 { return ("From L\(first.revealLevel)", "stairs") }
        return ("Always Shown", "eye")
    }

    @ViewBuilder
    private var visibilityMenu: some View {
        let summary = visibilitySummary
        Menu {
            Button { setVisibility(concealed: false, level: 0) } label: {
                Label("Always Shown", systemImage: "eye")
            }
            Section("Show From Level") {
                ForEach(Array(offeredLevels), id: \.self) { level in
                    Button("Level \(level)") {
                        if levelCount > 0 { setVisibility(concealed: false, level: level) }
                        else { pendingLevel = level }
                    }
                }
            }
            Button { setVisibility(concealed: true, level: nil) } label: {
                Label("Concealed", systemImage: "eye.slash")
            }
        } label: {
            Label(summary.label, systemImage: summary.icon)
        }
        .disabled(selectedKeys.isEmpty)
        .alert("Give this board levels?", isPresented: Binding(
            get: { pendingLevel != nil }, set: { if !$0 { pendingLevel = nil } })) {
            Button("Turn On \(Self.starterLevelCount) Levels") {
                if let level = pendingLevel {
                    onEnableLevels?(Self.starterLevelCount)
                    setVisibility(concealed: false, level: level)
                }
                pendingLevel = nil
            }
            Button("Cancel", role: .cancel) { pendingLevel = nil }
        } message: {
            Text("Levels let a board start small and grow. Words you show from a "
                 + "higher level stay in place as empty cells until the board "
                 + "reaches it. The board starts at its top level, so nothing "
                 + "disappears until you step it down.")
        }
    }

    /// Set every selected tile to one visibility state, in one undoable step.
    /// `level` nil leaves the placement's level alone (Conceal is an override
    /// on top of it); spacers are skipped, as in `setConcealed`.
    private func setVisibility(concealed: Bool, level: Int?) {
        var next = tiles
        for index in next.indices
        where selectedKeys.contains(next[index].key) && !next[index].isSpacer {
            next[index].isConcealed = concealed
            if let level { next[index].revealLevel = level }
        }
        tiles = next
        impact(.light)
    }

    /// Conceal or reveal every selected tile, in one undoable step.
    ///
    /// Spacers are skipped: a gap has no word to hide, and concealing one would
    /// be a no-op stored as if it meant something.
    private func setConcealed(_ concealed: Bool) {
        var next = tiles
        for index in next.indices
        where selectedKeys.contains(next[index].key) && !next[index].isSpacer {
            next[index].isConcealed = concealed
        }
        tiles = next
        impact(.light)
    }

    /// Shown while picking a drop anchor for the selection (move-before/after).
    private func anchorHintBar(_ mode: AnchorMove) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.point.up.left").foregroundStyle(.tint)
            // Two whole sentences, not a spliced "before"/"after": the
            // word order differs by language.
            Group {
                if mode == .before {
                    Text("Tap a tile to move \(selectedKeys.count) before it")
                } else {
                    Text("Tap a tile to move \(selectedKeys.count) after it")
                }
            }
            .font(.subheadline)
            Spacer()
            Button("Cancel") { anchorMode = nil }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Selection helpers

    private func toggleSelect(_ key: String) {
        if selectedKeys.contains(key) { selectedKeys.remove(key) } else { selectedKeys.insert(key) }
    }

    /// Distinct word classes present, in sorted order — drives "Select all of X".
    private var classesOnPage: [String] {
        var seen = Set<String>()
        var order: [String] = []
        for e in tiles {
            if let wc = wordClassOf(e.key), seen.insert(wc).inserted { order.append(wc) }
        }
        return order.sorted()
    }

    private func selectClass(_ wordClass: String) {
        for e in tiles where wordClassOf(e.key) == wordClass { selectedKeys.insert(e.key) }
    }

    // MARK: - Mutations (each a single binding assignment → one undo step upstream)

    private func removeKeys() {
        guard !selectedKeys.isEmpty else { return }
        tiles = tiles.filter { !selectedKeys.contains($0.key) }
        selectedKeys.removeAll()
    }

    private func moveKeys(toFront: Bool) {
        guard !selectedKeys.isEmpty else { return }
        let moving = tiles.filter { selectedKeys.contains($0.key) }
        let rest = tiles.filter { !selectedKeys.contains($0.key) }
        tiles = toFront ? moving + rest : rest + moving
    }

    /// Collect-to-anchor: pluck the selection (keeping its internal order) and
    /// drop it as one contiguous block immediately before/after `anchor` — a
    /// non-selected tile. A sparse selection becomes adjacent at the anchor; the
    /// anchor keeps its place among the unselected tiles.
    private func moveSelection(anchor: String, before: Bool) {
        defer { anchorMode = nil }
        guard !selectedKeys.isEmpty, !selectedKeys.contains(anchor) else { return }
        let moving = tiles.filter { selectedKeys.contains($0.key) }
        var rest = tiles.filter { !selectedKeys.contains($0.key) }
        guard let idx = rest.firstIndex(where: { $0.key == anchor }) else { return }
        rest.insert(contentsOf: moving, at: before ? idx : idx + 1)
        tiles = rest
    }

    private func moveTile(_ movedKey: String, before targetKey: String) {
        guard movedKey != targetKey else { dropTarget = nil; return }
        var t = tiles
        guard let from = t.firstIndex(where: { $0.key == movedKey }) else { dropTarget = nil; return }
        let item = t.remove(at: from)
        let insertAt = t.firstIndex(where: { $0.key == targetKey }) ?? t.count
        t.insert(item, at: insertAt)
        tiles = t
        dropTarget = nil
    }

    private func moveTileToFront(_ movedKey: String) {
        var t = tiles
        guard let from = t.firstIndex(where: { $0.key == movedKey }) else { return }
        t.insert(t.remove(at: from), at: 0)
        tiles = t
    }

    private func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}
