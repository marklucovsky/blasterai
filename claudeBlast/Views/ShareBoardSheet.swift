// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  ShareBoardSheet.swift
//  claudeBlast
//
//  The one place a scene or a page leaves the app.
//

import SwiftUI
import SwiftData

/// What is being shared.
///
/// The unit is **whatever the caregiver navigated to**. Both levels offer the
/// same destinations; only the native file differs, because a scene and a page
/// mean different things on arrival — a scene becomes a board, a page becomes
/// vocabulary.
enum ShareSubject {
    case scene(BlasterScene)
    case page(PageSpec, in: BlasterScene)

    var scene: BlasterScene {
        switch self {
        case .scene(let s): return s
        case .page(_, let s): return s
        }
    }

    var title: String {
        switch self {
        case .scene(let s): return s.name.isEmpty ? "Board" : s.name
        case .page(let p, _): return p.key
        }
    }

    /// Every tile key involved, in board order.
    var tileKeys: [String] {
        switch self {
        case .scene(let s): return s.pages.flatMap { $0.tiles.map(\.key) }
        case .page(let p, _): return p.tiles.map(\.key)
        }
    }

    var basename: String {
        let raw = title.sanitizedFilename
        return raw.isEmpty ? "blaster" : raw
    }
}

/// Where a share can go.
private enum ShareDestination: String, Identifiable, CaseIterable {
    case nativeFile
    case printablePDF
    case tileImages
    case spreadsheet
    case openBoard

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .nativeFile: return "square.and.arrow.up.on.square"
        case .printablePDF: return "printer"
        case .tileImages: return "photo.on.rectangle.angled"
        case .spreadsheet: return "tablecells"
        case .openBoard: return "arrow.up.forward.square"
        }
    }

    /// A native file always carries every style, so it has nothing to configure
    /// — except the level a scene opens at, which `ShareBoardSheet.hasOptions`
    /// adds when the board has levels.
    var hasOptions: Bool { self != .nativeFile && self != .openBoard && self != .spreadsheet }

    /// Only whole scenes travel as OBF. A board set holding one board and no
    /// navigation is not what the format is for, and a page's links point at
    /// pages the package would not contain.
    var isSceneOnly: Bool { self == .openBoard }
}

struct ShareBoardSheet: View {
    let subject: ShareSubject

