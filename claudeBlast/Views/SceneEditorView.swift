// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  SceneEditorView.swift
//  claudeBlast
//

import SwiftUI
import SwiftData
import UIKit
import os

struct SceneEditorView: View {
    @Bindable var scene: BlasterScene
    @Query(sort: \TileModel.key) private var allTiles: [TileModel]
    /// Installed kits, for the board's Kits row.
    @Query(sort: \Kit.name) private var installedKits: [Kit]
    @Environment(\.modelContext) private var modelContext
    @Environment(TileImageResolver.self) private var imageResolver
    @Environment(SceneArtCoordinator.self) private var sceneArtCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ChildProfileResolver.self) private var profileResolver

    /// Per-scene art controller from the app-level coordinator, so a background
    /// run survives this editor being dismissed and re-entered.
    private var artController: SceneImageBatchController {
        sceneArtCoordinator.controller(for: scene.id)
    }
    private var resolvedAPIKey: String {
        OpenAIKeyVault.currentKey() ?? ""
    }

    @State private var isAddingPage = false
    /// A Built On choice waiting on what to do with the scene's own bar.
    @State private var pendingBuiltOn: String?
    @State private var isRefining = false
    @State private var isGeneratingArt = false
    /// Voices with recordings here, for the Recorded Voice picker.
    @State private var recordedVoices: [TileAudioVariant.Voice] = []
    @State private var showPreview = false
    @State private var showStructureSheet = false
    @State private var showKeySheet = false
    /// Board Setup starts folded: it is set once, and Pages is the job a
    /// caregiver opens the editor for.
    @State private var isSetupExpanded = false
    /// Asking before a board with no declared grid moves onto the standard one.
    @State private var confirmStandardLayout = false
    /// Details (name, description, cover, home page) starts folded too; a new
    /// board opens with it unfolded so it can be named.
    @State private var isDetailsExpanded = false
    /// Bumped on add/remove so the heart redraws: the change is on the Me
    /// scene, which this view does not observe.
    @State private var topicRevision = 0
    /// Why activating this board failed, or what it changed.
    @State private var activationMessage: (title: String, message: String)?
    @State private var pageToLink: PageLinkTarget? = nil
    /// The page being shared, if any. Keyed rather than held by value so the
    /// sheet always reads the page as it currently is.
    @State private var pageToShare: PageLinkTarget? = nil
    @State private var pageToRecord: PageLinkTarget? = nil

    private var tileLookup: [String: TileModel] {
        let state = PerfSignposts.signposter.beginInterval(
            "tileLookup.build", "\(allTiles.count) tiles")
        defer { PerfSignposts.signposter.endInterval("tileLookup.build", state) }
        return Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// "60 tiles, 2 flagged, 3 missing art" — the page row's second line. The
    /// warnings are words, in the flag's orange, rather than the icon chips
    /// they replaced: a chip reading "2" next to a flag was easy to miss, and
    /// missing art had no mark at all until the page was opened.
    ///
    /// Missing art is the word well's "No art yet": nothing resolves, so the
    /// tile draws blank. Counted per distinct word on the page.
    private func pageSummary(_ page: PageSpec, lookup: [String: TileModel]) -> Text {
        let n = page.tiles.count
        var text = Text("\(n) tile\(n == 1 ? "" : "s")").foregroundStyle(.secondary)
        func add(_ count: Int, _ label: String, _ color: Color) {
            guard count > 0 else { return }
            text = text + Text(", ").foregroundStyle(.secondary)
                + Text("\(count) \(label)").foregroundStyle(color).fontWeight(.semibold)
        }
        let counts = reviewCounts(page, lookup: lookup)
        add(counts.flagged, "flagged", .orange)
        add(missingArtCount(page, lookup: lookup), "missing art", .orange)
        add(counts.unclassified, "no class", .purple)
        add(counts.blocked, "hidden", .red)
        return text
    }

    private func missingArtCount(_ page: PageSpec, lookup: [String: TileModel]) -> Int {
        PerfSignposts.interval("art.pageMissing") {
            var seen = Set<String>()
            return page.tiles.count(where: { entry in
                guard seen.insert(entry.key).inserted, let t = lookup[entry.key] else { return false }
                return !imageResolver.hasResolvedArt(for: t.bundleImage)
            })
        }
    }

    /// (flagged, blocked, unclassified) counts for a page's tiles — one pass over a single
    /// hoisted lookup — shown as chips so a caregiver spots pages needing attention.
    /// Counted the way `TileReviewBadge` draws: retired wins, and a tile is one
    /// thing or the other, never both.
    ///
    /// These used to be two independent `if`s while the badge used `else if`. A
    /// tile that was both retired and awaiting review — reachable, because
    /// `flagForReview()` does not clear `isRetired` — was counted as flagged
    /// *and* blocked, but drew only the red ✕. The page row then promised a
    /// flagged tile that no badge on the page would ever show, and the caregiver
    /// is left hunting for something that is not there.
    ///
    /// Takes the lookup rather than reading `tileLookup`: this runs once per page
    /// row, and each read rebuilds the dictionary over every TileModel.
    private func reviewCounts(_ page: PageSpec,
                              lookup: [String: TileModel]) -> (flagged: Int, blocked: Int, unclassified: Int) {
        var flagged = 0, blocked = 0, unclassified = 0
        for entry in page.tiles {
            guard let t = lookup[entry.key] else { continue }
            if t.isRetired { blocked += 1 }
            else if t.needsReview { flagged += 1 }
            else if VocabularyClasses.isUnspecified(t.wordClass) { unclassified += 1 }
        }
        return (flagged, blocked, unclassified)
    }

    /// Tile placements across the scene's pages — the sum of the per-page counts
    /// shown in the list. Placements, not distinct words: a tile reused on three
    /// pages is three, which is what the rows below add up to.
    private var sceneTileCount: Int {
        scene.pages.reduce(0) { $0 + $1.tiles.count }
    }

    /// Caregiver words this scene introduced that still have no art.
    private var tilesNeedingArt: [TileModel] {
        PerfSignposts.interval("art.needingArt") {
            SceneImageBatch.tilesNeedingArt(in: scene, tileLookup: tileLookup, resolver: imageResolver)
        }
    }

    /// The style the caregiver is actually looking at. Completion is offered for
    /// that one only — a style they don't use isn't a gap they can see.
    private var activeStyle: TileStyle? {
        ImageSetCatalog.style(for: imageResolver.activeSet)
    }

    /// Words with art in part of the active style but not all of it — the
    /// catch-up list. Reading `imageResolver.revision` re-evaluates this after a
    /// run finishes, so the section disappears when the style is complete.
    private var tilesMissingVariants: [TileModel] {
        _ = imageResolver.revision
        guard let activeStyle else { return [] }
        return PerfSignposts.interval("art.missingVariants") {
            SceneImageBatch.tilesMissingVariants(in: scene, tileLookup: tileLookup,
                                                 style: activeStyle, resolver: imageResolver)
        }
    }

    /// Per-style art gaps across every generatable style — the thing the two
    /// offers above cannot see. Reads `revision` so it settles as runs finish.
    private var artCoverage: [SceneImageBatch.StyleCoverage] {
        _ = imageResolver.revision
        return PerfSignposts.interval("art.coverage") {
            SceneImageBatch.coverage(in: scene, tileLookup: tileLookup,
                                     resolver: imageResolver)
        }
    }
    /// Identifier of a freshly-created page to navigate into. Stored as the
    /// page key string now that pages are inline structs rather than
    /// SwiftData entities.
    @State private var navigateToNewPageKey: String? = nil
    @State private var pickerKeysForNewPage: Set<String> = []
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @State private var isSharingScene = false
    @State private var isImportingPages = false
    /// Imported pages still to offer a link for, after the one showing.
    @State private var pendingLinks: [String] = []

    /// Graded reveal: how many levels the board has, where it opens, and where
    /// it is now. Placements get their level in the page editor, from the same
    /// control that conceals them.
    /// The board's own recorded voice (`BlasterScene.voiceKey`): its clips play
    /// first on this board's pages, and on its pages mounted elsewhere. A board
    /// made here starts with none — speech, or the child's Recorded Voice.
    /// Offers the voices with recordings in the board's language; one the
    /// board already names stays on the list even with none here.
    @ViewBuilder
    private var recordedVoiceRow: some View {
        let language = BoardLanguage.clipLanguage(scene.languageRaw)
        let voices = recordedVoices.filter { $0.language == language }
        let kitVoice = scene.voiceKey.isEmpty ? scene.speakingVoice(kits: installedKits) : ""
        Picker("Recorded Voice", selection: $scene.voiceKey) {
            // With none of its own, the board speaks in its kit's voice.
            Text(kitVoice.isEmpty ? RecordedVoicePicker.name(of: "") : "From Kit (\(kitVoice))").tag("")
            ForEach(voices) { voice in
                Text("\(voice.voiceKey) (\(voice.count))").tag(voice.voiceKey)
            }
            if !scene.voiceKey.isEmpty, !voices.contains(where: { $0.voiceKey == scene.voiceKey }) {
                Text(scene.voiceKey).tag(scene.voiceKey)
            }
        }
        .disabled(scene.isDefault || scene.isSystemOwned)
        .task { recordedVoices = TileAudioVariant.voices(context: modelContext) }
    }

    /// The kits this board depends on (`BlasterScene.kitIDs`), one toggle
    /// per installed kit. Labels come from a language kit in the board's
    /// language; pictures from any kit whose look the board shows. A kit the
    /// board lists that is not installed stays listed, marked missing.
    @ViewBuilder
    private var kitsRows: some View {
        if KitsFeature.isOn, !installedKits.isEmpty || !scene.kitIDs.isEmpty {
            NavigationLink {
                List {
                    Section {
                        ForEach(installedKits) { kit in
                            Toggle(isOn: Binding(
                                get: { scene.kitIDs.contains(kit.kitID) },
                                set: { on in
                                    var ids = scene.kitIDs
                                    if on { ids.append(kit.kitID) } else { ids.removeAll { $0 == kit.kitID } }
                                    scene.kitIDs = ids
                                    try? modelContext.save()
                                })) {
                                VStack(alignment: .leading) {
                                    Text(kit.name)
                                    Text(kitDetail(kit)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        ForEach(scene.kitIDs.filter { id in !installedKits.contains { $0.kitID == id } }, id: \.self) { id in
                            LabeledContent(id, value: "Not installed")
                        }
                    } footer: {
                        Text("A word shows the label of the first kit here in the board's language. Pictures follow the board's look.")
                    }
                }
                .navigationTitle("Kits")
            } label: {
                LabeledContent("Kits", value: scene.kitIDs.isEmpty ? "None"
                               : scene.kitIDs.map { id in installedKits.first { $0.kitID == id }?.name ?? id }
                                   .joined(separator: ", "))
            }
            .disabled(scene.isDefault || scene.isSystemOwned)
        }
    }

    private func kitDetail(_ kit: Kit) -> String {
        switch kit.kind {
        case .language:
            let applies = BoardLanguage.base(kit.language) == BoardLanguage.base(scene.languageRaw)
            return "\(BoardLanguage.displayName(kit.language)) labels"
                + (applies ? "" : " (not this board's language: pictures only)")
        case .look:
            return "\(BoardLanguage.lookName(kit.look)) pictures"
        }
    }

    /// When the board takes a language an installed kit provides, it takes
    /// that kit too, the way it would by hand.
    private func adoptKit(forLanguage raw: String) {
        KitInstaller.adoptLanguageKit(for: scene, context: modelContext)
    }

    @ViewBuilder
    private var levelsRows: some View {
            Picker("Levels", selection: Binding(
                get: { scene.revealLevelCount },
                set: { scene.setRevealLevelCount($0); try? modelContext.save() })) {
                Text("Off").tag(0)
                ForEach(2...BlasterScene.maxRevealLevels, id: \.self) { n in
                    Text("\(n) levels").tag(n)
                }
            }
            if scene.revealLevelCount > 0 {
                RevealLevelControl(scene: scene)
                    .frame(maxWidth: .infinity)
            }
    }

    /// Art coverage, style by style — and it stays put.
    ///
    /// The two offers above are transient by design: they describe work to do
    /// and vanish when it is done. That is exactly how a word ends up
    /// unfinishable. `tilesNeedingArt` means *nothing resolves*, so it
    /// disappears the moment Classic art exists; the old completion offer read
    /// the active style only, and Playful 3D and High Contrast are separate
    /// styles rather than variants of Classic. A word added on Classic fell
    /// through both and could never be completed in bulk again.
    ///
    /// So this section is permanent, and quiet when everything is covered — a
    /// single green line rather than nothing, because "no gaps" and "we stopped
    /// asking" look identical if the section simply disappears.
    @ViewBuilder
    private var artCoverageRows: some View {
        let coverage = artCoverage
        if !coverage.isEmpty {
                if coverage.allSatisfy(\.isComplete) {
                    Label("Every word has art in all \(coverage.count) styles.",
                          systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                } else {
                    ForEach(coverage) { entry in
                        coverageRow(entry)
                    }
                    // Only with more than one gap: with a single incomplete
                    // style this would be the row above it, worded differently.
                    let gaps = coverage.filter { !$0.isComplete }
                    if gaps.count > 1 {
                        Button {
                            artController.startSweep(
                                gaps.map { ($0.style, $0.needsBase + $0.needsVariants) },
                                apiKey: resolvedAPIKey,
                                context: modelContext, resolver: imageResolver)
                            isGeneratingArt = true
                        } label: {
                            Label("Finish all \(gaps.count) styles",
                                  systemImage: "square.stack.3d.up.fill")
                        }
                        .font(.subheadline.weight(.medium))
                        .disabled(resolvedAPIKey.isEmpty || artController.isActive)
                    }
                }
        }
    }

    @ViewBuilder
    private func coverageRow(_ entry: SceneImageBatch.StyleCoverage) -> some View {
        if entry.isComplete {
            HStack {
                Text(entry.style.displayName)
                Spacer()
                Label("Complete", systemImage: "checkmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.green)
            }
            .font(.subheadline)
        } else {
            Button {
                artController.start(tiles: entry.needsBase + entry.needsVariants,
                                    mode: .completeStyle(entry.style),
                                    apiKey: resolvedAPIKey,
                                    context: modelContext, resolver: imageResolver)
                isGeneratingArt = true
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.style.displayName)
                            .foregroundStyle(.primary)
                        // The two jobs are named separately because they are
                        // different work at different prices: a recolour keeps
                        // the figure, a fresh drawing does not.
                        Text(coverageDetail(entry))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "wand.and.stars")
                        .foregroundStyle(.tint)
                }
            }
            .font(.subheadline)
            .disabled(resolvedAPIKey.isEmpty || artController.isActive)
        }
    }

    /// These are counts of **words**, and they say so.
    ///
    /// The per-tile rows in Tile Settings count the variants missing *within* a
    /// style, so a board where one new word has Light but not Medium or Dark
    /// shows "1 word to recolor" here and "missing Medium, Dark" there. Both are
    /// true; rendered as bare numbers they looked like a disagreement.
    private func coverageDetail(_ entry: SceneImageBatch.StyleCoverage) -> String {
        var parts: [String] = []
        if !entry.needsVariants.isEmpty {
            parts.append("\(entry.needsVariants.count) word\(entry.needsVariants.count == 1 ? "" : "s") to recolor")
        }
        if !entry.needsBase.isEmpty {
            parts.append("\(entry.needsBase.count) word\(entry.needsBase.count == 1 ? "" : "s") to draw")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        List {
            if !scene.creationSummary.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "info.circle").foregroundStyle(.tint)
                        Text(scene.creationSummary).font(.subheadline)
                        Spacer()
                        Button { scene.creationSummary = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            artBanner

            // Page count, then the scene's total tile placements across them —
            // the per-page rows below already give the breakdown, so the header
            // carries the sum a caregiver would otherwise add up by hand.
            Section {
                let lookup = tileLookup
                ForEach(scene.pages, id: \.key) { page in
                    NavigationLink(destination: PageEditorView(scene: scene, pageKey: page.key)) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(page.title)
                                    .font(.headline)
                                if scene.homePageKey == page.key {
                                    Text("HOME")
                                        .font(.caption2)
                                        .fontWeight(.semibold)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(.blue.opacity(0.15)))
                                        .foregroundStyle(.blue)
                                }
                            }
                            if page.isShadow {
                                // Copy-on-write: this page is the scene's own
                                // copy of a BlasterAI 60 or template page.
                                Label("Replaces \(SystemLinks.displayName(of: TileToken.systemLink(to: page.shadows), chain: chain))",
                                      systemImage: "square.on.square")
                                    .font(.caption)
                                    .foregroundStyle(.indigo)
                            }
                            pageSummary(page, lookup: lookup)
                                .font(.caption)
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        duplicatePageButton(page)
                        linkPageButton(page)
                        recordPageButton(page)
                    }
                    // Share used to be reachable only by opening the page, while
                    // delete and duplicate were a swipe away — so the two ways of
                    // acting on a page disagreed about where its actions live. It
                    // joins the swipe, and all of them join a menu, matching the
                    // scenes list one level up.
                    // Delete is listed explicitly, not left to `.onDelete`.
                    //
                    // A trailing `swipeActions` block **replaces** the system
                    // delete that `.onDelete` supplies — so adding Share here
                    // silently took away the only way to remove a page. The
                    // `.onDelete` below stays for Edit mode, but the swipe has to
                    // carry Delete itself.
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        deletePageButton(page)
                        sharePageButton(page)
                    }
                    .contextMenu {
                        recordPageButton(page)
                        linkPageButton(page)
                        sharePageButton(page)
                        duplicatePageButton(page)
                        Divider()
                        deletePageButton(page)
                    }
                }
                .onDelete(perform: deletePages)

                Button {
                    isAddingPage = true
                } label: {
                    Label("Add Page", systemImage: "plus.circle")
                }
                Button {
                    isImportingPages = true
                } label: {
                    Label("Import or Update from a Spreadsheet", systemImage: "square.and.arrow.down")
                }
            } header: {
                Text("Pages (\(scene.pages.count), \(sceneTileCount))")
            } footer: {
                Text("Swipe a page, or touch and hold it, for more.")
            }

            artworkSection

            Section {
              DisclosureGroup("Details", isExpanded: $isDetailsExpanded) {
                LabeledContent("Name") {
                    TextField("Board name", text: $scene.name)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Description") {
                    TextField("Optional description", text: $scene.descriptionText)
                        .multilineTextAlignment(.trailing)
                }
                // The picture that stands for this scene where it is mounted —
                // a topic on My Topics. See `SceneCover`.
                if !scene.isDefault, !MeScene.isMeScene(scene), !scene.sceneID.isEmpty {
                    NavigationLink {
                        SceneCoverView(scene: scene)
                    } label: {
                        LabeledContent("Cover") {
                            // Not minted until someone opens it or adds the
                            // scene as a topic; until then it is the default word.
                            let key = SceneCover.key(for: scene)
                            TileImageView(key: allTiles.contains { $0.key == key }
                                              ? key : SceneCover.defaultWord(of: scene) ?? key,
                                          wordClass: PageLink.wordClass)
                                .frame(width: 32, height: 32)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                if !scene.pages.isEmpty {
                    Picker("Home Page", selection: $scene.homePageKey) {
                        ForEach(scene.pages, id: \.key) { page in
                            Text(page.title).tag(page.key)
                        }
                    }
                }
              }
            }

            boardSetupSection
        }
        .sheet(item: $pageToShare) { target in
            if let page = scene.pages.first(where: { $0.key == target.pageKey }) {
                ShareBoardSheet(subject: .page(page, in: scene))
            }
        }
        // Belt and braces over the resolution done at each link-creation
        // site. Every new way to make a link is a new place to forget this, and
        // two of them were forgotten already — an unresolved color is
        // indistinguishable from a deliberate blue, so nothing reports it.
        //
        // Cheap and safe to repeat: `refresh` is a pure computation over the
        // pages and writes only when something actually changed, so this cannot
        // loop and costs nothing on a board that is already correct.
        .onAppear {
            SceneLinkColors.refresh(scene: scene, context: modelContext)
            if scene.pages.isEmpty { isDetailsExpanded = true }
        }
        .onChange(of: scene.pages) {
            SceneLinkColors.refresh(scene: scene, context: modelContext)
        }
        .navigationTitle(scene.name.isEmpty ? "New Board" : scene.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { sceneEditorToolbar }
        .alert(activationMessage?.title ?? "", isPresented: Binding(
            get: { activationMessage != nil }, set: { if !$0 { activationMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(activationMessage?.message ?? "")
        }
        .sheet(isPresented: $isSharingScene) {
            ShareBoardSheet(subject: .scene(scene))
        }
        .sheet(isPresented: $isImportingPages) {
            BoardImportSheet(scene: scene) { _, unlinked in
                // As Add Page does: offer a folder to each new page, one at a time.
                pendingLinks = Array(unlinked.dropFirst())
                pageToLink = unlinked.first.map { PageLinkTarget(pageKey: $0) }
            }
        }
        .sheet(item: $pageToRecord) { target in
            if let page = scene.visiblePages.first(where: { $0.key == target.pageKey }) {
                RecordPageView(scene: scene, page: page, look: BoardLanguage.look(scene.languageRaw))
            }
        }
        .fullScreenCover(isPresented: $showPreview) {
            ScenePreviewBoardView(scene: scene, allTiles: allTiles)
        }
        .sheet(isPresented: $showStructureSheet) {
            SceneStructureSheet(scene: scene, allTiles: allTiles)
        }
        .sheet(isPresented: $showKeySheet) {
            APIKeyEntrySheet()
        }
        .sheet(isPresented: $isRefining) {
            SceneRefinementSheet(scene: scene, allTiles: allTiles, apiKey: resolvedAPIKey)
        }
        .sheet(isPresented: $isGeneratingArt) {
            SceneImageBatchSheet(controller: artController)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active: artController.appBecameActive()
            case .background: artController.appMovedToBackground()
            default: break
            }
        }
        .onChange(of: isGeneratingArt) { _, shown in
            // Clear a finished run once its summary is dismissed so the banner
            // returns to its idle state.
            if !shown, artController.phase == .finished { artController.reset() }
        }
        .sheet(isPresented: $isAddingPage) {
            PageGeneratorSheet(scene: scene, allTiles: allTiles, apiKey: resolvedAPIKey) { pageKey, preSelectedKeys in
                if !preSelectedKeys.isEmpty {
                    // Edit path: dive into the new page with the picker pre-loaded.
                    pickerKeysForNewPage = preSelectedKeys
                    navigateToNewPageKey = pageKey
                } else if scene.pages.contains(where: { $0.key != pageKey }) {
                    // Finalized page with somewhere to link → offer the link step,
                    // then return to the scene editor (page is in the Pages list).
                    pageToLink = PageLinkTarget(pageKey: pageKey)
                }
                // else: finalized page, nothing to link → stay in the scene editor.
            }
        }
        .navigationDestination(item: $navigateToNewPageKey) { pageKey in
            PageEditorView(scene: scene, pageKey: pageKey, autoOpenPickerWithKeys: pickerKeysForNewPage)
        }
        .sheet(item: $pageToLink, onDismiss: {
            guard !pendingLinks.isEmpty else { return }
            pageToLink = PageLinkTarget(pageKey: pendingLinks.removeFirst())
        }) { target in
            PageLinkPlacementSheet(scene: scene, target: target, allTiles: allTiles)
        }
    }

    // MARK: - Toolbar

    /// Preview, make current and share sit in the navigation bar beside an
    /// inline title. At a narrow width SwiftUI protects the title and **drops**
    /// the items it cannot fit, with no indication they ever existed — the
    /// same failure the page editor hit on a resized Mac window.
    ///
    /// Below regular width they collapse into an explicit overflow menu, which
    /// also gives them real labels instead of bare glyphs. Refine with AI is
    /// rare, so it lives in Board Setup.
    @ToolbarContentBuilder
    private var sceneEditorToolbar: some ToolbarContent {
        if hSizeClass == .compact {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { showPreview = true } label: {
                        Label("Preview Board", systemImage: "eye")
                    }
                    if canActivate {
                        Button(action: activate) {
                            Label(scene.isActive ? "Current Board" : "Make Current Board",
                                  systemImage: scene.isActive ? "checkmark.circle.fill" : "checkmark.circle")
                        }
                        .disabled(scene.isActive)
                    }
                    if let topic = topicState {
                        Button(action: toggleTopic) {
                            Label(topic.isOn ? "Remove from \(topic.listName)" : "Add to \(topic.listName)",
                                  systemImage: topic.isOn ? "heart.fill" : "heart")
                        }
                    }
                    Button { isSharingScene = true } label: {
                        Label("Share Board", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Board actions")
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showPreview = true
                } label: {
                    Image(systemName: "eye")
                }
                .accessibilityLabel("Preview board")
            }
            if canActivate {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: activate) {
                        Image(systemName: scene.isActive ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .disabled(scene.isActive)
                    .accessibilityLabel(scene.isActive ? "Current board" : "Make current board")
                }
            }
            if let topic = topicState {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: toggleTopic) {
                        Image(systemName: topic.isOn ? "heart.fill" : "heart")
                    }
                    .tint(.pink)
                    .accessibilityLabel(topic.isOn ? "Remove from \(topic.listName)" : "Add to \(topic.listName)")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isSharingScene = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share board")
            }
        }
    }

    /// Whether this board is on the talking profile's My Topics, and what that
    /// list is called for them; nil when the board cannot be a topic.
    private var topicState: (isOn: Bool, listName: String)? {
        _ = topicRevision
        guard MeScene.isEligibleTopic(scene), let profile = profileResolver.active else { return nil }
        let me = MeScene.find(profileID: profile.id, context: modelContext)
        let name = profile.isSystem || profile.visibleName.isEmpty
            ? "My Topics" : "\(profile.visibleName)\u{2019}s Topics"
        return (me.map { MeScene.contains(scene, in: $0) } ?? false, name)
    }

    /// The same add and remove as the boards list's swipe.
    private func toggleTopic() {
        guard let profile = profileResolver.active else { return }
        if let me = MeScene.find(profileID: profile.id, context: modelContext),
           MeScene.contains(scene, in: me) {
            MeScene.removeTopic(sceneID: scene.sceneID, from: me)
        } else {
            let me = MeScene.ensure(profileID: profile.id, context: modelContext)
            MeScene.addTopic(scene, to: me, context: modelContext)
        }
        try? modelContext.save()
        topicRevision += 1
    }

    /// A Me page is mounted from its profile, never made the board.
    private var canActivate: Bool { !MeScene.isMeScene(scene) && !scene.isCarriedTemplate }

    private func activate() {
        do {
            let outcome = try scene.activate(context: modelContext)
            try? modelContext.save()
            if let message = outcome.message {
                activationMessage = ("Board Activated", message)
            }
        } catch {
            activationMessage = ("Can\u{2019}t Use This Board", error.localizedDescription)
        }
    }

    // MARK: - Page row actions
    //
    // Written once and used by both the swipe and the menu, so the two cannot
    // drift into offering different things.

    /// Place a link to this page on other pages.
    ///
    /// `PageLinkPlacementSheet` could always do this, but it was only ever
    /// reachable in the moment right after a page was created or duplicated — so
    /// a page that needed a second way in later had no way to get one short of
    /// finding its `page_link` tile by hand in the picker. Only offered when
    /// there is somewhere else to link from.
    @ViewBuilder
    private func recordPageButton(_ page: PageSpec) -> some View {
        if page.tiles.contains(where: { !$0.isSpacer }) {
            Button { pageToRecord = PageLinkTarget(pageKey: page.key) } label: {
                Label("Record…", systemImage: "mic")
            }
            .tint(.orange)
        }
    }

    @ViewBuilder
    private func linkPageButton(_ page: PageSpec) -> some View {
        if scene.pages.contains(where: { $0.key != page.key }) {
            Button {
                pageToLink = PageLinkTarget(pageKey: page.key)
            } label: {
                Label("Link From…", systemImage: "arrow.turn.down.right")
            }
            .tint(.teal)
        }
    }

    /// On a page standing in for a BlasterAI 60 page, deleting the copy is
    /// going back to BlasterAI 60's, and says so: its links lead to the
    /// original again, and its updates reach it again.
    /// BlasterAI 60 and the templates, fetched rather than queried.
    ///
    /// Not `@Query`: this view builds a `PageEditorView` for every page row,
    /// and with two more queries here, opening one of them from an inactive
    /// scene set the two views invalidating each other — the editor never
    /// appeared and the app spun at full CPU. A fetch is not observed, which
    /// costs nothing here: a template appearing while this screen is open is
    /// picked up the next time it draws.
    private var systemScenes: [BlasterScene] {
        (try? modelContext.fetch(FetchDescriptor<BlasterScene>(predicate: #Predicate { $0.isDefault }))) ?? []
    }

    private var templateScenes: [BlasterScene] {
        (try? modelContext.fetch(FetchDescriptor<BlasterScene>(predicate: #Predicate { $0.isTemplate }))) ?? []
    }

    /// What the scene is built on: its templates over BlasterAI 60.
    private var chain: TemplateChain? {
        guard let system = systemScenes.first, system.id != scene.id else { return nil }
        return TemplateChain(scene: scene, templates: templateScenes, system: system)
    }

    /// Whose navigation bar the scene draws when it has none of its own.
    private var barOwner: BlasterScene? { chain?.templates.first { $0.ownRow != nil } }

    private var inheritedBarName: String {
        BlasterScene.copyRoot(of: barOwner?.name ?? "BlasterAI 60")
    }

    // MARK: - Art banner and Board Setup

    /// A run in progress, at the top while it lasts: tap to pause, resume or
    /// cancel. Starting one is the Artwork page's job.
    @ViewBuilder
    private var artBanner: some View {
        if artController.isActive {
            Section {
                Button {
                    isGeneratingArt = true
                } label: {
                    HStack(spacing: 10) {
                        if artController.phase == .paused {
                            Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
                        } else {
                            ProgressView()
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(artController.phase == .paused ? "Art paused" : "Creating art\u{2026}")
                                .font(.subheadline.weight(.semibold))
                            Text("\(artController.completed) of \(artController.total) done \u{00B7} tap to manage")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    /// Artwork, hoisted: how complete the pictures are, in one row. Every run
    /// starts on the Artwork page, behind a confirmation with its size, cost
    /// and time — never from a single tap here.
    private var artworkSection: some View {
        Section {
            NavigationLink {
                SceneArtworkView(scene: scene)
            } label: {
                LabeledContent("Artwork", value: artworkSummary)
            }
        }
    }

    private var artworkSummary: String {
        let newWords = tilesNeedingArt.count
        let coverage = artCoverage
        let complete = coverage.filter(\.isComplete).count
        if newWords == 0, complete == coverage.count { return "Complete" }
        var parts: [String] = []
        if newWords > 0 { parts.append("\(newWords) without a picture") }
        if complete < coverage.count { parts.append("\(complete) of \(coverage.count) styles") }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// How the board is built, set once and folded away: the grid it is
    /// designed for, levels, its template, the navigation bar, adding
    /// structure, and refining with AI.
    private var boardSetupSection: some View {
        builtOnAlert(Section {
            if scene.designedFor.isEmpty, !scene.isDefault, !scene.isSystemOwned {
                standardLayoutRow
            }
            DisclosureGroup(isExpanded: $isSetupExpanded) {
                    // The grid this board is authored against. See `DesignedLayout`.
                    Picker("Designed For", selection: $scene.designedFor) {
                        Text("Not set").tag("")
                        ForEach(DesignedLayout.all) { designed in
                            Text(designed.title).tag(designed.rawValue)
                        }
                    }
                    // The board's language: Talk Mode's chrome, the voice (or
                    // silence) and whether AI sentences are offered. See
                    // `BoardLanguage`.
                    Picker("Language", selection: $scene.languageRaw) {
                        ForEach(BoardLanguage.options) { option in
                            Text(option.name).tag(option.raw)
                        }
                        // A board imported with a language not on the list
                        // still shows what it is.
                        if !BoardLanguage.options.contains(where: { $0.raw == scene.languageRaw }) {
                            Text(BoardLanguage.displayName(scene.languageRaw)).tag(scene.languageRaw)
                        }
                    }
                    .onChange(of: scene.languageRaw) { _, raw in adoptKit(forLanguage: raw) }
                    recordedVoiceRow
                    kitsRows
                    levelsRows
                    templateRows
                    navigationBarRows
                    Button {
                        showStructureSheet = true
                    } label: {
                        Label("Add Pages and Core Words\u{2026}", systemImage: "square.stack.3d.up")
                    }
                    .disabled(scene.isDefault)
                    Button { isRefining = true } label: {
                        Label("Refine with AI\u{2026}", systemImage: "sparkles")
                    }
            } label: {
                Text("Board Setup")
            }
        })
    }

    /// A board made by hand before #199 declares no grid: no navigation bar,
    /// and never a topic on My Topics. Offered, never done for it: a board laid
    /// out on another grid (an old 12 × 5) keeps its own first row, which would
    /// then sit under the navigation bar.
    private var standardLayoutRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This board has no layout set, so it has no navigation bar and can\u{2019}t be a topic on My Topics.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Use the Standard Layout\u{2026}") { confirmStandardLayout = true }
        }
        .confirmationDialog("Use the Standard Layout?", isPresented: $confirmStandardLayout,
                            titleVisibility: .visible) {
            Button("Use the Standard Layout") {
                scene.designedFor = PageTemplate.designedFor
            }
        } message: {
            Text("The board moves onto the \(DesignedLayout(rawValue: PageTemplate.designedFor)?.title ?? "standard") grid, under the navigation bar. If its first row was its own navigation, that row stays on its pages; remove it in the editor. You can change this under Board Setup \u{203A} Designed For.")
        }
    }

    /// The navigation bar: the template's (BlasterAI 60's unless the scene is
    /// built on another), followed as it changes, until the caregiver makes it
    /// the scene's own — then edited like a page of one row. "Use …'s"
    /// deletes the copy. Copy-on-write, as for pages. A template's bar is
    /// changed in the template, for every scene built on it.
    @ViewBuilder
    private var navigationBarRows: some View {
        if BoardChrome.inherits(scene), !scene.isDefault, !scene.isSystemOwned {
                if scene.ownRow != nil {
                    NavigationLink(destination: PageEditorView(scene: scene, pageKey: BlasterScene.rowPageKey)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Navigation Bar").font(.headline)
                            Text(scene.isTemplate ? "This template\u{2019}s own, for every board built on it"
                                 : "This board\u{2019}s own").font(.caption).foregroundStyle(.indigo)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) { useInheritedRowButton }
                    .contextMenu { useInheritedRowButton }
                    // Placement belongs to the bar: a template's reaches every
                    // scene built on it, as its folders do.
                    Picker("Placement", selection: barPlacementBinding) {
                        ForEach(NavBarPlacement.allCases) { Text($0.title).tag($0) }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Navigation Bar").font(.headline)
                        Text("\(inheritedBarName)\u{2019}s").font(.caption).foregroundStyle(.secondary)
                    }
                    if barOwner != nil {
                        LabeledContent("Placement", value: (chain?.navBarPlacement ?? .top).title)
                    }
                    // A template from someone else is changed only by them.
                    if let owner = barOwner, !owner.isLockedTemplate {
                        NavigationLink(destination: PageEditorView(scene: owner, pageKey: BlasterScene.rowPageKey)) {
                            Label("Open \(inheritedBarName)\u{2019}s Navigation Bar", systemImage: "arrow.up.forward.square")
                        }
                    }
                    Button {
                        scene.ownRow = BoardChrome.ownRowStart(from: chain?.navBar,
                                                                placement: chain?.navBarPlacement ?? .top)
                        try? modelContext.save()
                    } label: {
                        Label("Make the Navigation Bar This Board\u{2019}s Own", systemImage: "square.on.square")
                    }
                }
        }
    }

    /// The scene's own bar's placement, written onto the bar.
    private var barPlacementBinding: Binding<NavBarPlacement> {
        Binding {
            NavBarPlacement(scene.ownRow?.barPlacement)
        } set: { placement in
            scene.updatePage(BlasterScene.rowPageKey) { $0.barPlacement = placement.stored }
            try? modelContext.save()
        }
    }

    private var useInheritedRowButton: some View {
        Button(role: .destructive) {
            scene.ownRow = nil
            try? modelContext.save()
        } label: {
            Label("Use \(inheritedBarName)\u{2019}s", systemImage: "arrow.uturn.backward")
        }
    }

    /// Built On's choice for a scene on no template with a bar of its own:
    /// it draws nothing of BlasterAI 60's, so it is not built on it.
    private static let builtOnNothing = "<none>"

    /// Built on: the template the scene's pages and bar come from, and
    /// whether other scenes can be built on this one.
    ///
    /// Built On says whose navigation bar the scene draws. A scene with its
    /// own bar and no template is built on nothing ("None"); choosing
    /// BlasterAI 60 gives it BlasterAI 60's bar, and choosing None makes the
    /// bar it draws its own. `sys:` links reach BlasterAI 60 either way.
    @ViewBuilder
    private var templateRows: some View {
        if BoardChrome.inherits(scene), !scene.isDefault, !scene.isSystemOwned, !MeScene.isMeScene(scene) {
                if chain?.isMissingTemplate == true {
                    Label("Its template isn\u{2019}t on this device, so it uses BlasterAI 60\u{2019}s pages and bar until it arrives.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Picker("Built On", selection: Binding(
                    get: {
                        scene.templateID.isEmpty && scene.ownRow != nil ? Self.builtOnNothing : scene.templateID
                    },
                    set: { choose($0) })) {
                    Text("None").tag(Self.builtOnNothing)
                    Text("BlasterAI 60").tag("")
                    ForEach(TemplateChain.choices(for: scene, templates: templateScenes), id: \.sceneID) { template in
                        Text(BlasterScene.copyRoot(of: template.name)).tag(template.sceneID)
                    }
                    // A carried template is not offered, but the one this
                    // scene is built on still names itself.
                    if let carried = templateScenes.first(where: { $0.isCarriedTemplate && $0.sceneID == scene.templateID }) {
                        Text(BlasterScene.copyRoot(of: carried.name)).tag(carried.sceneID)
                    }
                    if chain?.isMissingTemplate == true {
                        Text("\(TemplateChain.missingName(scene.templateID)) (not on this device)").tag(scene.templateID)
                    }
                }
                Toggle("Use as a Template", isOn: Binding(
                    get: { scene.isTemplate },
                    set: { on in
                        if on, scene.sceneID.isEmpty {
                            scene.ensureIdentity(authorID: DeviceProfileStore.ensureAuthorID(context: modelContext),
                                                 authorName: DeviceProfileStore.authorName(context: modelContext))
                        }
                        scene.isTemplate = on
                        try? modelContext.save()
                    }))
        }
    }

    /// Built On's confirmation, on the Board Setup section that holds it.
    private func builtOnAlert<V: View>(_ content: V) -> some View {
            content.alert(pendingBuiltOn.map { "Use \(barName(for: $0))\u{2019}s Navigation Bar?" } ?? "",
                   isPresented: Binding(get: { pendingBuiltOn != nil },
                                        set: { if !$0 { pendingBuiltOn = nil } }),
                   presenting: pendingBuiltOn) { choice in
                Button("Use \(barName(for: choice))\u{2019}s", role: .destructive) {
                    scene.ownRow = nil
                    bind(to: choice)
                }
                if !choice.isEmpty {
                    Button("Keep This Board\u{2019}s") { bind(to: choice) }
                }
                Button("Cancel", role: .cancel) { pendingBuiltOn = nil }
            } message: { choice in
                Text("\(scene.name) has its own navigation bar. Using \(barName(for: choice))\u{2019}s removes it.")
            }
    }

    /// Off every template: the template pages the scene links to become its
    /// own, as when a template is deleted (`TemplateRemoval.keepLook`), so no
    /// `template:` link is left opening nothing. The template's bar is kept
    /// as the scene's own only when `keepingBar`.
    private func leaveTemplates(keepingBar: Bool) {
        TemplateRemoval.leave(scene, keepingBar: keepingBar, templates: templateScenes,
                              system: systemScenes.first)
    }

    /// Whose bar a scene built on `templateID` would draw.
    private func barName(for templateID: String) -> String {
        let chain = TemplateChain(templateID: templateID, sceneID: scene.sceneID,
                                  templates: templateScenes, system: systemScenes.first)
        return BlasterScene.copyRoot(of: chain.templates.first { $0.ownRow != nil }?.name ?? "BlasterAI 60")
    }

    /// A Built On choice. None keeps the bar the scene draws, as its own;
    /// BlasterAI 60 or a template over a bar of the scene's own asks first.
    private func choose(_ choice: String) {
        if choice == Self.builtOnNothing {
            leaveTemplates(keepingBar: true)
            if scene.ownRow == nil { scene.ownRow = BoardChrome.ownRowStart() }
            try? modelContext.save()
        } else if scene.ownRow != nil {
            pendingBuiltOn = choice
        } else {
            bind(to: choice)
        }
    }

    /// Build the scene on `templateID`: its pages and bar come from there,
    /// and it takes the template's grid.
    private func bind(to templateID: String) {
        pendingBuiltOn = nil
        if templateID.isEmpty, !scene.templateID.isEmpty {
            leaveTemplates(keepingBar: false)
            try? modelContext.save()
            return
        }
        scene.templateID = templateID
        if let template = templateScenes.first(where: { $0.sceneID == templateID }),
           !template.designedFor.isEmpty {
            scene.designedFor = template.designedFor
        }
        try? modelContext.save()
    }

    @ViewBuilder
    private func deletePageButton(_ page: PageSpec) -> some View {
        Button(role: .destructive) {
            if let index = scene.pages.firstIndex(where: { $0.key == page.key }) {
                deletePages(at: IndexSet(integer: index))
            }
        } label: {
            if page.isShadow {
                // Back to the page this one copied: BlasterAI 60's, or the
                // template's — named, as the row's "Replaces …" names it.
                let owner = TileToken.isTemplateKey(page.shadows)
                    ? (chain?.owner(ofSystemPage: page.shadows).map { BlasterScene.copyRoot(of: $0.name) } ?? "the Template")
                    : "BlasterAI 60"
                Label("Use \(owner)\u{2019}s", systemImage: "arrow.uturn.backward")
            } else {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func sharePageButton(_ page: PageSpec) -> some View {
        Button {
            pageToShare = PageLinkTarget(pageKey: page.key)
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .tint(.blue)
    }

    @ViewBuilder
    private func duplicatePageButton(_ page: PageSpec) -> some View {
        Button {
            guard let newKey = scene.duplicatePage(page.key) else { return }
            try? modelContext.save()
            // A duplicated page is otherwise unreachable — offer the same
            // link-placement step AI pages get, so the caregiver can wire it into
            // the scene (skippable). Only when there's another page to link from.
            if scene.pages.contains(where: { $0.key != newKey }) {
                pageToLink = PageLinkTarget(pageKey: newKey)
            }
        } label: {
            Label("Duplicate", systemImage: "plus.square.on.square")
        }
        .tint(.indigo)
    }

    private func deletePages(at offsets: IndexSet) {
        var pages = scene.pages
        let deletedKeys = Set(offsets.map { pages[$0].key })
        for index in offsets.sorted().reversed() {
            pages.remove(at: index)
        }
        // Clean up links to the deleted page(s) so nothing opens an empty page:
        // silent nav tiles (incl. the page_link tile) are removed; audible tiles
        // that also linked there keep the word but drop the dead link.
        if !deletedKeys.isEmpty {
            for i in pages.indices {
                pages[i].tiles = pages[i].tiles.compactMap { entry in
                    guard deletedKeys.contains(entry.link) else { return entry }
                    guard entry.isAudible else { return nil }
                    // Keep the placement — its conceal and level — and drop only
                    // the dead link and the folder color that went with it.
                    var word = entry
                    word.link = ""
                    word.linkColor = nil
                    word.linkColorIsAuto = true
                    return word
                }
            }
        }
        scene.pages = pages
        if !scene.pages.contains(where: { $0.key == scene.homePageKey }) {
            scene.homePageKey = scene.pages.first?.key ?? ""
        }
        // Drop the now-orphaned page_link tiles for the deleted pages from vocab.
        for key in deletedKeys {
            let linkKeys = [PageLink.key(forPage: key), PageCover.ownKey(forPage: key, in: scene)]
            for tile in allTiles where linkKeys.contains(tile.key) {
                modelContext.delete(tile)
            }
        }
        try? modelContext.save()
    }

}

// MARK: - Page Generator Sheet

/// A featured "Build with AI" example. The goal is pre-vetted: leaving it
/// unchanged serves a cached answer (0 tokens); editing it runs real AI. Each
/// projects one non-system `demo` word (no art) so the caregiver experiences
/// image generation on accept.
private struct AIPageExample: Identifiable {
    let name: String        // page key
    let title: String
    let goal: String        // the cacheable, vetted prompt
    let packId: String      // supplies the on-screen words (+ set-switching art)
    let demoKey: String     // new, non-system word — no art (image-gen demo)
    let demoClass: String
    let demoName: String
    var id: String { name }
}

private struct PageGeneratorSheet: View {
    let scene: BlasterScene
    let allTiles: [TileModel]
    let apiKey: String
    /// Callback: (newly created page key, pre-selected keys for Edit path —
    /// empty for Accept path).
    let onCreate: (String, Set<String>) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var pageName = ""
    @State private var pageGoal = ""
    @State private var isGenerating = false
    @State private var generationError: String? = nil
    @State private var preview: GeneratedPageResult? = nil
    /// Set while previewing a vocabulary pack as a page; drives the install +
    /// page-create accept path. Cleared on Retry (→ back to the form).
    @State private var cachedPack: VocabPack? = nil

    /// Set while previewing a cached AI example (unedited vetted goal). Drives the
    /// "served from cache · 0 tokens" badge + the demo-word projection.
    @State private var cachedAIExample: AIPageExample? = nil
    @State private var showRefine = false

    /// Set while previewing a page copied from another scene; drives the copy
    /// accept path + the provenance badge.
    @State private var cachedCopy: PageSpec? = nil
    @State private var cachedCopyFrom: String = ""
    /// The copied page's board says words in this board's language, so its
    /// cells' labels and looks come along (`TilePickerView.sharesLanguage`).
    @State private var cachedCopyKeepsLabels = false
    @State private var isChoosingCopy = false

    private static let copySeparator = "\u{1F}"

    /// Every other board's pages, browsed by folder; a value is the board's
    /// ID and the page's key.
    private var copyGroups: [PageGroup] {
        copyableScenes.map { src in
            PageChoice.ownPages(of: src).mapValues { src.sceneID + Self.copySeparator + $0 }
        }
    }

    private func copyChosenPage(_ value: String) {
        let parts = value.components(separatedBy: Self.copySeparator)
        guard parts.count == 2,
              let src = copyableScenes.first(where: { $0.sceneID == parts[0] }),
              let page = src.pages.first(where: { $0.key == parts[1] }) else { return }
        isChoosingCopy = false
        loadCopiedPage(from: src, page: page)
    }

    /// "12 words" under a page in the copy chooser: what copying it brings.
    private func copyNote(_ value: String) -> String? {
        let parts = value.components(separatedBy: Self.copySeparator)
        guard parts.count == 2,
              let page = copyableScenes.first(where: { $0.sceneID == parts[0] })?
                .pages.first(where: { $0.key == parts[1] }) else { return nil }
        let n = copyableTiles(from: page).count
        return n == 0 ? "No words to copy" : "\(n) word\(n == 1 ? "" : "s")"
    }

    /// Set while previewing "all words of a class"; drives the class-query accept
    /// path + the provenance badge.
    @State private var cachedClassQuery: [String]? = nil

    /// All scenes — source list for the "Copy from another scene" picker.
    @Query private var allScenes: [BlasterScene]

    /// A scene built on the page scheme gets its new pages on the leaf
    /// template: under the system row, the words in bands.
    private var isTemplated: Bool { BoardChrome.inherits(scene) }

    /// BlasterAI 60's home, whose system row a templated page opens with.
    private var systemHome: PageSpec? { SceneBuilder.systemHome(in: modelContext) }

    /// `page` laid out on the leaf template, when this scene is templated and
    /// the words fit; nil means the page stays a flat list.
    private func leafTiles(_ page: GeneratedPage, lookup: [String: TileModel]) -> [TileEntry]? {
        guard isTemplated else { return nil }
        return page.placed(on: .leaf, systemHome: systemHome, lookup: lookup)
    }

    /// Featured "Build with AI" examples. Tapping fills the vetted goal; Generate
    /// with it unchanged serves the cached answer (0 tokens), editing runs real AI.
    private let aiExamples: [AIPageExample] = [
        AIPageExample(name: "space", title: "Space adventure",
            goal: "Outer space and space travel — rockets, planets, the moon, stars, astronauts, and aliens.",
            packId: "packs.blasterai.app/space",
            demoKey: "spacesuit", demoClass: "object", demoName: "Spacesuit"),
        AIPageExample(name: "vehicles", title: "Things that go",
            goal: "Vehicles that go — cars, trucks, buses, trains, planes and boats, plus emergency vehicles like fire trucks, ambulances, and police cars.",
            packId: "packs.blasterai.app/vehicles",
            demoKey: "scooter", demoClass: "object", demoName: "Scooter"),
    ]

    /// Pack ids featured as AI examples — hidden from the pack list to avoid
    /// duplicating space/vehicles across both sections.
    private var aiExamplePackIDs: Set<String> { Set(aiExamples.map(\.packId)) }

    /// The featured AI example whose vetted goal exactly matches the current goal
    /// (unchanged) — Generate serves it from cache; any edit falls through to AI.
    private var matchedAIExample: AIPageExample? {
        let g = pageGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        return aiExamples.first { $0.goal == g }
    }

    /// A live AI preview (not a deterministic pack / copy / cached-AI one) — only
    /// these allow Edit and Refine.
    private var isLivePreview: Bool {
        cachedPack == nil && cachedAIExample == nil && cachedCopy == nil && cachedClassQuery == nil
    }
    private var previewProvenance: String? {
        if cachedAIExample != nil { return "⚡ Served from cache · 0 tokens" }
        if cachedCopy != nil { return "📄 Copied from \(cachedCopyFrom)" }
        if let classes = cachedClassQuery {
            return "🏷️ All \(classes.map(\.capitalized).joined(separator: " & ")) words"
        }
        return nil
    }

    /// Caregiver-selectable classes that have at least one word in the current
    /// vocabulary, with counts — the "add a page of one class" options.
    private var classQueryOptions: [(cls: VocabularyClass, count: Int)] {
        let counts = allTiles.reduce(into: [String: Int]()) { $0[$1.wordClass, default: 0] += 1 }
        return VocabularyClasses.assignable.compactMap { c in
            let n = counts[c.name] ?? 0
            return n > 0 ? (c, n) : nil
        }
    }

    /// Other scenes that have at least one page — sources to copy a page from.
    /// Not a Me page: its pages are one child's own lists, not a board's.
    private var copyableScenes: [BlasterScene] {
        allScenes.filter {
            $0.persistentModelID != scene.persistentModelID && !$0.pages.isEmpty && !MeScene.isMeScene($0)
        }
    }

    var body: some View {
        NavigationStack {
            if let shown = preview {
                // Never `Binding($preview)`: Retry clears `preview` while this
                // view is still up, and that binding's getter traps on nil as
                // the view reads it on the way out. This one falls back to the
                // page it was showing.
                PagePreviewView(
                    preview: Binding(get: { preview ?? shown }, set: { preview = $0 }),
                    pageName: pageName,
                    allTiles: allTiles,
                    apiKey: apiKey,
                    provenance: previewProvenance,
                    allowEdit: isLivePreview,
                    placed: isTemplated ? { page in
                        leafTiles(page, lookup: currentTileLookup())
                            .map { PageSpec(key: page.key, tiles: $0) }
                    } : nil,
                    onAccept: { if let p = self.preview { buildAndAccept(p, editMode: false) } },
                    onEdit:   { if let p = self.preview { buildAndAccept(p, editMode: true) } },
                    // A pack, a copied page or a word class is not generated, so
                    // there is nothing to retry: Cancel is the way back.
                    onRetry: (cachedPack != nil || cachedCopy != nil || cachedClassQuery != nil) ? nil : {
                        cachedPack = nil; cachedAIExample = nil; cachedCopy = nil; cachedClassQuery = nil
                        self.preview = nil
                        runGeneration()
                    },
                    onRefine: (isLivePreview && !apiKey.isEmpty) ? { showRefine = true } : nil,
                    onCancel: { dismiss() }
                )
                .navigationTitle("Page Preview")
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $showRefine) {
                    PageRefineInputSheet(pageName: pageName,
                                         currentTiles: preview?.primaryPage.tiles ?? [],
                                         allTiles: allTiles, apiKey: apiKey,
                                         scenePages: scene.pages, homePageKey: scene.homePageKey) { refined in
                        self.preview = isTemplated ? reselected(refined) : refined
                    }
                }
            } else {
                generatorForm
            }
        }
    }

    private var generatorForm: some View {
        VStack(spacing: 0) {
            Form {
                Section("Page Name") {
                    TextField("e.g. emotions", text: $pageName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .disabled(isGenerating)
                }

                Section {
                    TextField("e.g. feelings and emotions for a 6-year-old", text: $pageGoal)
                        .disabled(isGenerating)
                } header: {
                    Label("AI Goal", systemImage: "sparkles")
                } footer: {
                    Text("Describe what this page should help communicate.")
                }

                Section {
                    ForEach(aiExamples, id: \.name) { ex in
                        Button {
                            pageName = ex.name
                            pageGoal = ex.goal
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Image(systemName: "sparkles")
                                        .font(.caption).foregroundStyle(.tint)
                                    Text(ex.title)
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("AI")
                                        .font(.caption2)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                                        .foregroundStyle(.tint)
                                }
                                Text(ex.goal)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .disabled(isGenerating)
                    }
                } header: {
                    Text("Build with AI")
                } footer: {
                    Text("Tap a vetted prompt, then Generate — the AI invents the page with new words and artwork.")
                        .font(.caption)
                }

                let packList = PackCatalog.available(in: modelContext)
                    .filter { !aiExamplePackIDs.contains($0.id) }
                if !packList.isEmpty {
                    Section {
                        ForEach(packList) { pack in
                            Button {
                                loadPackPage(pack)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "shippingbox.fill")
                                            .font(.caption).foregroundStyle(.tint)
                                        Text(pack.displayName)
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("\(pack.words.count) words")
                                            .font(.caption2)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                                            .foregroundStyle(.tint)
                                    }
                                    // Same provenance a shared scene shows: words
                                    // someone sent you should say who sent them.
                                    Text(pack.attribution)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(isGenerating)
                        }
                    } header: {
                        Text("Start from a vocabulary pack")
                    } footer: {
                        Text("Builds a page instantly from a ready-made vocabulary pack — set-switching art, no key needed.")
                            .font(.caption)
                    }
                }

                let classOptions = classQueryOptions
                if !classOptions.isEmpty {
                    Section {
                        DisclosureGroup("Choose a word class") {
                            ForEach(classOptions, id: \.cls.id) { opt in
                                Button {
                                    loadClassQueryPage([opt.cls.name])
                                } label: {
                                    HStack(spacing: 8) {
                                        Circle().fill(TileColorResolver.color(for: opt.cls.defaultPartOfSpeech)).frame(width: 12, height: 12)
                                        Text(opt.cls.label)
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("\(opt.count) word\(opt.count == 1 ? "" : "s")")
                                            .font(.caption2)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                                            .foregroundStyle(.tint)
                                    }
                                }
                                .disabled(isGenerating)
                            }
                        }
                    } header: {
                        Text("Add a page of one word class")
                    } footer: {
                        Text("Builds a page instantly from every word already in your vocabulary of that class — no key needed.")
                            .font(.caption)
                    }
                }

                if !copyableScenes.isEmpty {
                    Section {
                        Button { isChoosingCopy = true } label: {
                            Label("Choose a Page\u{2026}", systemImage: "doc.on.doc")
                        }
                        .disabled(isGenerating)
                    } header: {
                        Text("Copy from another board")
                    } footer: {
                        Text("Copies a page's word tiles into this board. Navigation links are dropped — re-add them here if needed.")
                            .font(.caption)
                    }
                }

                // (The error moved to the footer, beside Generate — see the note
                // there. Rendering it in both places would say it twice.)

                if apiKey.isEmpty {
                    Section {
                        Text("Add an OpenAI API key in Settings to generate a custom page. The ready-made examples above work without a key.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Spacer(minLength: 0)

            VStack(spacing: 10) {
                // The failure has to live next to the button that caused it.
                //
                // It was already being set and already being rendered — as a
                // Section partway up a long scrolling Form, while Generate sits
                // in this fixed footer. So on a full form the message was
                // off-screen, and tapping Generate looked like tapping a dead
                // button: still blue, still enabled, nothing happening.
                if let error = generationError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                }

                Button {
                    // Unedited vetted prompt → serve from cache (0 tokens); any
                    // edit runs the real generator.
                    if let ex = matchedAIExample {
                        loadCachedAIPage(ex)
                    } else {
                        runGeneration()
                    }
                } label: {
                    Group {
                        if isGenerating {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Generating…")
                            }
                        } else {
                            Label("Generate", systemImage: "sparkles")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(pageGoal.trimmingCharacters(in: .whitespaces).isEmpty
                          || pageName.trimmingCharacters(in: .whitespaces).isEmpty
                          || isGenerating
                          || (apiKey.isEmpty && matchedAIExample == nil))

                Button("Skip AI — Create Empty Page") {
                    createEmptyPage(preSelectedKeys: [])
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .disabled(pageName.trimmingCharacters(in: .whitespaces).isEmpty || isGenerating)
            }
            .padding()
        }
        .navigationTitle("New Page")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
        .sheet(isPresented: $isChoosingCopy) {
            NavigationStack {
                PageChooser(groups: copyGroups, note: copyNote,
                            footer: "Copies a page's word tiles into this board. Navigation links are dropped; add them again here if you need them.",
                            pick: .one(selected: nil, copyChosenPage))
                    .navigationTitle("Copy a Page")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { isChoosingCopy = false }
                        }
                    }
            }
        }
    }

    private func runGeneration() {
        let goal = pageGoal.trimmingCharacters(in: .whitespaces)
        let name = normalizedPageKey(pageName)
        guard !goal.isEmpty, !name.isEmpty, !apiKey.isEmpty else { return }
        isGenerating = true
        generationError = nil
        if isTemplated {
            runTopicGeneration(goal: goal, key: name)
            return
        }
        let service = PageGeneratorService(apiKey: apiKey)
        let tiles = allTiles
        let pages = scene.pages
        let homeKey = scene.homePageKey
        Task {
            do {
                let result = try await service.generate(pageGoal: goal, pageName: name, allTiles: tiles,
                                                        scenePages: pages, homePageKey: homeKey)
                await MainActor.run { preview = result }
            } catch {
                await MainActor.run { generationError = OpenAIFailure.caregiverMessage(for: error) }
            }
            await MainActor.run { isGenerating = false }
        }
    }

    /// A templated scene's page: the topic prompt with the scene as context
    /// (a short page topic — "costumes" — takes the rest from the scene), laid
    /// out by code on the leaf template.
    private func runTopicGeneration(goal: String, key: String) {
        let service = TopicWordsService(apiKey: apiKey)
        let tiles = allTiles
        let context = TopicWordsService.SceneContext(scene)
        let home = systemHome
        Task {
            do {
                let response = try await service.generate(description: goal, template: .leaf,
                                                          scene: context, allTiles: tiles)
                let result = try TopicWordsService.page(from: response, key: key,
                                                        systemHome: home, allTiles: tiles)
                await MainActor.run { preview = result }
            } catch let refusal as TopicWordsService.Refusal {
                await MainActor.run { generationError = refusal.errorDescription }
            } catch {
                await MainActor.run { generationError = OpenAIFailure.caregiverMessage(for: error) }
            }
            await MainActor.run { isGenerating = false }
        }
    }

    /// A refine of a templated page, back on the template: the refiner knows
    /// nothing of the scheme, so its words are deduped against the system row
    /// and cut at the budget as a fresh generation's are; sub-pages dropped.
    private func reselected(_ refined: GeneratedPageResult) -> GeneratedPageResult {
        let taken = PageFrame(systemHome: systemHome, kind: .leaf).keys
        let words = TopicWordMatcher.select(refined.primaryPage.tiles.filter { $0.link.isEmpty },
                                            excluding: taken, lookup: currentTileLookup()).page
        return GeneratedPageResult(primaryPage: GeneratedPage(key: refined.primaryPage.key, tiles: words),
                                   subPages: [])
    }

    private func buildAndAccept(_ result: GeneratedPageResult, editMode: Bool) {
        // Deterministic sources (copied page / cached-AI example / vocab pack) all
        // resolve through CollectionSource → the shared commit tail. AI generation
        // (below) is NOT a source — it produces its own multi-page result.

        // A page copied from another scene.
        if let copy = cachedCopy, !editMode {
            commitSource(.copyPage(copy), honoring: result)
            return
        }
        // Cached AI example (vetted goal, served instantly): its pack + the
        // projected demo word (no art) so the caregiver experiences art generation.
        if let ex = cachedAIExample, !editMode {
            guard let pack = PackCatalog.pack(id: ex.packId),
                  var built = CollectionSource.build(.pack(pack), into: modelContext,
                                                     allTiles: allTiles,
                                                     existing: currentTileLookup()) else { dismiss(); return }
            // Re-read after `build` so the pack's freshly installed words are
            // visible to `previewTiles` below — see `currentTileLookup`.
            var lookup = currentTileLookup()
            // The demo word is a projected new tile — materialize it so the
            // preview's demo entry resolves (the preview already includes it).
            if lookup[ex.demoKey] == nil {
                let demo = TileModel(key: ex.demoKey, value: ex.demoName, wordClass: ex.demoClass)
                demo.isSystem = false
                modelContext.insert(demo)
                lookup[ex.demoKey] = demo
            }
            built.baseKey = ex.name   // examples name the page, not by pack slug
            built.tiles = previewTiles(result, lookup: lookup)   // honor prune/reorder
            guard !built.tiles.isEmpty else { dismiss(); return }
            commitBuilt(built, lookup: lookup)
            return
        }
        // A vocabulary pack accepted as a page.
        if let pack = cachedPack, !editMode {
            commitSource(.pack(pack), honoring: result)
            return
        }
        // Every word of a class (or classes), in vocabulary order.
        if let classes = cachedClassQuery, !editMode {
            commitSource(.wordClass(classes: classes), honoring: result)
            return
        }
        let key = normalizedPageKey(pageName)
        guard !key.isEmpty else { return }
        var lookup = Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

        // Materialize proposed-new words (both paths) so they're real tiles —
        // wired onto the page (accept) or pre-selectable in the picker (edit).
        for genPage in [result.primaryPage] + result.subPages {
            for gen in genPage.tiles where gen.isProposedNew {
                guard lookup[gen.key] == nil,
                      let displayName = gen.displayName,
                      let wordClass = gen.wordClass else { continue }
                let tile = TileModel(key: gen.key, value: displayName, wordClass: wordClass)
                tile.isSystem = false
                modelContext.insert(tile)
                lookup[gen.key] = tile
            }
        }

        if editMode {
            // Edit path: create empty page, pass pre-selected keys to caller.
            createEmptyPage(preSelectedKeys: result.primaryTileKeys)
        } else {
            // Accept path: append the AI-generated page (and any sub-pages)
            // to the scene's inline pages array.
            var pages = scene.pages
            let primary = GeneratedPage(key: key,
                                        tiles: result.primaryPage.tiles.filter { lookup[$0.key] != nil })
            let primaryTiles = leafTiles(primary, lookup: lookup)
                ?? primary.tiles.map { TileEntry(key: $0.key, link: $0.link, isAudible: $0.isAudible) }
            pages.append(PageSpec(key: key, tiles: primaryTiles))
            for genSub in result.subPages {
                let subTiles: [TileEntry] = genSub.tiles.compactMap { gen in
                    guard lookup[gen.key] != nil else { return nil }
                    return TileEntry(key: gen.key, link: gen.link, isAudible: gen.isAudible)
                }
                pages.append(PageSpec(key: genSub.key, tiles: subTiles))
            }
            scene.pages = pages
            if scene.homePageKey.isEmpty { scene.homePageKey = key }
            PageLink.mint(pageKey: key,
                          displayName: pageName.trimmingCharacters(in: .whitespacesAndNewlines),
                          context: modelContext, existing: lookup)
            AuthoringLog.created(.page, key: key,
                                 prompt: pageGoal.trimmingCharacters(in: .whitespacesAndNewlines),
                                 in: modelContext)
            onCreate(key, [])
        }
        try? modelContext.save()
        dismiss()
    }

    /// Build `source`, then commit it **using the preview's (possibly pruned /
    /// reordered) tiles** rather than the source's full set — so edits made in the
    /// Page Preview's Select mode hold. The source still supplies side effects
    /// (installing pack words), the page name, and the cover image.
    private func commitSource(_ source: CollectionSource, honoring result: GeneratedPageResult) {
        guard var built = CollectionSource.build(source, into: modelContext,
                                                 allTiles: allTiles,
                                                 existing: currentTileLookup()) else { dismiss(); return }
        // MUST re-read: `build` can INSERT tiles (a pack installs its words), and
        // `allTiles` is a @Query snapshot taken before that which does not refresh
        // mid-function. Filtering `previewTiles` against the stale snapshot dropped
        // every word the pack had just added, so an 8-word pack committed as a
        // 1-tile page — while the preview, which renders from `result`, looked right.
        let lookup = currentTileLookup()
        built.tiles = previewTiles(result, lookup: lookup)
        // A page copied from a board in this language keeps what its cells
        // say and show: the word alone only knows its English name.
        if case .copyPage(let page) = source, cachedCopyKeepsLabels {
            var cells: [String: TileEntry] = [:]
            for entry in page.tiles where !entry.isSpacer && cells[entry.key] == nil { cells[entry.key] = entry }
            built.tiles = built.tiles.map { entry in
                guard let cell = cells[entry.key] else { return entry }
                var kept = entry
                kept.label = cell.label
                kept.artLook = cell.artLook
                return kept
            }
        }
        guard !built.tiles.isEmpty else { dismiss(); return }
        commitBuilt(built, lookup: lookup)
    }

    /// Key→tile map that includes tiles inserted earlier in the same call.
    /// A `ModelContext` fetch sees pending (unsaved) inserts; the `allTiles`
    /// `@Query` only updates on the next view update, so it cannot be trusted
    /// after anything in this call has created a tile.
    private func currentTileLookup() -> [String: TileModel] {
        let tiles = (try? modelContext.fetch(FetchDescriptor<TileModel>())) ?? allTiles
        return Dictionary(tiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The preview's primary-page tiles as `TileEntry`s, in the preview's current
    /// order, dropping any whose key isn't a real tile. Reflects prune/reorder
    /// done in the Page Preview.
    private func previewTiles(_ result: GeneratedPageResult, lookup: [String: TileModel]) -> [TileEntry] {
        result.primaryPage.tiles.compactMap { g in
            guard lookup[g.key] != nil else { return nil }
            return TileEntry(key: g.key, link: g.link, isAudible: g.isAudible)
        }
    }

    /// Word tiles of `page` present in device vocab and not structural
    /// (page_link / navigation) — what a copy carries over.
    /// The shared "commit a built page" tail: uniquify the key against the scene,
    /// append the page, set home if empty, mint its nav link, save, notify, close.
    private func commitBuilt(_ built: CollectionSource.Built, lookup: [String: TileModel]) {
        let pageKey = uniquePageKey(built.baseKey)
        var pages = scene.pages
        let words = GeneratedPage(key: pageKey, tiles: built.tiles.map {
            GeneratedTile(key: $0.key, isAudible: $0.isAudible, link: $0.link)
        })
        pages.append(PageSpec(key: pageKey, tiles: leafTiles(words, lookup: lookup) ?? built.tiles))
        scene.pages = pages
        if scene.homePageKey.isEmpty { scene.homePageKey = pageKey }
        switch built.cover {
        case .data(let data):
            PageLink.mint(pageKey: pageKey, displayName: built.displayName, image: data,
                          context: modelContext, existing: lookup)
        case .key(let imageKey):
            PageLink.mint(pageKey: pageKey, displayName: built.displayName, imageKey: imageKey,
                          context: modelContext, existing: lookup)
        }
        AuthoringLog.created(.page, key: pageKey, in: modelContext)
        try? modelContext.save()
        onCreate(pageKey, [])
        dismiss()
    }

    /// A page key derived from `base`, made unique against the scene (`_2`, `_3`, …).
    private func uniquePageKey(_ base: String) -> String {
        var key = base
        var n = 2
        while scene.pages.contains(where: { $0.key == key }) { key = "\(base)_\(n)"; n += 1 }
        return key
    }

    private func copyableTiles(from page: PageSpec) -> [TileModel] {
        let lookup = Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return page.tiles.compactMap { entry in
            guard let t = lookup[entry.key],
                  !t.isStructuralChrome else { return nil }
            return t
        }
    }

    private func loadCopiedPage(from src: BlasterScene, page: PageSpec) {
        let tiles = copyableTiles(from: page)
        guard !tiles.isEmpty else {
            generationError = "That page has no copyable word tiles."
            return
        }
        cachedCopy = page
        cachedCopyFrom = src.name.isEmpty ? "another board" : src.name
        cachedCopyKeepsLabels = TilePickerView.sharesLanguage(src, scene)
        pageName = page.key
        let gen = tiles.map {
            GeneratedTile(key: $0.key, isAudible: true, link: "",
                          displayName: $0.displayName, wordClass: $0.wordClass)
        }
        preview = GeneratedPageResult(primaryPage: GeneratedPage(key: page.key, tiles: gen), subPages: [])
    }

    /// Preview every word of `classes` (vocabulary order) as a page. Accept
    /// resolves through `CollectionSource.wordClass` — same filtering, so the
    /// committed page matches the preview.
    private func loadClassQueryPage(_ classes: [String]) {
        let set = Set(classes)
        let tiles = allTiles.filter { set.contains($0.wordClass) }
        guard !tiles.isEmpty else {
            generationError = "No words in that class yet."
            return
        }
        cachedClassQuery = classes
        let name = classes.map(\.capitalized).joined(separator: " & ")
        pageName = name
        let gen = tiles.map {
            GeneratedTile(key: $0.key, isAudible: true, link: "",
                          displayName: $0.displayName, wordClass: $0.wordClass)
        }
        preview = GeneratedPageResult(primaryPage: GeneratedPage(key: name.lowercased(), tiles: gen),
                                      subPages: [])
    }

    private func loadPackPage(_ pack: VocabPack) {
        cachedPack = pack
        pageName = pack.displayName
        let tiles = pack.words.map {
            GeneratedTile(key: $0.key, isAudible: true, link: "",
                          displayName: $0.displayName, wordClass: $0.wordClass)
        }
        preview = GeneratedPageResult(primaryPage: GeneratedPage(key: pack.slug, tiles: tiles),
                                      subPages: [])
    }

    /// Cached AI example → preview the pack's words plus the projected demo word
    /// (rendered via bundled art / placeholder). Accept imports + adds the demo.
    private func loadCachedAIPage(_ ex: AIPageExample) {
        cachedAIExample = ex
        pageName = ex.name
        var tiles: [GeneratedTile] = []
        if let pack = PackCatalog.pack(id: ex.packId) {
            tiles = pack.words.map {
                GeneratedTile(key: $0.key, isAudible: true, link: "",
                              displayName: $0.displayName, wordClass: $0.wordClass)
            }
        }
        tiles.append(GeneratedTile(key: ex.demoKey, isAudible: true, link: "",
                                   displayName: ex.demoName, wordClass: ex.demoClass))
        preview = GeneratedPageResult(primaryPage: GeneratedPage(key: ex.name, tiles: tiles),
                                      subPages: [])
    }

    private func createEmptyPage(preSelectedKeys: Set<String>) {
        let key = normalizedPageKey(pageName)
        guard !key.isEmpty else { return }
        var pages = scene.pages
        pages.append(PageSpec(key: key, tiles: []))
        scene.pages = pages
        if scene.homePageKey.isEmpty { scene.homePageKey = key }
        PageLink.mint(pageKey: key,
                      displayName: pageName.trimmingCharacters(in: .whitespacesAndNewlines),
                      context: modelContext,
                      existing: Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }))
        onCreate(key, preSelectedKeys)
        dismiss()
    }

    private func normalizedPageKey(_ name: String) -> String {
        name
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "_")
    }
}

// MARK: - Page Preview View

/// The standard page preview: every way a page is made — AI, a pack, a copy,
/// a spreadsheet — shows it here, with its new words reviewed, before Accept.
struct PagePreviewView: View {
    @Binding var preview: GeneratedPageResult
    let pageName: String
    let allTiles: [TileModel]
    var apiKey: String = ""
    var previewImages: [String: Data] = [:]
    var provenance: String? = nil
    var allowEdit: Bool = true
    /// Lays a page out on the leaf template; nil, or a nil result, shows the
    /// page as a list.
    var placed: ((GeneratedPage) -> PageSpec?)? = nil
    let onAccept: () -> Void
    let onEdit: () -> Void
    /// Nil hides Retry: a spreadsheet has nothing to retry.
    let onRetry: (() -> Void)?
    var onRefine: (() -> Void)? = nil
    let onCancel: () -> Void
    /// Every section is laid out by `placed` and cannot be pruned: a sheet's
    /// cells have addresses, and removing one would move every later cell.
    var fixedLayout: Bool = false
    /// The navigation bar the pages will sit under, when not BlasterAI 60's —
    /// an import's own bar tab.
    var navBar: [TileEntry]? = nil
    /// Where that bar sits.
    var navBarPlacement: NavBarPlacement = .top

    @State private var selectedSection = 0  // 0 = primary, 1+ = sub-pages
    @State private var isSelecting = false
    // At-authoring moderation review of the proposed NEW words.
    @State private var review = NewWordReviewModel()

    private var tileLookup: [String: TileModel] {
        Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var allSections: [GeneratedPage] {
        [preview.primaryPage] + preview.subPages
    }

    /// Every proposed NEW word across all sections (key, display name) — the set
    /// the moderation review audits and gates Accept on.
    private var newWords: [(key: String, name: String)] {
        allSections.flatMap(\.tiles)
            .filter(\.isProposedNew)
            .compactMap { gt in gt.displayName.map { (gt.key, $0) } }
    }
    private var presentNewKeys: Set<String> { Set(newWords.map(\.key)) }

    /// Remove a NEW word from every section (a removed 🟡, or a 🔴 pruned on Accept).
    private func removeNewWord(_ key: String) {
        preview.primaryPage.tiles.removeAll { $0.key == key }
        for i in preview.subPages.indices { preview.subPages[i].tiles.removeAll { $0.key == key } }
    }

    /// Accept: drop the words the caregiver removed + untouched blocked, then hand off.
    private func acceptModerated() {
        for key in review.droppedKeys(present: presentNewKeys) { removeNewWord(key) }
        onAccept()
    }
    private var sectionIndex: Int { min(selectedSection, allSections.count - 1) }

    /// A section's strongest unresolved review state, for its tab: flagged
    /// words must be resolved to Accept, blocked ones will be left off.
    private func reviewMark(for section: GeneratedPage) -> (symbol: String, color: Color)? {
        let states = section.tiles.filter(\.isProposedNew).map { review.state(for: $0.key) }
        if states.contains(.flagged) { return ("flag.fill", .orange) }
        if states.contains(.blocked) { return ("xmark", .red) }
        return nil
    }
    private var currentTiles: [GeneratedTile] { allSections[sectionIndex].tiles }

    /// A proposed new word nobody gave a class — an imported bare `cat`.
    /// Only a word not yet in the vocabulary: a class chosen here travels on
    /// its `GeneratedTile` to Accept, which makes the word.
    private func isUnclassed(_ gt: GeneratedTile) -> Bool {
        gt.isProposedNew && tileLookup[gt.key] == nil
            && VocabularyClasses.isUnspecified(gt.wordClass ?? "")
    }

    /// Unclassed new words across every section, each once — the count the
    /// status line shows. Removed ones don't count: they won't be made.
    private var unclassedCount: Int {
        Set(allSections.flatMap(\.tiles).filter(isUnclassed).map(\.key))
            .filter { review.state(for: $0) != .removed }.count
    }

    /// Give a new word its class, on every section that shows it.
    private func setClass(_ wordClass: String, for key: String) {
        func retag(_ tiles: inout [GeneratedTile]) {
            for i in tiles.indices where tiles[i].key == key && tiles[i].isProposedNew {
                tiles[i].wordClass = wordClass
            }
        }
        retag(&preview.primaryPage.tiles)
        for i in preview.subPages.indices { retag(&preview.subPages[i].tiles) }
    }

    /// The current section's tiles as an editable `[TileEntry]` binding. Writes
    /// map the new order/membership back onto the section's `GeneratedTile`s by
    /// key (preserving each tile's full data), so the preview prunes/reorders in
    /// place and Accept builds from the edited result.
    private var currentSectionBinding: Binding<[TileEntry]> {
        Binding(
            get: { currentTiles.map { TileEntry(key: $0.key, link: $0.link, isAudible: $0.isAudible) } },
            set: { newEntries in
                let byKey = Dictionary(currentTiles.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
                let reordered = newEntries.compactMap { byKey[$0.key] }
                if sectionIndex == 0 { preview.primaryPage.tiles = reordered }
                else { preview.subPages[sectionIndex - 1].tiles = reordered }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if allSections.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(allSections.indices, id: \.self) { i in
                            Button { selectedSection = i } label: {
                                Text(i == 0 ? pageName : PageNaming.displayName(allSections[i].key))
                                    .font(.caption)
                                    .fontWeight(selectedSection == i ? .semibold : .regular)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule().fill(selectedSection == i
                                                       ? Color.accentColor
                                                       : Color.secondary.opacity(0.15))
                                    )
                                    .foregroundStyle(selectedSection == i ? .white : .primary)
                                    // Where the words still to review are: a page
                                    // other than the one showing says so.
                                    // A white light: words here have no class
                                        // yet. Nothing to resolve — a reminder.
                                    .overlay(alignment: .topLeading) {
                                        if allSections[i].tiles.contains(where: isUnclassed) {
                                            Circle().fill(.white)
                                                .frame(width: 9, height: 9)
                                                .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1))
                                                .shadow(color: .white.opacity(0.9), radius: 3)
                                                .offset(x: -2, y: -2)
                                                .accessibilityLabel("Has words without a class")
                                        }
                                    }
                                    .overlay(alignment: .topTrailing) {
                                        if let mark = reviewMark(for: allSections[i]) {
                                            Image(systemName: mark.symbol)
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(.white)
                                                .padding(3)
                                                .background(Circle().fill(mark.color))
                                                .offset(x: 6, y: -6)
                                                .accessibilityLabel("Has words to review")
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)   // room for a tab's review badge
                }
                .padding(.vertical, 2)
            } else {
                Text(pageName)
                    .font(.headline)
                    .padding(.top, 14)
                    .padding(.bottom, 8)
            }

            if let provenance {
                Text(provenance)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 4)
            }

            HStack {
                Text("\(currentTiles.count) tile\(currentTiles.count == 1 ? "" : "s")")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                if !currentTiles.isEmpty, !fixedLayout {
                    Button(isSelecting ? "Done" : "Select") { isSelecting.toggle() }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)

            // A templated page shows where each word will sit; Select switches
            // to the list to prune it, and the board re-lays out from the list.
            if !isSelecting, sectionIndex == 0 || fixedLayout, let board = placed?(allSections[sectionIndex]) {
                ScrollView {
                    // The bar's own tab previews as the bar, over an empty page.
                    if board.key == BlasterScene.rowPageKey {
                        TemplateBoardGrid(page: PageSpec(key: board.key, tiles: []),
                                          navBar: board.tiles, placement: navBarPlacement) { entry in boardCell(entry) }
                    } else {
                        TemplateBoardGrid(page: board, navBar: navBar,
                                          placement: navBarPlacement) { entry in boardCell(entry) }
                    }
                }
            } else {
                // Editable like the page editor (prune / reorder / bulk-delete before
                // Accept), minus the add-tile cell — you refine the generated set here.
                TileGridEditor(
                    tiles: currentSectionBinding,
                    isSelecting: $isSelecting,
                    wordClassOf: { key in tileLookup[key]?.wordClass ?? currentTiles.first { $0.key == key }?.wordClass },
                    minTile: 60,
                    maxTile: 76,
                    showAddCell: false,
                    cell: { entry in generatedCell(entry.key) }
                )
                .onChange(of: selectedSection) { _, _ in isSelecting = false }
            }

            Divider()

            NewWordReviewStatus(review: review, present: presentNewKeys, unclassed: unclassedCount)

            HStack(spacing: 10) {
                Button("Cancel", role: .destructive) { onCancel() }
                    .buttonStyle(.bordered)
                    .tint(.red)
                if let onRetry {
                    Button("Retry") { onRetry() }
                        .buttonStyle(.bordered)
                }
                if let onRefine {
                    Button("Refine") { onRefine() }
                        .buttonStyle(.bordered)
                        .tint(.accentColor)
                }
                Spacer()
                if allowEdit {
                    Button("Edit") { onEdit() }
                        .buttonStyle(.bordered)
                }
                Button("Accept") { acceptModerated() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!review.canAccept(present: presentNewKeys))
            }
            .padding()
        }
        // Moderation runs here, in the open — not silently at image-gen time.
        .task(id: presentNewKeys) { await review.analyze(newWords, apiKey: apiKey) }
        // The audit also suggests a class: a word that came without one takes
        // it, and its ? becomes a coloured tile with a green check — whose
        // menu still changes the class.
        .onChange(of: review.suggestedClasses) { _, suggested in
            for gt in allSections.flatMap(\.tiles) where isUnclassed(gt) {
                if let cls = suggested[gt.key] { setClass(cls, for: gt.key) }
            }
        }
    }

    /// One cell of the board: the page's own word, or a tile the template
    /// put there (the system row's folders). Never empty — an empty view
    /// would shift every later cell.
    @ViewBuilder
    private func boardCell(_ entry: TileEntry) -> some View {
        // Only a tile `generatedCell` can draw: a folder whose page-link tile
        // does not exist yet would draw nothing and shift every later cell.
        if currentTiles.contains(where: { $0.key == entry.key && (tileLookup[$0.key] != nil || $0.isProposedNew) }) {
            generatedCell(entry.key)
        } else if let tile = tileLookup[entry.key] {
            GeneratedTileCell(key: tile.bundleImage, displayName: tile.displayName,
                              wordClass: tile.wordClass, link: entry.link,
                              linkColor: entry.linkColor, isAudible: entry.isAudible)
        } else if !entry.link.isEmpty {
            // A folder whose page-link tile Accept will make.
            GeneratedTileCell(key: entry.key, displayName: SystemLinks.displayName(of: entry.link),
                              wordClass: PageLink.wordClass, link: entry.link)
        } else {
            Color.clear.aspectRatio(1, contentMode: .fit)
        }
    }

    /// Renders one preview tile by key — an existing tile via its art, or a
    /// proposed NEW word (flagged) via its declared display name / class.
    @ViewBuilder
    /// One preview tile.
    ///
    /// **The badge follows `isProposedNew`, not "does a TileModel exist yet".**
    /// Those are two different questions, and the badge used to answer the wrong
    /// one: it was drawn only in the branch for a word with no `TileModel`, while
    /// the audit and the flagged count key off `isProposedNew`.
    ///
    /// Importing a vocabulary pack is what makes them disagree, because it
    /// materializes every word as a `TileModel` up front. Add a page from that
    /// pack and its words are still proposed-new — audited, counted, gating
    /// Accept — but now they resolve in `tileLookup`, take the first branch, and
    /// no 🟡 is drawn anywhere. The status then reports a flagged tile the
    /// caregiver cannot find, and Accept stays disabled with nothing to act on.
    private func generatedCell(_ key: String) -> some View {
        Group {
            if let gt = currentTiles.first(where: { $0.key == key }) {
                if let tile = tileLookup[gt.key] {
                    GeneratedTileCell(key: tile.bundleImage, displayName: tile.displayName,
                                      wordClass: tile.wordClass, link: gt.link,
                                      imageData: previewImages[gt.key])
                        .overlay(alignment: .bottomTrailing) {
                            if gt.isProposedNew {
                                NewWordReviewBadge(key: gt.key, review: review)
                            }
                        }
                } else if let name = gt.displayName, let wc = gt.wordClass {
                    GeneratedTileCell(key: gt.key, displayName: name,
                                      wordClass: wc, link: gt.link, isNew: true,
                                      imageData: previewImages[gt.key])
                        .overlay(alignment: .bottomTrailing) {
                            // Moderation first: a flag must be settled. A word
                            // that passed offers its class: a ? while it has
                            // none (ignoring it is fine), the green check once
                            // it has one — still a menu, so a wrong pick can
                            // be changed before Accept.
                            if review.state(for: gt.key) == .approved {
                                classMenu(for: gt.key, name: name, current: wc,
                                          label: isUnclassed(gt)
                                              ? reviewBadgeIcon("questionmark.circle.fill", .purple)
                                              : reviewBadgeIcon("checkmark.circle.fill", .green))
                            } else {
                                NewWordReviewBadge(key: gt.key, review: review)
                            }
                        }
                }
            }
        }
    }

    /// The page editor's class badge, for a word not made yet: choosing sets
    /// the class it will be made with; Remove is the green check's own.
    private func classMenu(for key: String, name: String, current: String,
                           label: some View) -> some View {
        Menu {
            Section("Class of \u{201C}\(name)\u{201D}") {
                ForEach(VocabularyClasses.assignable) { cls in
                    Button { setClass(cls.name, for: key) } label: {
                        if cls.name == current { Label(cls.label, systemImage: "checkmark") }
                        else { Text(cls.label) }
                    }
                }
            }
            Button(role: .destructive) { review.remove(key) } label: { Label("Remove", systemImage: "trash") }
        } label: { label }
    }
}

// MARK: - Page Refine Sheet

/// Iteratively refine a previewed page with a natural-language instruction
/// ("add more sea creatures"). Mirrors the scene refine flow: keeps the current
/// tiles and applies only the change, then hands the refined result back so the
/// preview updates in place. Refine vs. Retry — Retry regenerates from scratch.
private struct PageRefineInputSheet: View {
    let pageName: String
    let currentTiles: [GeneratedTile]
    let allTiles: [TileModel]
    let apiKey: String
    let scenePages: [PageSpec]
    let homePageKey: String
    let onComplete: (GeneratedPageResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var instruction = ""
    @State private var isRefining = false
    @State private var error: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. add more sea creatures, remove the boat",
                              text: $instruction, axis: .vertical)
                        .lineLimit(2...5)
                        .disabled(isRefining)
                } header: {
                    Label("Refine with AI", systemImage: "wand.and.stars")
                } footer: {
                    Text("Describe one change. The AI keeps the current tiles and applies just this.")
                }
                if let error {
                    Section { Text(error).font(.caption).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Refine Page")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isRefining)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isRefining {
                        ProgressView()
                    } else {
                        Button("Refine") { run() }
                            .disabled(instruction.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }

    private func run() {
        let inst = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inst.isEmpty, !apiKey.isEmpty else { return }
        isRefining = true
        error = nil
        let service = PageGeneratorService(apiKey: apiKey)
        Task {
            do {
                let refined = try await service.refine(instruction: inst, pageName: pageName,
                                                       currentTiles: currentTiles, allTiles: allTiles,
                                                       scenePages: scenePages, homePageKey: homePageKey)
                await MainActor.run { onComplete(refined); dismiss() }
            } catch {
                await MainActor.run { self.error = OpenAIFailure.caregiverMessage(for: error); isRefining = false }
            }
        }
    }
}

// MARK: - Scene Refinement Sheet

/// Iteratively refine the active scene with a natural-language instruction
/// ("add a fish pond and a creek"). Refinement rewrites the scene's topical
/// layer and re-scaffolds the familiar core board around it (see
/// SceneRefinerService / SceneNavigation). The change is previewed before it is
/// applied in place.
private struct SceneRefinementSheet: View {
    let scene: BlasterScene
    let allTiles: [TileModel]
    let apiKey: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var instruction = ""
    @State private var isRefining = false
    @State private var errorMessage: String? = nil
    @State private var preview: GeneratedScene? = nil

    private var tileLookup: [String: TileModel] {
        Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }


    var body: some View {
        NavigationStack {
            if let preview {
                ScenePreviewView(
                    preview: preview,
                    allTiles: allTiles,
                    apiKey: apiKey,
                    onAccept: { apply($0) },
                    onCancel: { dismiss() }
                )
            } else {
                form
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Describe the change…", text: $instruction, axis: .vertical)
                    .lineLimit(3...6)
            } header: {
                Text("Refine \(scene.name.isEmpty ? "Board" : scene.name)")
            } footer: {
                Text("e.g. \u{201C}add a fish pond and a creek\u{201D} — this rewrites the words the board is about. Pages you added yourself are left alone.")
            }

            if let errorMessage {
                Section {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }

            Section {
                Button {
                    runRefine()
                } label: {
                    HStack {
                        if isRefining { ProgressView().padding(.trailing, 4) }
                        Text(isRefining ? "Refining\u{2026}" : "Refine")
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(instruction.trimmingCharacters(in: .whitespaces).isEmpty || apiKey.isEmpty || isRefining)
            }
        }
        .navigationTitle("Refine Board")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
    }

    private func runRefine() {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !apiKey.isEmpty else { return }
        isRefining = true
        errorMessage = nil
        let service = SceneRefinerService(apiKey: apiKey)
        let lookup = tileLookup
        let topical = SceneNavigation.topicalKeys(of: scene).map { key -> GeneratedTile in
            let tile = lookup[key]
            let isCaregiverWord = (tile?.isSystem == false)
            return GeneratedTile(key: key, isAudible: true, link: "",
                                 displayName: tile?.value,
                                 wordClass: isCaregiverWord ? tile?.wordClass : nil)
        }
        let tiles = allTiles
        Task {
            do {
                let result = try await service.refine(instruction: text, currentTopical: topical, allTiles: tiles)
                await MainActor.run { preview = result }
            } catch {
                await MainActor.run { errorMessage = OpenAIFailure.caregiverMessage(for: error) }
            }
            await MainActor.run { isRefining = false }
        }
    }

    private func apply(_ generated: GeneratedScene) {
        do {
            try SceneBuilder.update(scene, from: generated, tileLookup: tileLookup, context: modelContext)
            AuthoringLog.refined(.scene, key: scene.sceneID, instruction: instruction,
                                 in: modelContext)
            try? modelContext.save()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            preview = nil
        }
    }
}