    init(subject: ShareSubject) {
        self.subject = subject
        var options = BoardPrintOptions.forScene(subject.scene.designedLayout)
        options.matchPageBreaks = UserDefaults.standard.bool(forKey: AppSettingsKey.printMatchPageBreaks)
        _printOptions = State(initialValue: options)
        let current = subject.scene.effectiveRevealLevel ?? 0
        _printLevel = State(initialValue: current)
        _pictureLevel = State(initialValue: current)
        _sceneLevel = State(initialValue: current)
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(TileImageResolver.self) private var imageResolver
    @Query private var allTiles: [TileModel]
    @Query(filter: #Predicate<BlasterScene> { $0.isDefault }) private var systemScenes: [BlasterScene]
    @Query(filter: #Predicate<BlasterScene> { $0.isTemplate }) private var templateScenes: [BlasterScene]

    @State private var setScope: ExportSetScope = .activeSet
    /// Seeded from the scene's designed grid. See `BoardPrintOptions.forScene`.
    @State private var printOptions: BoardPrintOptions
    /// The level to print at; 0 prints every level. Starts at the board's
    /// current level, so a sheet matches the screen unless the caregiver asks
    /// for more — printing the next level ahead of time is the usual reason.
    @State private var printLevel: Int
    /// The level whose words go into Tile Pictures; 0 is every level.
    @State private var pictureLevel: Int
    /// The level a shared scene opens at. Always a real level — the file carries
    /// every level's words either way; this only says where it starts.
    @State private var sceneLevel: Int
    @State private var exported: ExportedFile?
    @State private var errorMessage: String?
    @State private var work: Work?
    @State private var task: Task<Void, Never>?
    /// Which destination has its options open. One at a time: an accordion keeps
    /// the sheet short enough that nothing important falls below the fold.
    @State private var expanded: ShareDestination?

    private var isPage: Bool {
        if case .page = subject { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(ShareDestination.allCases.filter { !(isPage && $0.isSceneOnly) }) { destination in
                        destinationRow(destination)
                        if expanded == destination {
                            optionRows(for: destination)
                        }
                    }
                    sparseArtWarning
                } header: {
                    Text("Share \(isPage ? "Page" : "Board")")
                } footer: {
                    Text(isPage
                         ? "A shared page travels as a vocabulary pack: the words and their pictures, with no layout. Whoever receives it can build a page from those words whenever they like."
                         : "A shared board arrives as a board — the same pages, laid out the same way.")
                }
            }
            .navigationTitle(subject.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $exported) { file in
                ActivityView(items: [file.url])
            }
            .alert("Share failed", isPresented: .constant(errorMessage != nil)) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    // MARK: - A destination row

    /// One row per destination — and, while that destination is exporting, the
    /// **same row** becomes its progress control.
    ///
    /// Progress used to live in its own section at the bottom of the form, below
    /// two sections of options. On an iPad sheet that is off-screen: the only
    /// feedback a caregiver got for tapping Export was the button turning grey,
    /// and nothing suggested there was anything to scroll to. Putting the bar
    /// where the finger already is means it cannot be missed, and it says which
    /// of the three exports is running without having to label it.
    @ViewBuilder
    private func destinationRow(_ destination: ShareDestination) -> some View {
        if let work, work.destination == destination {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Image(systemName: destination.icon)
                        .foregroundStyle(.secondary)
                    Text(work.label)
                        .foregroundStyle(.primary)
                    Spacer()
                    Button("Cancel", role: .cancel) { task?.cancel() }
                        .buttonStyle(.borderless)
                        .font(.callout)
                }
                if let fraction = work.fraction {
                    ProgressView(value: fraction)
                    Text("\(work.done) of \(work.total)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .padding(.vertical, 2)
        } else {
            Button { produce(destination) } label: {
                HStack(spacing: 12) {
                    Image(systemName: destination.icon)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(for: destination))
                            .foregroundStyle(.primary)
                        Text(summary(for: destination))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if hasOptions(destination) {
                        optionsToggle(destination)
                    }
                }
            }
            .disabled(work != nil)
        }
    }

    /// Options open inline, under the destination they belong to.
    ///
    /// They were two separate sections further down the form, which detached
    /// every setting from the thing it configures — a "Printing" header floating
    /// under three share buttons, and picture styles far enough down that the
    /// iPad never showed them at all. Collapsed by default, they also give the
    /// sheet back the vertical room it was spending on settings most exports
    /// never touch.
    private func optionsToggle(_ destination: ShareDestination) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                expanded = expanded == destination ? nil : destination
            }
        } label: {
            Label(expanded == destination ? "Hide options" : "Options",
                  systemImage: "chevron.right")
                .labelStyle(.iconOnly)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(expanded == destination ? 90 : 0))
                .padding(.leading, 8)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(expanded == destination
                            ? "Hide \(title(for: destination)) options"
                            : "\(title(for: destination)) options")
    }

    @ViewBuilder
    private func optionRows(for destination: ShareDestination) -> some View {
        switch destination {
        case .printablePDF: pdfOptionRows
        case .tileImages: pictureOptionRows
        case .nativeFile: sceneOptionRows
        case .spreadsheet, .openBoard: EmptyView()
        }
    }

    private var sharesLevels: Bool { subject.scene.revealLevelCount > 0 }

    private func hasOptions(_ destination: ShareDestination) -> Bool {
        destination.hasOptions || (destination == .nativeFile && !isPage && sharesLevels)
    }

    /// One picker for every destination that takes a level, so they read the
    /// same: the board's current level is marked, and is where each starts.
    @ViewBuilder
    private func levelPicker(_ selection: Binding<Int>, allowsAll: Bool) -> some View {
        if sharesLevels {
            let current = subject.scene.effectiveRevealLevel ?? 0
            Picker("Level", selection: selection) {
                if allowsAll { Text("All levels").tag(0) }
                ForEach(1...subject.scene.revealLevelCount, id: \.self) { level in
                    Text(level == current ? "Level \(level) (current)" : "Level \(level)").tag(level)
                }
            }
        }
    }

    @ViewBuilder
    private var sceneOptionRows: some View {
        if !isPage {
            levelPicker($sceneLevel, allowsAll: false)
            Text("The board carries every level. This is the level it opens at for whoever receives it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Sparse art

    /// Words you authored that don't have art in every installed style.
    ///
    /// A pack carries a custom word's art for the styles its author actually
    /// has. That is the most it can do — but if you only ever generated
    /// Playful-3D, someone using High Contrast gets your Playful-3D pictures
    /// sitting among their own, and nothing on their side can fix it. They
    /// cannot generate art for a word they didn't invent the style rules for,
    /// and they won't know why it looks wrong.
    ///
    /// The sender is the only person who can do anything about this, and only
    /// before sending — so it is called out here, and only when it is true.
    private var styleSparseWords: [TileModel] {
        guard isPage else { return [] }
        let installed = ExportArtResolver.allInstalledSets
        guard installed.count > 1 else { return [] }
        var seen = Set<String>()
        return subject.tileKeys.compactMap { key -> TileModel? in
            guard seen.insert(key).inserted,
                  let tile = tileLookup[key],
                  !tile.isSystem, !tile.isStructuralChrome else { return nil }
            let have = installed.count { imageResolver.hasArt(for: tile.bundleImage, in: $0) }
            return (have > 0 && have < installed.count) ? tile : nil
        }
    }

    @ViewBuilder
    private var sparseArtWarning: some View {
        let sparse = styleSparseWords
        if !sparse.isEmpty {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(sparse.count) of your words have art for only some styles")
                        .foregroundStyle(.primary)
                    Text("\(sparse.prefix(3).map(\.displayName).joined(separator: ", "))\(sparse.count > 3 ? "…" : ""). Whoever receives this pack will see those words in your style rather than theirs. Completing the missing styles first avoids that.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Options, inline under their destination

    /// PDF settings. Named for what they configure — they sat under a "Printing"
    /// header floating three rows below the button they belong to, which named a
    /// activity rather than an artifact.
    @ViewBuilder
    private var pdfOptionRows: some View {
        levelPicker($printLevel, allowsAll: true)
        let layout = SheetLayout.compute(paper: printOptions.paper,
                                         orientation: printOptions.orientation,
                                         columns: resolvedColumns,
                                         pinnedRows: printOptions.pinnedRows)
        Picker("Paper", selection: $printOptions.paper) {
            ForEach(PaperSize.all) { paper in
                Text(paper.displayName).tag(paper)
            }
        }
        Picker("Orientation", selection: $printOptions.orientation) {
            ForEach(PrintOrientation.allCases) { orientation in
                Text(orientation.label).tag(orientation)
            }
        }
        .pickerStyle(.segmented)
        // The lower bound moves with paper and orientation — landscape Letter
        // cannot go below four columns without the art softening — so the
        // stepper reads its range from the options rather than a constant.
        Stepper(value: columnsBinding,
                in: printOptions.minColumns...BoardPrintOptions.maxColumns) {
            LabeledContent("Tiles across", value: "\(resolvedColumns)")
        }
        Toggle("Cut lines", isOn: $printOptions.cutLines)
        // Only meaningful when the sheet is the screen's grid; otherwise there
        // are no screen page breaks to match.
        if printOptions.matchesScreenLayout {
            Toggle(isOn: Binding(
                get: { printOptions.matchPageBreaks },
                set: {
                    printOptions.matchPageBreaks = $0
                    UserDefaults.standard.set($0, forKey: AppSettingsKey.printMatchPageBreaks)
                })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Match Screen Page Breaks")
                    Text("\(printOptions.screenGridColumns)×\(printOptions.screenGridRows) per sheet, so long pages split where the board does. Off fits more words per sheet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        Text("\(measurement(layout)). Each page of the board starts on a new sheet.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var pictureOptionRows: some View {
        levelPicker($pictureLevel, allowsAll: true)
        Picker("Styles", selection: $setScope) {
            ForEach(pictureScopes, id: \.self) { scope in
                Text(scopeLabel(scope)).tag(scope)
            }
        }
        Text("Blaster files always carry every style, so whoever receives one sees your words in whichever style they use. This is only for exported images.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    /// Current style, then each other installed style by name, then all of
    /// them. The current one is not listed twice.
    private var pictureScopes: [ExportSetScope] {
        let active = imageResolver.activeSet
        return [.activeSet]
            + ExportArtResolver.allInstalledSets.filter { $0 != active }.map { .set($0) }
            + [.allSets]
    }

    private func scopeLabel(_ scope: ExportSetScope) -> String {
        guard scope == .activeSet else { return scope.label }
        return "Current style (\(ImageSetCatalog.displayName(for: imageResolver.activeSet)))"
    }

    // MARK: - Row summaries

    /// The subtitle doubles as the settings readout, so the collapsed row still
    /// says what will come out — sheet count, paper, how many pictures.
    private func summary(for destination: ShareDestination) -> String {
        switch destination {
        case .nativeFile:
            if isPage { return "Words and pictures, for another Blaster" }
            return sharesLevels ? "The whole board, for another Blaster · opens at level \(sceneLevel)"
                                : "The whole board, for another Blaster"
        case .printablePDF:
            let layout = SheetLayout.compute(paper: printOptions.paper,
                                             orientation: printOptions.orientation,
                                             columns: resolvedColumns,
                                             pinnedRows: printOptions.pinnedRows)
            return "\(sheetSummary(layout)) · \(printOptions.paper.displayName) \(printOptions.orientation.label.lowercased())"
        case .tileImages:
            let sets = setScope.sets(active: imageResolver.activeSet).count
            let count = Set(pictureKeys).count * sets
            let level = sharesLevels && pictureLevel > 0 ? " · level \(pictureLevel)" : ""
            return "\(count) PNG image\(count == 1 ? "" : "s") · \(setScope.label.lowercased())\(level)"
        case .spreadsheet:
            let tabs = isPage ? 1 : subject.scene.pages.count
            return "\(tabs) tab\(tabs == 1 ? "" : "s"), a page per tab, for Numbers, Excel or Google Sheets"
        case .openBoard:
            let boards = subject.scene.pages.count
            return "\(boards) board\(boards == 1 ? "" : "s") for CoughDrop and other AAC apps"
        }
    }

    /// Reads the *resolved* count and writes an explicit one.
    ///
    /// `printOptions.columns` is 0 until the caregiver chooses, which is outside
    /// the stepper's range — stepping from 0 would jump to the minimum rather
    /// than nudging the value they can see. This makes the first tap continue
    /// from the default that is actually on screen.
    private var columnsBinding: Binding<Int> {
        Binding(get: { resolvedColumns },
                set: { printOptions.columns = $0 })
    }

    /// Tiles on the busiest page — what the density default has to accommodate.
    private var largestPageTileCount: Int {
        BoardPagination.filtered(printablePages, filter: printOptions.filter,
                                 tileLookup: tileLookup)
            .map(\.tiles.count).max() ?? 0
    }

    /// The density in force: the caregiver's choice, or a default that fits this
    /// board's biggest page on one sheet.
    private var resolvedColumns: Int {
        guard printOptions.columns == 0 else { return printOptions.resolvedColumns }
        return printOptions.defaultColumns(fittingLargestPage: largestPageTileCount)
    }

    private func measurement(_ layout: SheetLayout) -> String {
        String(format: "%.1f-inch tiles, %d per sheet", layout.tileInches, layout.perSheet)
    }

    private func sheetSummary(_ layout: SheetLayout) -> String {
        let filtered = BoardPagination.filtered(printablePages, filter: printOptions.filter,
                                                tileLookup: tileLookup)
        let count = BoardPagination.paginate(filtered, perSheet: layout.perSheet).count
        return "\(count) sheet\(count == 1 ? "" : "s")"
    }

    /// What the scene is built on — its templates over BlasterAI 60 — when
    /// the scene being shared is not BlasterAI 60.
    private var chain: TemplateChain? {
        guard let system = systemScenes.first, system.id != subject.scene.id else { return nil }
        return TemplateChain(scene: subject.scene, templates: templateScenes, system: system)
    }

    /// A scene prints with the BlasterAI 60 pages its links reach
    /// (`ExportPages`) — paper has no core board to open them from, and a
    /// copy of BlasterAI 60 holds only the pages a caregiver edited.
    private var printablePages: [PageSpec] {
        let level = printLevel > 0 ? printLevel : nil
        switch subject {
        case .scene(let scene):
            guard let chain else { return scene.pages(atLevel: level) }
            return ExportPages(scenePages: scene.pages(atLevel: level),
                               systemPages: chain.pages(atLevel: level),
                               systemHomePageKey: chain.homePageKey,
                               rowKeys: BoardChrome.inherits(scene)
                                   ? BoardChrome.systemPageKeys(of: scene, inherited: chain.navBar) : []).pages
        case .page(let page, let scene):
            // The page and everything it opens, in the scene and in BlasterAI
            // 60 alike — the I page prints with Play, Games and the rest.
            let whole = ExportPages(scenePages: scene.pages(atLevel: level),
                                    systemPages: chain?.pages(atLevel: level) ?? [],
                                    systemHomePageKey: chain?.homePageKey)
            let reached = whole.reachable(from: page.key)
            return reached.isEmpty ? BlasterScene.project([page], atLevel: level) : reached
        }
    }

    // MARK: - Copy

    private func title(for destination: ShareDestination) -> String {
        switch destination {
        case .nativeFile: return isPage ? "Blaster Pack" : "Blaster Board"
        case .printablePDF: return "Printable PDF"
        case .tileImages: return "Tile Pictures"
        case .spreadsheet: return "Spreadsheet (.xlsx)"
        case .openBoard: return "Open Board (.obz)"
        }
    }

    // MARK: - Producing the file

    /// Export runs as a cancellable task, and says how far along it is.
    ///
    /// It used to be a synchronous call with `defer { isWorking = false }`, which
    /// meant the flag went up and down inside one blocking block — the spinner
    /// never had a frame to render in, and the app simply froze. Exporting every
    /// picture in every style is roughly 2,500 encodes, long enough that a
    /// caregiver reasonably concludes it has hung and force-quits mid-write.
    private func produce(_ destination: ShareDestination) {
        guard work == nil else { return }
        expanded = nil
        work = Work(destination: destination, label: waitingLabel(for: destination))
        task = Task {
            do {
                let file: ExportedFile
                switch destination {
                case .nativeFile:   file = try nativeFile()
                case .printablePDF: file = try await printablePDF()
                case .tileImages:   file = try await tileImages()
                case .spreadsheet:  file = try spreadsheet()
                case .openBoard:    file = try await openBoardPackage()
                }
                try Task.checkCancellation()
                work = nil
                exported = file
            } catch is CancellationError {
                work = nil
            } catch {
                work = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func waitingLabel(for destination: ShareDestination) -> String {
        switch destination {
        case .nativeFile: return "Packaging words and pictures…"
        case .printablePDF: return "Drawing sheets…"
        case .tileImages: return "Saving pictures…"
        case .spreadsheet: return "Writing tabs…"
        case .openBoard: return "Building boards…"
        }
    }

    /// Progress for one export. `total` is known up front for both slow paths, so
    /// the caregiver sees how much is left rather than an unbounded spinner.
    private struct Work {
        let destination: ShareDestination
        var label: String
        var done = 0
        var total = 0
        var fraction: Double? {
            total > 0 ? Double(done) / Double(total) : nil
        }
    }

    @MainActor private func note(_ done: Int, _ total: Int) {
        work?.done = done
        work?.total = total
    }

    private var tileLookup: [String: TileModel] {
        Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The board as a workbook, a tab per page, each cell as the page editor
    /// shows it — so it imports back as the same board.
    private func spreadsheet() throws -> ExportedFile {
        let scene = subject.scene
        let cols = GridLayoutCalculator.authoringGrid(
            designed: scene.designedLayout,
            isPhone: GridLayoutCalculator.isPhone(screenSize: GridLayoutCalculator.deviceScreenSize),
            deviceLayout: .standard).cols
        let pages: [PageSpec]
        switch subject {
        case .scene(let scene): pages = scene.pages
        case .page(let page, _): pages = [page]
        }
        // A whole scene takes its own row 1 along, as a SystemRow tab.
        let row: PageSpec? = if case .scene(let scene) = subject { BoardChrome.ownRow(of: scene) } else { nil }
        // A whole scene says what it is over Home, so the sheet re-imports as
        // the same kind of scene (a template stays a template).
        let details: [(String, String)] = if case .scene(let scene) = subject {
            BoardWorkbook.details(name: scene.name, description: scene.descriptionText,
                                  isTemplate: scene.isTemplate,
                                  builtOn: chain?.templates.first.map { BlasterScene.copyRoot(of: $0.name) },
                                  language: scene.languageRaw)
        } else { [] }
        let tabs = BoardWorkbook.tabs(for: pages, homeKey: scene.homePageKey, cols: cols, row: row,
                                      details: details)
        return try ExportedFile.write(XLSX.write(tabs), named: "\(subject.basename).xlsx")
    }

    private func nativeFile() throws -> ExportedFile {
        switch subject {
        case .scene(let scene):
            // Stamp identity and provenance before the file leaves, exactly as
            // the old scenes-tab export did — a shared scene without an id can
            // never be recognised as an update on the far side.
            let authorID = DeviceProfileStore.ensureAuthorID(context: modelContext)
            let authorName = DeviceProfileStore.authorName(context: modelContext)
            scene.ensureIdentity(authorID: authorID, authorName: authorName)
            if scene.authorName.isEmpty, !authorName.isEmpty,
               scene.sceneID.hasPrefix(authorID + "/") {
                scene.authorName = authorName
            }
            try? modelContext.save()

            // `vocabulary.json`, not `isSystem` — a bundled pack word is
            // first-party AND absent from a fresh install, so `isSystem` here
            // dropped every pack word. See `BundledVocabulary`.
            let defaultKeys = BundledVocabulary.keys
            // A Me page brings the Me pages it includes.
            let meIncludes: [BlasterScene] = MeScene.isMeScene(scene)
                ? Array(MeScene.layers(of: scene, find: { id in
                    (try? modelContext.fetch(FetchDescriptor<BlasterScene>(
                        predicate: #Predicate { $0.sceneID == id })))?.first
                }).dropFirst())
                : []
            // And the boards on those pages' My Topics, each with the
            // templates it is built on, so the topics open where it lands.
            var topicIDs: [String] = []
            for page in [scene] + meIncludes {
                for id in MeScene.topicIDs(in: page) where !topicIDs.contains(id) { topicIDs.append(id) }
            }
            let meTopics: [(board: BlasterScene, templates: [BlasterScene])] = topicIDs.compactMap { id in
                guard let board = (try? modelContext.fetch(FetchDescriptor<BlasterScene>(
                    predicate: #Predicate { $0.sceneID == id })))?.first else { return nil }
                let templates = systemScenes.first.map {
                    TemplateChain(scene: board, templates: templateScenes, system: $0).templates
                } ?? []
                return (board, templates)
            }
            // A scene built on a template carries it, so one file is
            // everything the receiver needs.
            let data = try SceneExporter.exportJSON(scene,
                                                    defaultTileKeys: defaultKeys,
                                                    tileLookup: tileLookup,
                                                    context: modelContext,
                                                    level: sharesLevels ? sceneLevel : nil,
                                                    templates: chain?.templates ?? [],
                                                    // A Me page brings the Me pages it includes.
                                                    includes: meIncludes,
                                                    topics: meTopics,
                                                    idMap: Dictionary(([scene] + meIncludes).map {
                                                        ($0.sceneID, MeScene.sharedID($0.sceneID, authorID: authorID))
                                                    }, uniquingKeysWith: { a, _ in a }))
            return try ExportedFile.write(data, named: "\(subject.basename).\(BlasterSceneFormat.fileExtension)")

        case .page(let page, let scene):
            let data = try PackExporter.exportPageJSON(page, from: scene,
                                                       tileLookup: tileLookup,
                                                       context: modelContext)
            return try ExportedFile.write(data, named: "\(subject.basename).\(BlasterPackFormat.fileExtension)")
        }
    }

    private func printablePDF() async throws -> ExportedFile {
        // Pin the density the caregiver is looking at. `printOptions.columns` is
        // still 0 when they have not touched the stepper, and the renderer has no
        // way to work out the content-aware default on its own.
        var printOptions = printOptions
        printOptions.columns = resolvedColumns

        let data = try await BoardPDFRenderer.render(pages: printablePages,
                                                     scene: subject.scene,
                                                     inheritedNavBar: chain?.navBar,
                                                     inheritedPlacement: chain?.navBarPlacement,
                                                     tileLookup: tileLookup,
                                                     options: printOptions,
                                                     imageSet: imageResolver.activeSet,
                                                     resolver: imageResolver,
                                                     kitLabels: KitLabels.load(context: modelContext),
                                                     progress: note)
        return try ExportedFile.write(data, named: "\(subject.basename).pdf")
    }

    private func openBoardPackage() async throws -> ExportedFile {
        let levels = BoardLevels(scene: subject.scene, system: systemScenes.first, templates: templateScenes)
        let url = try await OBFExporter.exportOBZ(scene: subject.scene,
                                                  tileLookup: tileLookup,
                                                  systemPages: levels.systemPages,
                                                  systemHomePageKey: levels.systemHomePageKey,
                                                  inheritedNavBar: levels.inheritedNavBar,
                                                  kitLabels: KitLabels.load(context: modelContext),
                                                  imageSet: imageResolver.activeSet,
                                                  resolver: imageResolver,
                                                  basename: subject.basename,
                                                  progress: note)
        return ExportedFile(url: url, displayName: url.lastPathComponent)
    }

    /// The placement keys whose pictures go into Tile Pictures: every word, or
    /// only those a child at `pictureLevel` can see. Caregiver-concealed words
    /// are included either way, as they always were — this filters by level
    /// and nothing else.
    private var pictureKeys: [String] {
        guard sharesLevels, pictureLevel > 0 else { return subject.tileKeys }
        let pages: [PageSpec] = switch subject {
        case .scene(let scene): scene.pages
        case .page(let page, _): [page]
        }
        return pages.flatMap { $0.tiles.filter { !$0.isAboveLevel(pictureLevel) }.map(\.key) }
    }

    /// The keys art actually resolves under.
    ///
    /// A placement key is not always an art key: a page-link tile aliases another
    /// asset through `bundleImage` (`page_vehicles` → `packcover_vehicles`), so
    /// exporting by placement key silently produced a missing picture.
    private var artKeys: [String] {
        let lookup = tileLookup
        return pictureKeys.map { key in
            guard let image = lookup[key]?.bundleImage, !image.isEmpty else { return key }
            return image
        }
    }

    private func tileImages() async throws -> ExportedFile {
        let url = try await TileImageExporter.exportZip(keys: artKeys,
                                                        scope: setScope,
                                                        resolver: imageResolver,
                                                        basename: subject.basename,
                                                        progress: note)
        return ExportedFile(url: url, displayName: url.lastPathComponent)
    }
}
