// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileGridView.swift
//  claudeBlast
//

import SwiftUI
import SwiftData
import AVFoundation
import UIKit
import os

private let promotedHitThreshold = 3

struct TileGridView: View {
    @Query(filter: #Predicate<BlasterScene> { $0.isActive })
    var activeScenes: [BlasterScene]
    /// Every scene, for the Caregiver Menu's scene switcher.
    @Query(sort: \BlasterScene.name) private var allScenes: [BlasterScene]
    /// BlasterAI 60, whose pages a `<system>:` link opens from any scene.
    @Query(filter: #Predicate<BlasterScene> { $0.isDefault })
    private var systemScenes: [BlasterScene]
    @Query(filter: #Predicate<BlasterScene> { $0.isTemplate })
    private var templateScenes: [BlasterScene]

    /// All vocabulary tiles. Used to resolve a TileEntry.key back to the
    /// underlying TileModel for display (image, label, wordClass).
    @Query(sort: \TileModel.key) private var allTiles: [TileModel]
    /// Installed kits, for their label tables (`KitLabels`).
    @Query private var installedKits: [Kit]
    private var kitLabels: KitLabels { KitLabels(kits: installedKits) }


    /// Built over every TileModel, reading a SwiftData property on each — so
    /// build it once per render and pass it down. Each cell used to read this
    /// property itself: 749 tiles × every cell on the board, on every render.
    /// The board stays alive under Admin, so every edit there re-rendered it.
    private var tileLookup: [String: TileModel] {
        let state = PerfSignposts.signposter.beginInterval(
            "board.tileLookup", "\(allTiles.count) tiles")
        defer { PerfSignposts.signposter.endInterval("board.tileLookup", state) }
        return Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @Environment(SentenceEngine.self) private var engine
    @Environment(NavigationCoordinator.self) private var coordinator
    @Environment(TileScriptRunner.self) private var scriptRunner
    @Environment(TileScriptRecorder.self) private var recorder
    @Environment(ChildProfileResolver.self) private var profileResolver
    @Environment(CaregiverMenuCoordinator.self) private var caregiverMenu
    @Environment(\.modelContext) private var modelContext
    @State private var showCaregiverMenu = false
    /// The caregiver rail's Edit menu, opened off the Edit button.
    @State private var showEditMenu = false
    /// The grid's tiles and the side rail on screen, for the tray to line up
    /// with. Measured on iPad only: the phone's tray is its own design.
    @State private var gridFrame: CGRect = .zero
    @State private var railFrame: CGRect?

    private var railAlignment: RailAlignment? {
        guard !isCompact, gridFrame.width > 0 else { return nil }
        return RailAlignment(grid: gridFrame, rail: railFrame)
    }
    @State private var currentDisplayPage: Int? = 0
    /// Set when the app, not the child, changes the screen, so the landscape
    /// pager's settle haptic only answers a swipe. See `showScreen(_:)`.
    @State private var quietSettle = false
    @AppStorage("tile_speech_enabled") private var tileSpeechEnabled: Bool = true
    /// The tile that most recently fired a press pulse — lifted above its grid
    /// neighbors (via cell zIndex) so the grow animation isn't clipped by the
    /// adjacent cell. LazyVGrid ignores zIndex set inside the cell's subtree, so
    /// it has to live on the cell view itself.
    @State private var lastTappedKey: String?
    /// Navigation keys from the path's first folder to the page showing; see
    /// `WayMark`. Worked out once per page, not once per tile.
    @State private var wayTrail: [String] = []
    @AppStorage(AppSettingsKey.demoMode) private var demoMode = false
    @AppStorage(AppSettingsKey.imageSet) private var imageSetRaw: String = ImageSetID.defaultSet.rawValue
    @Environment(TileImageResolver.self) private var imageResolver
    /// A scene switch the menu could not make, or made with a caveat — the same
    /// messages Admin › Scenes shows.
    @State private var sceneNotice: SceneNotice?
    @State private var showFindWord = false
    /// An empty My Topics, tapped in Setup mode: what it is and how to fill it.
    @State private var showTopicsHelp = false
    /// Set by the menu's Find Word row; the sheet opens once the popover is gone.
    /// The word Find Word went to. It breathes until any tap on the board.
    @State private var findHighlight: FindHighlight?

    struct FindHighlight: Equatable {
        let key: String
        let pageKey: String
        /// A fresh find of the same word still re-pages the grid to it.
        let token = UUID()
    }

    struct SceneNotice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// Defaults to what the old density stepper implied, until a layout is
    /// chosen. See `BoardLayout.current`.
    @AppStorage(AppSettingsKey.boardLayout) private var boardLayoutRaw: String =
        BoardLayout.current().rawValue
    @AppStorage(AppSettingsKey.honorSceneLayouts) private var honorSceneLayouts = true
    private var tileLook: TileLook { TileLook.current() }
    /// Child mode on a caregiver device. See `RailProfile`.
    @AppStorage(AppSettingsKey.railChildLock) private var railChildLock = false

    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.verticalSizeClass) private var vSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var compactOverlay: CompactOverlay = .none
    @State private var overlayEpoch: Int = 0

    /// The phone's portrait design: its own tray and a bottom rail.
    private var isCompact: Bool { hSizeClass == .compact && !isPhoneLandscape }
    /// A phone on its side — the only place the height is compact. It runs
    /// the iPad's landscape board scaled down: the 10×6 grid, the side rail,
    /// and the iPad's tray lined up over them (Mark 2026-10-29).
    private var isPhoneLandscape: Bool { vSizeClass == .compact }

    /// How a page change animates: not at all.
    ///
    /// It used to be a 0.3s crossfade with a 40pt push. On BlasterAI 60 the
    /// system row, Home and every same-cell word are identical on both pages,
    /// so the fade drew each of them twice, 80pt apart — the board juddered
    /// exactly where it was meant to stand still. Avaz swaps the page
    /// instantly, and so do we. The "you are here" folder marker and the
    /// changed words are the cue that the board moved. Every navigation the
    /// child or the Find sheet triggers goes through this one value, so a
    /// short fade (`.easeOut(duration: 0.12)`) is a one-line experiment.
    static let pageChange: Animation? = nil

    /// The reader's Dynamic Type multiplier, taken from the system rather than
    /// from a hand-written table of category → factor. Reading
    /// `dynamicTypeSize` as well is what makes SwiftUI re-run this when the
    /// setting changes; `UIFontMetrics` alone is a snapshot and would leave the
    /// grid at whatever scale it was built with.
    private var textScale: CGFloat {
        _ = dynamicTypeSize
        return UIFontMetrics.default.scaledValue(for: 100) / 100
    }

    /// Roughly what the compact tray's bubble can show before truncating.
    /// Deliberately a blunt character count: the exact threshold matters far
    /// less than not covering the board for a sentence the caregiver can
    /// already read.
    private static func isTooLongForTray(_ sentence: String) -> Bool {
        sentence.count > 60
    }

    enum CompactOverlay: Equatable {
        case none
        case sentence
    }

    /// Settings › Keyboard › Keyboard Button Opens.
    @AppStorage(AppSettingsKey.keyboardDefault) private var keyboardDefault = KeyboardLayout.qwerty.rawValue
    private var activeScene: BlasterScene? { activeScenes.first }

    /// What the rail's Keyboard opens (`KeyboardLayout.railTarget`).
    private var railKeyboard: KeyboardLayout {
        let preferred = KeyboardLayout(rawValue: keyboardDefault) ?? .qwerty
        return KeyboardLayout.railTarget(preferred: preferred,
                                         inBar: activeScene.map(BoardChrome.barKeyboards) ?? [])
    }
    private var systemScene: BlasterScene? { systemScenes.first }

    /// The board's levels and the templates it is built on (`TemplateChain`).
    private func levels(_ scene: BlasterScene) -> BoardLevels {
        BoardLevels(scene: scene, system: systemScene, templates: templateScenes)
    }

    /// All tile keys reachable anywhere in the active scene.
    private var sceneKeySet: Set<String> {
        guard let scene = activeScene else { return [] }
        return Set(scene.pages.flatMap { $0.tiles.map(\.key) })
    }

    /// key → wordClass for all tiles in the active scene (used for icon color coding).
    private var tileWordClass: [String: String] {
        guard let scene = activeScene else { return [:] }
        let lookup = tileLookup
        var result: [String: String] = [:]
        for page in scene.pages {
            for entry in page.tiles {
                result[entry.key] = lookup[entry.key]?.wordClass ?? ""
            }
        }
        return result
    }

    /// Warm the art of the pages this one opens, so the child's next tap
    /// lands on a drawn board rather than one filling in. Runs behind what is
    /// on screen (`TileImageResolver.prefetch`), and is capped well under the
    /// art cache, so it can never push out the page being looked at.
    private func prefetchLinkedArt() {
        guard let scene = activeScene, let page = currentPage else { return }
        let systemPages = levels(scene).systemPages
        var keys: [String] = []
        var seen = Set<String>()
        for link in page.tiles.map(\.link) where !link.isEmpty && seen.insert(link).inserted {
            guard let target = SystemLinks.page(forKey: link, scenePages: scene.visiblePages,
                                                systemPages: systemPages,
                                                mountedPages: { mountedScene($0)?.visiblePages })
            else { continue }
            keys += target.tiles.lazy.filter { !$0.isSpacer && !$0.isConcealed }.map(\.key).prefix(60)
            if keys.count >= Self.prefetchLimit { break }
        }
        imageResolver.prefetch(keys.prefix(Self.prefetchLimit))
    }

    private static let prefetchLimit = 180

    private var currentPage: PageSpec? {
        guard let scene = activeScene else { return nil }
        let key = coordinator.currentPageKey ?? scene.homePageKey
        // The board at its level: words above it draw as concealed cells.
        // A core-board page follows the same dial (`BoardLevels`).
        guard var page = SystemLinks.page(forKey: key, scenePages: scene.visiblePages,
                                          systemPages: levels(scene).systemPages,
                                          mountedPages: { mountedScene($0)?.visiblePages })
        else { return nil }
        // A link into a mounted scene that is gone (deleted, perhaps on
        // another device) is an empty cell, not a dead button.
        // The Me home with its rules applied: its own and every included Me
        // page's pinned tiles, Always items, and items for the page the child
        // came from, in its free cells (`MeScene.composeHome`).
        if let mounted = TileToken.scenePageKey(key), let me = mountedScene(mounted.sceneID),
           MeScene.isMeScene(me), mounted.page == me.homePageKey {
            let rowKeys = BoardChrome.inherits(scene)
                ? Set(BoardChrome.row(for: scene, level: chromeLevel(scene),
                                      inherited: levels(scene).inheritedNavBar).map(\.key)) : []
            page.tiles = MeScene.composeHome(
                page.tiles,
                layers: MeScene.layers(of: me, find: mountedScene),
                contextKey: meContextKey,
                systemIsActive: scene.isDefault,
                rowKeys: rowKeys,
                words: { sourceWords($0.link, board: scene) })
        }
        // And its My Topics lists the included pages' topics after its own.
        if let mounted = TileToken.scenePageKey(key), let me = mountedScene(mounted.sceneID),
           MeScene.isMeScene(me), mounted.page == MeScene.topicsPageKey {
            page.tiles = MeScene.composeTopics(layers: MeScene.layers(of: me, find: mountedScene))
        }
        page.tiles = page.tiles.map { entry in
            guard let id = TileToken.scenePageKey(entry.link)?.sceneID,
                  mountedScene(id) == nil else { return entry }
            var held = entry
            held.isConcealed = true
            return held
        }
        // Each cell carries the look it draws from: its own, else the page's,
        // else — on a mounted topic — the topic's board's. Cells left nil
        // follow this board (`TileImageResolver.look`).
        page.tiles = BoardLanguage.stamping(page.tiles, pageLook: page.artLook ?? mountedLook(key))
        // And speaks as the topic's board: its language and recorded voice.
        page.tiles = BoardLanguage.stampingSpeech(page.tiles, source: mountedSpeech(key))
        // And is labelled by that board's kits (docs/design-localization-packs.md).
        page.tiles = kitStamped(page.tiles, from: mountedOwner(key) ?? scene)
        return page
    }

    /// The board a mounted page belongs to, by page key; nil for this board's
    /// own pages and BlasterAI 60's.
    private func mountedOwner(_ key: String) -> BlasterScene? {
        guard let id = TileToken.scenePageKey(key)?.sceneID else { return nil }
        return mountedScene(id)
    }

    /// Cells with the kit labels of `board`. Cells already stamped (inlined
    /// words, labelled by their own source) keep theirs.
    private func kitStamped(_ tiles: [TileEntry], from board: BlasterScene) -> [TileEntry] {
        guard !board.kitIDs.isEmpty else { return tiles }
        let stamped = kitLabels.stamping(tiles, board: board)
        return zip(tiles, stamped).map { original, kit in original.kitLabel == nil ? kit : original }
    }

    /// Who a mounted board's page speaks as, by page key; nil for this
    /// board's own pages and BlasterAI 60's.
    private func mountedSpeech(_ key: String) -> SpeechSource? {
        guard let id = TileToken.scenePageKey(key)?.sceneID, let owner = mountedScene(id) else { return nil }
        return SpeechSource.of(language: owner.languageRaw, voice: owner.speakingVoice(kits: installedKits))
    }

    /// The look a mounted board's page brings, by page key; nil for this
    /// board's own pages and BlasterAI 60's.
    private func mountedLook(_ key: String) -> String? {
        guard let id = TileToken.scenePageKey(key)?.sceneID, let owner = mountedScene(id) else { return nil }
        return BoardLanguage.mountedLook(owner.languageRaw)
    }

    /// The words on a context item's source page, as the board shows it: a
    /// mounted scene's page, or a BlasterAI 60 page at the board's level.
    private func sourceWords(_ link: String, board: BlasterScene) -> [TileEntry] {
        // Stamped with their source's look, so an inlined word shows the
        // picture it has there.
        if let source = TileToken.scenePageKey(link) {
            guard let owner = mountedScene(source.sceneID),
                  let page = owner.visiblePages.first(where: { $0.key == source.page }) else { return [] }
            return kitStamped(BoardLanguage.stampingSpeech(
                BoardLanguage.stamping(page.tiles,
                                       pageLook: page.artLook ?? BoardLanguage.mountedLook(owner.languageRaw)),
                source: SpeechSource.of(language: owner.languageRaw, voice: owner.speakingVoice(kits: installedKits))), from: owner)
        }
        guard let systemKey = TileToken.systemPageKey(link) else { return [] }
        let pages = board.isDefault ? board.visiblePages
            : levels(board).systemPages
        guard let page = pages.first(where: { $0.key == systemKey }) else { return [] }
        return kitStamped(BoardLanguage.stamping(page.tiles, pageLook: page.artLook), from: board)
    }

    private var meContextKey: String? { MeScene.contextKey(inHistory: coordinator.navigationPath) }

    /// The active profile's Me scene if it exists yet. Never made here: this
    /// is read while the board draws.
    private var existingMe: BlasterScene? {
        guard let profile = profileResolver.active else { return nil }
        let id = MeScene.sceneID(forProfileID: profile.id)
        return allScenes.first { $0.sceneID == id }
    }

    /// The ♥ wears a dot when the page showing has topics waiting on Me.
    private func isRailBadged(_ item: RailItem) -> Bool {
        guard item == .me, let me = existingMe, let key = coordinator.currentPageKey,
              TileToken.scenePageKey(key) == nil else { return false }
        return MeScene.hasContextItems(forNavKey: key, systemIsActive: activeScene?.isDefault == true,
                                       layers: MeScene.layers(of: me, find: mountedScene))
    }

    /// My Topics has nothing in it, for the user or from an included page:
    /// its folder is dimmed, and does not open an empty page.
    private var isMyTopicsEmpty: Bool {
        guard let me = existingMe else { return true }
        return MeScene.composeTopics(layers: MeScene.layers(of: me, find: mountedScene))
            .allSatisfy(\.isEmptyCell)
    }

    /// The My Topics folder on a Me page, while it is empty.
    private func isEmptyTopicsFolder(_ entry: TileEntry) -> Bool {
        entry.link == MeScene.topicsPageKey && isMyTopicsEmpty
    }

    /// A scene a `<scene:ID>:` key names, which the board shows without
    /// activating it: the child's Me page and their topics.
    private func mountedScene(_ sceneID: String) -> BlasterScene? {
        allScenes.first { $0.sceneID == sceneID }
    }

    /// Scenes the caregiver can make the board. A Me page is mounted, never
    /// activated; a carried template is in the Scenes list's Templates in
    /// Use, not among the scenes, until it is added to them.
    private var switchableScenes: [BlasterScene] {
        allScenes.filter { !MeScene.isMeScene($0) && (!$0.isCarriedTemplate || $0.isActive) }
    }

    /// The active profile's Me page, made on first use.
    private func meScene() -> BlasterScene? {
        guard let profile = profileResolver.active else { return nil }
        let me = MeScene.ensure(profileID: profile.id, context: modelContext)
        MeScene.refresh(in: me, scenes: Dictionary(
            allScenes.filter { !$0.sceneID.isEmpty }.map { ($0.sceneID, $0) },
            uniquingKeysWith: { first, _ in first }), context: modelContext)
        return me
    }

    // MARK: - Tray

    /// The tray varies by interaction mode and width, and each variant takes a
    /// dozen closures. Inlining all three in `body` pushed the expression past
    /// what the Swift type-checker will solve — it gave up outright when the
    /// history parameters were removed. Splitting them is what keeps compile
    /// times sane, and each variant now reads on its own.
    @ViewBuilder
    private var trayForCurrentMode: some View {
        if engine.interactionMode == .singleWord {
            singleWordTray
        } else if isCompact {
            compactTray
        } else {
            padTray
        }
    }

    /// Classic AAC: a running FIFO strip of spoken words, no AI. One adaptive
    /// view for both form factors.
    private var singleWordTray: some View {
            SingleWordTrayView(
                onRemove: { index in engine.tapTile(at: index) },
                onClear: { engine.clearStrip() },
                railAlignment: railAlignment,
                height: isPhoneLandscape ? SingleWordTrayView.shortStripHeight : SingleWordTrayView.stripHeight
            )
            .padding(.top, isPhoneLandscape ? 2 : 8)
    }

    private var compactTray: some View {
            CompactTrayStrip(
                onTileTap: { index in engine.tapTile(at: index) },
                onGo: {
                    if recorder.state == .recording { recorder.recordPlay() }
                    engine.triggerGo()
                },
                onReplay: {
                    if recorder.state == .recording { recorder.recordReplay() }
                    engine.replay()
                },
                onCancelSingle: { engine.clearSelection() },
                onPlaySingle: { engine.playSingleTile() },
                onCommitActive: { engine.commitActiveAndStartNew() },
                onShowSentence: { showCompactOverlay(.sentence) },
                isSentenceShown: compactOverlay == .sentence,
            )
    }

    private var padTray: some View {
            SentenceTrayView(
                onTileTap: { index in
                    engine.tapTile(at: index)
                },
                onGo: {
                    if recorder.state == .recording {
                        recorder.recordPlay()
                    }
                    engine.triggerGo()
                },
                onReplay: {
                    if recorder.state == .recording {
                        recorder.recordReplay()
                    }
                    engine.replay()
                },
                onExpandSentence: { showCompactOverlay(.sentence) },
                isSentenceShown: compactOverlay == .sentence,
                onDismissActive: {
                    engine.clearSelection()
                },
                onCommitActive: {
                    engine.commitActiveAndStartNew()
                },
                onCancelSingle: {
                    engine.clearSelection()
                },
                onPlaySingle: {
                    engine.playSingleTile()
                },
                railAlignment: railAlignment
            )
            .padding(.top, isPhoneLandscape ? 2 : 8)
    }

    /// The board itself, or an empty state when no scene is active.
    @ViewBuilder
    private var gridContent: some View {
        if let page = currentPage {
            pagedGrid(for: page)
                // Keyed by page, so a page change is an insertion and a removal
                // — which is what gives the transition below something to
                // animate — and so no tile view is ever reused across pages.
                .id(page.key)
                // Only used if `pageChange` is ever an animation: a fade in
                // place, never a push, so unchanged cells cannot draw double.
                .transition(.opacity)
                .overlay(alignment: .top) {
                    compactOverlayContent
                }
        } else {
            noBoardState
        }
    }

    /// The board has nothing to draw — and the only way out is here.
    ///
    /// ## Why this needs its own escape hatch
    ///
    /// Every other route into Admin is a long-press on the Home cell, and the
    /// Home cell lives *inside* the grid. So the one state where the grid cannot
    /// render is exactly the state with no way to reach the settings that would
    /// fix it: activate a scene whose `homePageKey` names no page and the app is
    /// bricked until it is deleted and reinstalled. Reachable purely by
    /// authoring a scene by hand and getting the home page wrong.
    ///
    /// ## Two different nothings
    ///
    /// `currentPage` is nil when there is no active scene at all, and *also*
    /// when a scene is active but its home page does not resolve. The second is
    /// the far likelier one and the old copy — "No scene is currently active" —
    /// stated the opposite of what had happened, sending anyone reading it to
    /// look in the wrong place.
    @ViewBuilder
    private var noBoardState: some View {
        ContentUnavailableView {
            Label(activeScene == nil ? "No Active Board" : "This Board Has No Home Page",
                  systemImage: "questionmark.square")
        } description: {
            if let scene = activeScene {
                Text("“\(scene.name)” is active, but its home page (“\(scene.homePageKey)”) does not match any page in it. Set a home page, or activate another board.")
            } else {
                Text("No board is currently active. Activate one to show the board.")
            }
        } actions: {
            Button("Open Settings") { caregiverMenu.requested = .admin }
                .buttonStyle(.borderedProminent)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            trayForCurrentMode
            gridContent
        }
        .overlay(alignment: .bottom) {
            if scriptRunner.state == .idle {
                TileScriptRecordingOverlay()
            } else if !(demoMode && !scriptRunner.isStepping) {
                // Demo mode hides the playback pill on a straight Run for clean
                // screen recordings; stepping keeps it (you need the controls).
                TileScriptPlaybackOverlay()
            }
        }
        // The caregiver menu opens from a long-press on the rail's Home and is
        // anchored there (`ControlRail`). Admin is gated by AdminGate when
        // ContentView presents it; on a child's rail it is the only entry the
        // menu offers besides unlocking the caregiver's.
        .alert(item: $sceneNotice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message))
        }
        .sheet(isPresented: $showTopicsHelp) { MyTopicsHelpSheet() }
        .sheet(isPresented: $showFindWord) {
            if let scene = activeScene {
                FindWordSheet(scene: scene, lookup: tileLookup, levels: levels(scene)) { finding in
                    go(to: finding, in: scene)
                }
            }
        }
        // Any tap anywhere ends the highlight, and still does what it does —
        // a tap on the found word speaks it. Off when there is nothing to end.
        .simultaneousGesture(
            TapGesture().onEnded { findHighlight = nil },
            including: findHighlight == nil ? .subviews : .all
        )
        .onChange(of: engine.canReplay) { _, isReady in
            guard isCompact else { return }
            // Only auto-present the popover when the tray cannot show the
            // sentence itself.
            //
            // The compact tray already renders the sentence in its bubble, so
            // popping a duplicate over the board hid the top row — including
            // the Home cell, the one control whose whole value is being in the
            // same place every time. A caregiver reads the tray; the popover is
            // for the sentence too long to fit there, and stays available on tap.
            if isReady, engine.activeGroup.sentence.map({ Self.isTooLongForTray($0) }) == true {
                showCompactOverlay(.sentence)
            } else if !isReady, compactOverlay == .sentence {
                dismissCompactOverlay()
            }
        }
        .task(id: overlayEpoch) {
            // Auto-dismiss is NOT compact-only. It used to be, which meant the
            // popover — reachable on iPad by tapping the tray bubble — had no
            // timer, no tap-out, and one small × as its only exit. On an iPad
            // mini in portrait, where the bubble is small enough that a
            // caregiver actually taps it, that stuck.
            guard compactOverlay == .sentence else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) {
                if compactOverlay == .sentence { compactOverlay = .none }
            }
        }
        .task {
            BoardHaptics.prepare()
            coordinator.navigationPath = [activeScene?.homePageKey ?? "home"]
            coordinator.onPress = { [engine] from, to, linkKey in
                engine.logNavigation(from: from, to: to, linkKey: linkKey)
            }
        }
        .onChange(of: activeScene?.id) {
            coordinator.navigateHome(homePageKey: activeScene?.homePageKey ?? "home")
            showScreen(0)
            findHighlight = nil
            engine.clearSelection()
        }
        .onChange(of: activeScene?.pages.map(\.key)) { _, pageNames in
            // If the current page was deleted or renamed, navigate home
            guard let pageNames, let key = coordinator.currentPageKey else { return }
            // A system page belongs to BlasterAI 60, not to this scene.
            if TileToken.systemPageKey(key) == nil, TileToken.scenePageKey(key) == nil,
               !pageNames.contains(key) {
                coordinator.navigateHome(homePageKey: activeScene?.homePageKey ?? "")
                showScreen(0)
            }
        }
        .onChange(of: currentPage == nil) { _, gone in
            // The page showing went away or never resolved (a topic removed
            // while the child was on it, a link to a page nothing has): go
            // home rather than strand them on "This Scene Has No Home Page",
            // which is only true when home itself is missing.
            if gone, coordinator.currentPageKey != nil {
                coordinator.navigateHome(homePageKey: activeScene?.homePageKey ?? "home")
                showScreen(0)
            }
        }
        .onChange(of: currentPage?.tiles.map(\.key)) { _, _ in
            // Reset display page position when tile count changes significantly
            showScreen(0)
        }
        .onChange(of: coordinator.currentPageKey) { _, _ in
            // The lift belongs to the tap that caused it, and that tap is over.
            lastTappedKey = nil
            showScreen(0)
            engine.currentPageKey = identityPageKey
        }
        .onChange(of: identityPageKey, initial: true) { _, key in
            // The board tells the engine where the child is, so a press can be
            // stamped with the page it came from. Pushed rather than pulled:
            // navigation is a view concern, and this is the single fact the
            // engine needs out of it.
            engine.currentPageKey = key
            wayTrail = computeWayTrail()
            prefetchLinkedArt()
        }
    }

    /// The path line under the tray: `Home › Actions › Moving`.
    private static let pathLineHeight: CGFloat = 22

    /// Which rail this device shows. See `RailProfile`.
    private var railProfile: RailProfile {
        RailProfile.resolve(role: DeviceProfileStore.current(context: modelContext)?.role,
                            childLock: railChildLock)
    }

    /// A cell's height: the tile, and on the classic look its label beneath.
    private func cellHeight(_ spec: GridLayoutSpec) -> CGFloat {
        tileLook == .square ? spec.tileHeight ?? spec.tileSize : spec.tileSize + spec.labelHeight
    }

    /// The board: the path line, the system row, the page, and the rail.
    ///
    /// The rail is a column beside the grid in iPad landscape. Turned to
    /// portrait, and on iPhone, the same slots in the same order run along the
    /// bottom. The tile is sized for grid and rail together, so the rail's
    /// slots are tiles too.
    private func pagedGrid(for page: PageSpec) -> some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let isPhone = GridLayoutCalculator.isPhone(screenSize: GridLayoutCalculator.deviceScreenSize)
            let rail: RailPlacement = isLandscape && (!isPhone || isPhoneLandscape)
                ? .side
                : .bottom(slots: railProfile.slots.count, pairs: railProfile.hasPairs)
            // A phone on its side has no height to spare for the path line.
            let pathHeight = isPhoneLandscape ? 0 : Self.pathLineHeight
            let spec = GridLayoutCalculator.compute(
                screenSize: GridLayoutCalculator.deviceScreenSize,
                geo: CGSize(width: geo.size.width, height: geo.size.height - pathHeight),
                // The scene's declared grid on a matching device, else this
                // device's own. See `GridLayoutCalculator.liveLayout`.
                layout: GridLayoutCalculator.liveLayout(
                    designed: activeScene?.designedLayout,
                    isPhone: isPhone,
                    deviceLayout: BoardLayout(rawValue: boardLayoutRaw) ?? .standard,
                    honorSceneLayouts: honorSceneLayouts),
                textScale: textScale,
                look: tileLook,
                rail: rail
            )
            // Retired (hidden) and unreviewed (moderation-flagged) tiles never
            // render for the child — both stay invisible in running scenes until
            // the caregiver resolves them. A missing tile stays a no-op as before.
            let lookup = tileLookup
            // Row 1 is the system row on a scene that inherits it, the same on
            // every screen of every page; the rest of the grid is the page.
            let inherits = activeScene.map(BoardChrome.inherits) ?? false
            let contentRows = inherits ? max(1, spec.rows - 1) : spec.rows
            // Nothing is filtered out: a hidden word, a concealed placement and
            // a spacer all keep their cell and draw empty. Removing any of them
            // would reflow the board and move every word the child had learned.
            let visible = TileEntry.holdingHiddenCells(page.tiles) {
                lookup[$0]?.isHiddenFromChild == true
            }
            // Always at least one chunk, so an empty page still draws a board
            // with its rail — the rail's Home is the way into Admin. A grid
            // narrower than the scene's (a phone) shows the page in bands of
            // its columns, not re-wrapped: see `ColumnBands`.
            let chunkedTiles = ColumnBands.board(visible, designed: activeScene?.designedLayout?.grid,
                                                 cols: spec.cols, contentRows: contentRows,
                                                 inherits: inherits)
            let screen: (_ of: String) -> Int? = { key in
                chunkedTiles.firstIndex { $0.contains { $0.key == key } }
            }
            let cellH = cellHeight(spec)
            let contentHeight = CGFloat(contentRows) * cellH + CGFloat(contentRows - 1) * spec.verticalSpacing
            let isSide = rail == .side
            let gridPadding = isSide ? 0 : spec.horizontalPadding
            let gridWidth = CGFloat(spec.cols) * spec.tileSize + CGFloat(spec.cols - 1) * spec.horizontalSpacing
            // The bar sits where its owner puts it: across the top, as
            // BlasterAI 60 draws it, or under the page (`NavBarPlacement`).
            let barAtBottom = inherits && activeScene.map { levels($0).navBarPlacement == .bottom } == true
            let bar = Group {
                if inherits, let scene = activeScene {
                    chromeRow(kitStamped(BoardChrome.row(for: scene, level: chromeLevel(scene),
                                              underMountedPage: TileToken.scenePageKey(identityPageKey) != nil,
                                              inherited: levels(scene).inheritedNavBar), from: scene),
                              spec: spec, lookup: lookup, padding: gridPadding)
                }
            }
            let board = VStack(spacing: spec.verticalSpacing) {
                if !barAtBottom { bar }
                Group {
                    if let keyboard = keyboardLayout {
                        // A keyboard page draws its keys in place of cells.
                        KeyboardSurfaceView(layout: keyboard,
                                            size: CGSize(width: gridWidth, height: contentHeight),
                                            spacing: spec.horizontalSpacing,
                                            onSwitch: openKeyboard)
                            .padding(.horizontal, gridPadding)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if isLandscape {
                        landscapeTabView(chunks: chunkedTiles, spec: spec, lookup: lookup, padding: gridPadding)
                    } else {
                        portraitScrollView(chunks: chunkedTiles, pageHeight: contentHeight, spec: spec,
                                           lookup: lookup, padding: gridPadding)
                    }
                }
                .frame(height: contentHeight)
                if barAtBottom { bar }
            }
            .environment(\.tileAspect, spec.tileHeight.map { spec.tileSize / $0 } ?? 1)
            VStack(alignment: .leading, spacing: 0) {
                // On the grid's first column, with the tray's first chip.
                if pathHeight > 0 {
                    pathLine
                        .frame(height: pathHeight)
                        .padding(.horizontal, isSide ? 16 : max(16, gridPadding))
                }
                if isSide {
                    HStack(alignment: .top, spacing: 0) {
                        board.frame(width: gridWidth)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) }
                                action: { gridFrame = $0 }
                        // Spare width goes to the rail, as wider buttons,
                        // rather than to margins or a gap: an iPad mini's tiles
                        // are bound by its height, and centring its narrower
                        // grid left a band down each edge; a wide gap instead
                        // left one in the middle (Mark 2026-10-27).
                        Spacer(minLength: GridLayoutCalculator.railGap)
                            .frame(maxWidth: GridLayoutCalculator.railGap)
                        // Not on a phone, whose tiles already widen to take
                        // the spare width: its rail is one tile.
                        // Tools everywhere but iPad landscape, whose half slots
                        // are full touch targets (Mark 2026-10-29).
                        controlRail(spec: spec, cellHeight: cellH, vertical: true, compact: isPhone,
                                    width: isPhone ? spec.tileSize
                                        : max(spec.tileSize,
                                              geo.size.width - 32 - gridWidth - GridLayoutCalculator.railGap))
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) }
                                action: { railFrame = $0 }
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                } else {
                    board
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .global).insetBy(dx: gridPadding, dy: 0)
                        } action: { gridFrame = $0 }
                    Spacer(minLength: GridLayoutCalculator.railGap)
                    controlRail(spec: spec, cellHeight: cellH, vertical: false, compact: true)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 4)
                        // Not on disappear of the side rail: every page change
                        // rebuilds the board, and the old one leaves after the
                        // new one has measured.
                        .onAppear { railFrame = nil }
                }
            }
            .onChange(of: isLandscape) { _, _ in
                showScreen(0)
            }
            // Find Word: page to the screen holding the found word. A task, not
            // an onChange, so it runs after navigation has reset the grid to
            // its first screen rather than racing it.
            .task(id: findHighlight?.token) {
                // Matched by navigation key: a core-board page's own key is
                // `actions`, but the board reached it as `<system>:actions`.
                guard let target = findHighlight, target.pageKey == identityPageKey,
                      let chunk = screen(target.key) else { return }
                if currentDisplayPage != chunk {
                    withAnimation { showScreen(chunk) }
                }
            }
            .onChange(of: scriptRunner.tapPulseKey) { _, key in
                // During TileScript playback, page the grid to the display-chunk that
                // holds the just-tapped tile so the tap is visible even when it's off
                // the current page. (The script navigates to the tile's board page
                // first, so the tile is always somewhere on `page`.)
                guard let key, let chunk = screen(key) else { return }
                if currentDisplayPage != chunk {
                    withAnimation { showScreen(chunk) }
                }
            }
        }
    }

    /// The level the system row shows at: the board's own on BlasterAI 60,
    /// else the dial applied to the core board, as its pages are.
    private func chromeLevel(_ scene: BlasterScene) -> Int? {
        if scene.isDefault { return scene.effectiveRevealLevel }
        let board = levels(scene)
        return BoardLevels.clamp(board.level, to: board.chain?.revealLevelCount ?? 0)
    }

    /// Row 1: the system folders. On a grid narrower than the row (Large,
    /// Largest, iPhone) it scrolls sideways rather than wrapping onto the page.
    @ViewBuilder
    private func chromeRow(_ row: [TileEntry], spec: GridLayoutSpec,
                           lookup: [String: TileModel], padding: CGFloat) -> some View {
        let cells = HStack(spacing: spec.horizontalSpacing) {
            ForEach(row, id: \.key) { entry in
                tileCellView(for: entry, labelFontSize: spec.labelFontSize, lookup: lookup)
                    .frame(width: spec.tileSize, height: cellHeight(spec))
                    .id(entry.key)
            }
        }
        .scrollTargetLayout()
        if row.count > spec.cols {
            ScrollingChromeRow(keys: row.map(\.key), step: spec.tileSize + spec.horizontalSpacing,
                               nudge: scriptRunner.state == .idle) {
                cells.padding(.horizontal, padding)
            }
            .frame(height: cellHeight(spec))
        } else {
            cells
                .padding(.horizontal, padding)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Compact (iPhone) overlays

    @ViewBuilder
    private var compactOverlayContent: some View {
        switch compactOverlay {
        case .none:
            EmptyView()
        case .sentence:
            if let sentence = engine.activeGroup.sentence {
                GlassSentencePopover(
                    sentence: sentence,
                    onDismiss: { dismissCompactOverlay() }
                )
                .allowsHitTesting(true)
            }
        }
    }

    private func showCompactOverlay(_ kind: CompactOverlay) {
        withAnimation(.spring(duration: 0.35)) { compactOverlay = kind }
        overlayEpoch &+= 1
    }

    /// Move the grid to a screen of the page for a reason other than a swipe —
    /// navigation, a reset, Find Word — without the settle haptic, which would
    /// land on top of the bump or thump the navigation already gave.
    private func showScreen(_ index: Int) {
        if currentDisplayPage != index { quietSettle = true }
        currentDisplayPage = index
    }

    private func dismissCompactOverlay() {
        withAnimation(.easeOut(duration: 0.25)) { compactOverlay = .none }
    }

    /// Where the child is, in two parts: a chip naming the scene that owns the
    /// page — the board (⌂) or the Me page (♥), a topic on My Topics included
    /// — then the route to the page inside it: `⌂  Describe › How much`,
    /// `♥  My Topics › Farm Visit › Animals`.
    ///
    /// **Whose page, not how you got here** (Mark, 2026-11-01). Row 1 is on
    /// every page, so Actions pressed from the Me page is the board's Actions
    /// and the chip says ⌂. Back still retraces the history; Home clears it.
    @ViewBuilder
    private var pathLine: some View {
        if let scene = activeScene {
            let place = pathPlace(scene: scene)
            HStack(spacing: 8) {
                ownerChip(place.owner)
                Text(place.route.joined(separator: "  ›  "))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(place.accessibilityLabel)
        } else {
            Color.clear
        }
    }

    /// The scene a page belongs to, as the path line shows it.
    enum PathOwner: Equatable {
        /// The active board, and BlasterAI 60's pages reached from it.
        case board
        case me
        /// A mounted scene that is not on this child's My Topics.
        case topic(name: String)
    }

    struct PathPlace {
        let owner: PathOwner
        /// Pages from the owner's home to this one, the home left out.
        let route: [String]

        var accessibilityLabel: String {
            let ownerName: String
            switch owner {
            case .board: ownerName = "Home"
            case .me: ownerName = "Me"
            case .topic(let name): ownerName = name
            }
            return route.last.map { "You are on \($0), in \(ownerName)" } ?? "You are on " + ownerName
        }
    }

    private func pathPlace(scene: BlasterScene) -> PathPlace {
        let key = coordinator.currentPageKey ?? scene.homePageKey
        if let mounted = TileToken.scenePageKey(key) {
            guard let owner = mountedScene(mounted.sceneID) else { return PathPlace(owner: .board, route: []) }
            let route = Array(WordPlaces.trail(to: mounted.page, pages: kitLabels.titled(owner.visiblePages, board: owner),
                                               homeKey: owner.homePageKey).dropFirst())
            if MeScene.isMeScene(owner) { return PathPlace(owner: .me, route: route) }
            let me = profileResolver.active.flatMap {
                MeScene.find(profileID: $0.id, context: modelContext)
            }
            // A topic on this child's list is part of their Me page: the route
            // carries on from My Topics, so going in only ever adds a step.
            if me.map({ MeScene.contains(owner, in: $0) }) == true {
                return PathPlace(owner: .me, route: [MeScene.topicsFolderLabel, owner.name] + route)
            }
            return PathPlace(owner: .topic(name: owner.name), route: route)
        }
        if let systemKey = TileToken.systemPageKey(key), let system = systemScene {
            let board = levels(scene)
            return PathPlace(owner: .board, route: Array(WordPlaces.trail(
                to: systemKey, pages: kitLabels.titled(board.systemPages, board: scene), homeKey: board.systemHomePageKey ?? system.homePageKey,
                row: BoardChrome.rowPages(of: system)).dropFirst()))
        }
        return PathPlace(owner: .board, route: Array(WordPlaces.trail(
            to: key, pages: kitLabels.titled(scene.visiblePages, board: scene), homeKey: scene.homePageKey,
            row: BoardChrome.rowPages(of: scene)).dropFirst()))
    }

    /// The owner as a small pill, drawn unlike the route so it reads as
    /// "whose page" rather than as a step. The Me page is the rail's heart,
    /// never the child's name (Mark, 2026-10-31).
    private func ownerChip(_ owner: PathOwner) -> some View {
        let label: Text = {
            switch owner {
            case .board:
                return Text(Image(systemName: RailItem.home.systemImage))
            case .me:
                return Text(Image(systemName: RailItem.me.systemImage))
            case .topic(let name):
                return Text(name)
            }
        }()
        return label
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(.secondary.opacity(0.18)))
            .fixedSize()
    }

    @ViewBuilder
    private func landscapeTabView(chunks: [[TileEntry]], spec: GridLayoutSpec,
                                  lookup: [String: TileModel], padding: CGFloat) -> some View {
        // Fixed at the computed tile size, not flexible. At Auto the two are the
        // same width; at a row-stepped density the tile is sized by the height,
        // and flexible columns would stretch it back to fill the width — making
        // it taller than the rows it was sized for. The width a whole column
        // cannot use becomes a margin either side. See `GridLayoutCalculator`.
        let columns = Array(repeating: GridItem(.fixed(spec.tileSize), spacing: spec.horizontalSpacing),
                            count: spec.cols)
        TabView(selection: $currentDisplayPage) {
            ForEach(Array(chunks.enumerated()), id: \.offset) { index, tiles in
                LazyVGrid(columns: columns, spacing: spec.verticalSpacing) {
                    ForEach(tiles, id: \.key) { entry in
                        tileCellView(for: entry, labelFontSize: spec.labelFontSize, lookup: lookup)
                    }
                }
                .padding(.horizontal, padding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .tag(index as Int?)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .automatic))
        .onChange(of: currentDisplayPage) { _, _ in
            if quietSettle { quietSettle = false } else { BoardHaptics.play(.screenSettled) }
        }
    }

    @ViewBuilder
    private func portraitScrollView(chunks: [[TileEntry]], pageHeight: CGFloat, spec: GridLayoutSpec,
                                    lookup: [String: TileModel], padding: CGFloat) -> some View {
        // Fixed at the computed tile size, not flexible. At Auto the two are the
        // same width; at a row-stepped density the tile is sized by the height,
        // and flexible columns would stretch it back to fill the width — making
        // it taller than the rows it was sized for. The width a whole column
        // cannot use becomes a margin either side. See `GridLayoutCalculator`.
        let columns = Array(repeating: GridItem(.fixed(spec.tileSize), spacing: spec.horizontalSpacing),
                            count: spec.cols)
        ScrollView {
            // VStack (not Lazy) ensures all page frames are committed upfront,
            // giving scrollTargetBehavior(.paging) correct snap offsets and
            // preventing layout artifacts on pages beyond the first.
            VStack(spacing: 0) {
                ForEach(Array(chunks.enumerated()), id: \.offset) { index, tiles in
                    LazyVGrid(columns: columns, spacing: spec.verticalSpacing) {
                        ForEach(tiles, id: \.key) { entry in
                            tileCellView(for: entry, labelFontSize: spec.labelFontSize, lookup: lookup)
                        }
                    }
                    .padding(.horizontal, padding)
                    .frame(height: pageHeight, alignment: .top)
                    .id(index)
                }
            }
        }
        .scrollTargetBehavior(.paging)
        .scrollClipDisabled(false)
        .clipped()
        .scrollPosition(id: $currentDisplayPage)
        .onScrollPhaseChange { old, new in
            // A finger's scroll, not one the app animated (a Find Word jump,
            // a reset after navigating), which arrives as `.animating`.
            if (old == .interacting || old == .decelerating) && new == .idle {
                BoardHaptics.play(.screenSettled)
            }
        }
    }

    // MARK: - Rail

    /// - Parameter width: the side rail's width, when the grid leaves it more
    ///   than a tile.
    /// - Parameter compact: fold the level dial and Edit into Tools — see
    ///   `RailProfile.slots(compact:)`.
    private func controlRail(spec: GridLayoutSpec, cellHeight: CGFloat, vertical: Bool,
                             compact: Bool, width: CGFloat? = nil) -> some View {
        let slots = railProfile.slots(compact: compact)
        var size = vertical
            ? GridLayoutCalculator.sideRailSlot(spec, slots: slots.count, cellHeight: cellHeight)
            : CGSize(width: spec.railSlotWidth, height: spec.railSlot)
        if vertical, let width { size.width = width }
        return ControlRail(slots: slots, slot: size,
                           spacing: vertical ? spec.verticalSpacing : TileLayout.gap,
                           vertical: vertical,
                           isEnabled: isRailEnabled, isBadged: isRailBadged, action: railAction,
                           isMenuOpen: $showCaregiverMenu,
                           menu: { caregiverMenuContent },
                           isEditMenuOpen: $showEditMenu,
                           editMenu: { editMenuContent(withLevel: compact) },
                           level: railLevel,
                           keyboard: railKeyboard)
    }

    private func isRailEnabled(_ item: RailItem) -> Bool {
        switch item {
        case .home: coordinator.navigationPath.count > 1 || currentDisplayPage != 0
        case .back: coordinator.canGoBack
        case .me: profileResolver.active != nil
        case .keyboard, .search: activeScene != nil
        case .edit, .tools: activeScene != nil
        case .levels, .childMode: true
        }
    }

    private func railAction(_ item: RailItem) {
        switch item {
        case .home:
            guard isRailEnabled(.home) else { return }
            BoardHaptics.play(.home)
            withAnimation(Self.pageChange) { coordinator.navigateToRoot() }
            showScreen(0)
        case .back:
            if coordinator.canGoBack { BoardHaptics.play(.back) }
            withAnimation(Self.pageChange) { coordinator.goBack() }
            showScreen(0)
            // Recorded as `<back>`, which the runner replays as a Back.
            if recorder.state == .recording {
                recorder.recordNavigate(pageKey: NavigationCoordinator.backPageKey)
            }
        case .keyboard:
            // The keyboard chosen in Settings › Keyboard, or the next one when
            // the board's navigation bar already has it.
            let page = railKeyboard.pageKey
            let key = activeScene?.isDefault == true ? page : TileToken.systemLink(to: page)
            withAnimation(Self.pageChange) { coordinator.navigate(to: key, linkKey: page) }
            if recorder.state == .recording { recorder.recordNavigate(pageKey: key) }
        case .search:
            showFindWord = true
        case .edit, .tools:
            showEditMenu = true
        case .childMode:
            railChildLock = true
        case .me:
            guard let me = meScene() else { return }
            try? modelContext.save()
            let key = TileToken.sceneLink(me.sceneID, to: me.homePageKey)
            BoardHaptics.play(.openPage)
            withAnimation(Self.pageChange) { coordinator.navigate(to: key, linkKey: RailItem.me.rawValue) }
            showScreen(0)
            if recorder.state == .recording { recorder.recordNavigate(pageKey: key) }
        case .levels:
            break
        }
    }

    private static var keyboardPage: String { BoardChrome.keyboardPage }

    /// The page Edit would open: one of the active scene's own. On BlasterAI
    /// 60 that is its page too: the editor offers a copy to edit
    /// (`SystemSceneCopyOffer`) and opens the same page in it.
    /// A BlasterAI 60 page on another scene's board is editable too: the
    /// editor opens the scene's own copy of it, offering to make one first
    /// (copy-on-write, `RailPageEditor`).
    private var editablePageKey: String? {
        guard let scene = activeScene,
              TileToken.scenePageKey(identityPageKey) == nil else { return nil }
        if let systemKey = TileToken.systemPageKey(identityPageKey) {
            return scene.isDefault || !levels(scene).systemPages.contains(where: { $0.key == systemKey })
                ? nil : identityPageKey
        }
        return scene.page(withKey: identityPageKey) != nil ? identityPageKey : nil
    }

    /// The level dial, inline on the caregiver rail; nil when neither board
    /// has levels.
    private var railLevel: RailLevel? {
        guard let scene = activeScene else { return nil }
        let levels = levels(scene)
        guard levels.count > 0, let level = levels.level else { return nil }
        return RailLevel(level: level, count: levels.count) { next in
            levels.setLevel(next)
            try? modelContext.save()
        }
    }

    /// Page a tile is rendered on, used to scope its identity. Falls back the
    /// same way `currentPage` does so the two cannot disagree.
    /// The keyboard the page showing is, if it is one of BlasterAI 60's
    /// keyboard pages: `<system>:keyboard` from a board built on it, or
    /// `keyboard` on BlasterAI 60 itself. A scene's own page of that name is
    /// just a page.
    private var keyboardLayout: KeyboardLayout? {
        let key = identityPageKey
        guard TileToken.systemPageKey(key) != nil || activeScene?.isDefault == true else { return nil }
        return KeyboardLayout.forPage(key)
    }

    /// Open another keyboard page — the ABC or QWERTY key on a keyboard.
    private func openKeyboard(_ pageKey: String) {
        let key = activeScene?.isDefault == true ? pageKey : TileToken.systemLink(to: pageKey)
        withAnimation(Self.pageChange) { coordinator.navigate(to: key, linkKey: pageKey) }
        if recorder.state == .recording { recorder.recordNavigate(pageKey: key) }
    }

    private var identityPageKey: String {
        coordinator.currentPageKey ?? activeScene?.homePageKey ?? "home"
    }

    /// The hierarchy route to the page showing, as navigation keys, so a
    /// scene's `<system>:describe` matches BlasterAI 60's Describe.
    private func computeWayTrail() -> [String] {
        guard let scene = activeScene else { return [] }
        let key = identityPageKey
        if let mounted = TileToken.scenePageKey(key) {
            guard let scene = mountedScene(mounted.sceneID) else { return [key] }
            return WordPlaces.trailKeys(to: mounted.page, pages: scene.visiblePages,
                                        homeKey: scene.homePageKey)
                .map { TileToken.sceneLink(mounted.sceneID, to: $0) }
        }
        if let systemKey = TileToken.systemPageKey(key) {
            guard let system = systemScene else { return [key] }
            let board = levels(scene)
            return WordPlaces.trailKeys(to: systemKey, pages: board.systemPages,
                                        homeKey: board.systemHomePageKey ?? system.homePageKey,
                                        row: BoardChrome.rowPages(of: system))
                .map(TileToken.systemLink(to:))
        }
        return WordPlaces.trailKeys(to: key, pages: scene.visiblePages, homeKey: scene.homePageKey,
                                    row: BoardChrome.rowPages(of: scene))
    }

    /// Where a tap on `entry` would go, from the page showing.
    ///
    /// A folder on the scene's own row 1 belongs to the board, not to the
    /// page showing: its links resolve as Home's do, so a plain link opens a
    /// page of the scene even from a BlasterAI 60 page or a mounted one.
    private func destination(of entry: TileEntry) -> String {
        let isOwnRow = activeScene.flatMap(BoardChrome.ownRow(of:))?.tiles
            .contains { $0.key == entry.key && $0.link == entry.link } == true
        let from = isOwnRow ? (activeScene?.homePageKey ?? identityPageKey) : identityPageKey
        return entry.link.isEmpty ? "" : SystemLinks.destination(
            of: entry.link, fromPage: from,
            homePageKey: activeScene?.homePageKey ?? "home",
            systemHomePageKey: activeScene.flatMap { levels($0).systemHomePageKey } ?? systemScene?.homePageKey,
            systemIsActive: activeScene?.isDefault == true,
            shadowed: activeScene?.shadowedSystemKeys ?? [])
    }

    private func wayMark(for entry: TileEntry) -> WayMark? {
        guard !entry.link.isEmpty, !entry.isAudible else { return nil }
        let to = destination(of: entry)
        if to == identityPageKey && wayTrail.last == to { return .here }
        return wayTrail.dropLast().contains(to) ? .onTheWay : nil
    }

    @ViewBuilder
    private func tileCellView(for entry: TileEntry, labelFontSize: CGFloat,
                              lookup: [String: TileModel]) -> some View {
        if entry.isEmptyCell {
            // A concealed word and a spacer look identical to the child, and
            // should: both are "nothing is here". They differ only in what the
            // caregiver sees in the editor and in what the coverage report
            // counts — a concealed word is on the board but unavailable, and a
            // spacer was never a word at all.
            //
            // It keeps its full cell. That is the whole feature: the board does
            // not reflow, so every other word stays exactly where the child
            // learned it.
            EmptyCell()
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
        } else if let tile = lookup[entry.key] {
            TileView(
                tile: tile,
                link: entry.link,
                linkColor: entry.linkColor,
                isAudible: entry.isAudible,
                labelFontSize: labelFontSize,
                scriptPulseKey: scriptRunner.tapPulseKey,
                scriptPulseCount: scriptRunner.tapPulseCount,
                isHighlighted: isFindTarget(entry),
                wayMark: wayMark(for: entry),
                labelOverride: entry.shownLabel
            ) {
                lastTappedKey = entry.key
                handleTileTap(entry)
            }
            .environment(\.artLook, entry.artLook)
            .opacity(isEmptyTopicsFolder(entry) ? 0.4 : 1)
            // Lift the tile that just pulsed (live tap or scripted) above its
            // neighbors so the grow animation draws on top — not half-under the
            // cell to its right.
            .zIndex(lastTappedKey == entry.key || scriptRunner.tapPulseKey == entry.key
                    || isFindTarget(entry) ? 1 : 0)
            // Identity is scoped to the page, not just the tile key.
            //
            // `ForEach(tiles, id: \.key)` alone made a tile the *same view* on
            // every page it appeared on, so its `@State` survived navigation —
            // including a press animation still in flight. Tapping a link then
            // finished the bounce on the destination page, on the tile that
            // happens to share the link's key.
            //
            // That is not a rare coincidence: pages are built by wordClass
            // expansion, and a link tile is keyed for the class it opens, so
            // `people`, `social`, `actions`, `describe`, `drinks`, `places` and
            // `weather` all land on a page containing a tile of their own name.
            // Seven of the home board's links reproduce it.
            .id("\(identityPageKey)/\(entry.key)")
        }
    }

    // MARK: - Caregiver menu

    /// Is this device in a child's hands? Patient devices get a deliberately
    /// smaller caregiver menu — see `caregiverMenuContent`.
    private var isPatientDevice: Bool {
        DeviceProfileStore.current(context: modelContext)?.role == .patient
    }

    /// Compact menu shown in the Home-anchored popover.
    ///
    /// ## What appears depends on who is holding the device
    ///
    /// Two entries at most: the way back from Child mode (caregiver device
    /// only) and Settings. The quick actions that used to live here — mode,
    /// level, Find Word, scene and tile style — moved to the rail's Search and
    /// Edit/Tools, so nothing a caregiver uses daily hides behind a long press.
    ///
    /// TileScript used to be a third entry and is not any more — see the note at
    /// its former call site below.
    private var caregiverMenuContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Setup")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 4)
            // Only the way back from Child mode and the way into Settings
            // (Mark 2026-10-29). Mode, level, Find Word, scenes and tile style
            // all moved to the rail — Search, and Tools or Edit — so a long
            // press is never the only way to anything a caregiver uses daily.
            // TileScript is deliberately NOT here. It lives in Settings ->
            // Advanced -> TileScript, which is one door instead of two and is the
            // path that actually works: reached from this menu the runner is
            // presented outside the hierarchy that owns `TileScriptRunner`, so
            // it trapped on a missing environment object every time.
            //
            // Keeping the broken second route and injecting the environment into
            // it was the other option. One gated door to a developer tool is
            // worth more than two.
            // Child mode on a caregiver device: the way back to the caregiver's
            // rail, behind the same gate as Admin.
            if railChildLock && !isPatientDevice {
                caregiverMenuRow("Leave Talk Mode", systemImage: "lock.open.fill") {
                    showCaregiverMenu = false
                    caregiverMenu.requested = .unlockCaregiverRail
                }
                Divider()
            }
            caregiverMenuRow("Settings", systemImage: "gearshape") {
                showCaregiverMenu = false
                caregiverMenu.requested = .admin
            }
        }
        // Wide enough for a name and its value side by side. The popover sizes
        // to its content, so without a floor it changed width with the tile
        // style's name and squeezed the rows on a phone.
        .frame(minWidth: 320)
        .padding(.bottom, 8)
    }

    /// The quick actions are the caregiver's: not on a patient device, and not
    /// on a caregiver device in Child mode.
    /// The caregiver rail's Edit menu: what changes how this board looks and
    /// behaves, in one place, beside the button.
    /// - Parameter withLevel: the Tools menu, which carries the level dial the
    ///   compact rail has no room for.
    private func editMenuContent(withLevel: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(withLevel ? LocalizedStringKey("Tools") : "Edit")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 4)
            if withLevel, let level = railLevel {
                levelRow(level)
                Divider()
            }
            if switchableScenes.count > 1 {
                sceneSwitcher
                Divider()
            }
            tileStyleSwitcher
            Divider()
            trayModeSwitcher
            Divider()
            caregiverMenuRow("Edit This Page", systemImage: "square.and.pencil",
                             enabled: editablePageKey != nil) {
                showEditMenu = false
                if let key = editablePageKey { caregiverMenu.requested = .editPage(key) }
            }
            Divider()
            // Any page, BlasterAI 60's included: a recording belongs to the
            // word, so nothing on the board changes. Not a keyboard, whose
            // keys are not cells.
            caregiverMenuRow("Record This Page…", systemImage: "mic",
                             enabled: keyboardLayout == nil
                                && currentPage?.tiles.contains { !$0.isSpacer } == true) {
                showEditMenu = false
                caregiverMenu.requested = .recordPage(identityPageKey)
            }
            Divider()
            caregiverMenuRow("Edit This Board", systemImage: "square.grid.3x3",
                             enabled: activeScene != nil) {
                showEditMenu = false
                caregiverMenu.requested = .editScene
            }
            Divider()
            caregiverMenuRow("Settings", systemImage: "gearshape") {
                showEditMenu = false
                caregiverMenu.requested = .admin
            }
        }
        .frame(minWidth: 320)
        .padding(.bottom, 8)
    }

    /// Single words or AI sentences, and whether the tray's chips carry their
    /// pictures, for this device. Pictures follow the child's stage unless a
    /// caregiver picks otherwise (`TrayPictures`).
    private var trayModeSwitcher: some View {
        Menu {
            Button {
                if engine.interactionMode != .singleWord { toggleInteractionMode() }
            } label: {
                if engine.interactionMode == .singleWord {
                    Label("Single Words", systemImage: "checkmark")
                } else {
                    Text("Single Words")
                }
            }
            Button {
                if engine.interactionMode != .sentence { toggleInteractionMode() }
            } label: {
                if engine.interactionMode == .sentence {
                    Label("Sentences", systemImage: "checkmark")
                } else {
                    Text(engine.canGenerateSentences ? "Sentences" : "Sentences (needs an AI key)")
                }
            }
            .disabled(engine.interactionMode == .singleWord && !engine.canGenerateSentences)
            Section("Pictures") {
                ForEach(TrayPictures.allCases) { option in
                    Button {
                        engine.trayPictures = option
                    } label: {
                        let title = option == .auto
                            ? "\(option.title) (\(profileResolver.brownsStage.label))" : option.title
                        if engine.trayPictures == option {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }
        } label: {
            menuLabel("Message", value: engine.interactionMode == .singleWord ? Text("Single Words") : Text("Sentences"),
                      systemImage: "text.bubble")
        }
    }

    private func isFindTarget(_ entry: TileEntry) -> Bool {
        findHighlight?.key == entry.key && findHighlight?.pageKey == identityPageKey
    }

    /// Open the folders from home to the found word's page, as though tapped,
    /// and mark the word. See `NavigationCoordinator.show(path:homePageKey:)`.
    private func go(to finding: WordFinder.Finding, in scene: BlasterScene) {
        withAnimation(Self.pageChange) {
            coordinator.show(path: finding.path, homePageKey: scene.homePageKey)
        }
        findHighlight = FindHighlight(key: finding.key, pageKey: finding.pageKey)
    }

    /// The scenes, the active one checked. Picking one closes the menu: the
    /// board goes to the new scene's Home, so there is nothing left to compare.
    private var sceneSwitcher: some View {
        Menu {
            ForEach(switchableScenes) { scene in
                Button {
                    // Shared by the caregiver menu and the Edit menu.
                    showCaregiverMenu = false
                    showEditMenu = false
                    switchScene(to: scene)
                } label: {
                    if scene.isActive {
                        Label(scene.name, systemImage: "checkmark")
                    } else {
                        Text(scene.name)
                    }
                }
            }
        } label: {
            menuLabel("Board", value: activeScene.map { Text(verbatim: $0.name) } ?? Text("None"),
                      systemImage: "square.grid.3x3")
        }
    }

    /// Device-local, as in Admin › Device. The menu stays open after a pick,
    /// like the level control: the board redraws underneath, so a caregiver
    /// can try a style and look before choosing another.
    private var tileStyleSwitcher: some View {
        Menu {
            ForEach(ImageSetCatalog.selectable) { set in
                Button {
                    setTileStyle(set.id)
                } label: {
                    let name: LocalizedStringKey = set.isShippable ? LocalizedStringKey(set.displayName)
                        : "\(Text(LocalizedStringKey(set.displayName))) (incomplete)"
                    if set.id == imageResolver.activeSet {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        } label: {
            menuLabel("Tile Style", value: Text(LocalizedStringKey(imageResolver.activeSet.descriptor?.displayName ?? imageResolver.activeSet.rawValue)),
                      systemImage: "paintpalette")
        }
    }

    /// A menu row that names its setting and shows the current value, styled to
    /// match `caregiverMenuRow`.
    private func menuLabel(_ title: LocalizedStringKey, value: Text, systemImage: String) -> some View {
        HStack(spacing: 8) {
            // The setting's name never truncates; a long value does. "Tile
            // St…" beside a full "Playful 3D" was the wrong way round.
            Label(title, systemImage: systemImage)
                .fixedSize()
            Spacer(minLength: 12)
            value
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .font(.body)
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    /// The same activation Admin › Scenes uses, and the same messages: a scene
    /// that can't be the board is refused before anything changes.
    private func switchScene(to scene: BlasterScene) {
        guard !scene.isActive else { return }
        do {
            let outcome = try scene.activate(context: modelContext)
            try? modelContext.save()
            if let message = outcome.message {
                sceneNotice = SceneNotice(title: "Board Activated", message: message)
            }
        } catch {
            sceneNotice = SceneNotice(title: "Can't Use This Board",
                                      message: error.localizedDescription)
        }
    }

    /// Both halves, as onboarding learned: the stored preference, and the live
    /// resolver, which reads the preference only at launch.
    private func setTileStyle(_ id: ImageSetID) {
        let resolved = ImageSetID.resolved(id.rawValue)
        imageSetRaw = resolved.rawValue
        imageResolver.activeSet = resolved
    }

    /// The level dial at menu size: full-height − and + either side of it.
    private func levelRow(_ level: RailLevel) -> some View {
        HStack(spacing: 12) {
            Label("Level", systemImage: RailItem.levels.systemImage)
                .font(.body)
            Spacer()
            Stepper(value: Binding(get: { level.level }, set: { level.step($0) }),
                    in: 1...max(1, level.count)) {
                Text("\(level.level) of \(level.count)")
                    .font(.body.monospacedDigit())
            }
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func caregiverMenuRow(_ title: LocalizedStringKey, systemImage: String,
                                  enabled: Bool = true,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .foregroundStyle(enabled ? Color.primary : Color.secondary)
    }

    /// Flip **this device** to the other interaction mode. Wired to the
    /// "Switch to…" item in the caregiver menu (long-press Home), which only
    /// appears on caregiver devices.
    ///
    /// This writes `DeviceProfile.modeOverrideRaw`, which is device-local and
    /// never syncs, and it deliberately does **not** touch the child's Brown's
    /// Stage: a caregiver flipping modes for one session is describing that
    /// session, not the child's development. `requestMode` clears the override
    /// when the requested mode is what the stage already implies, so flipping
    /// back leaves the device simply following the profile again.
    ///
    /// Until 2026-08-24 this wrote `ChildProfile.interactionMode` — a synced
    /// field — so a situational flip on one iPad rewrote a clinical setting on
    /// every device the child's profile touched. Changing a child's stage is a
    /// deliberate act and lives in Admin → Now.
    private func toggleInteractionMode() {
        let target: InteractionMode =
            engine.interactionMode == .singleWord ? .sentence : .singleWord
        profileResolver.requestMode(target)
        engine.clearSelection()
        engine.clearStrip()
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }

    private func handleTileTap(_ entry: TileEntry) {
        if isEmptyTopicsFolder(entry) {
            if railProfile == .caregiver { showTopicsHelp = true }
            return
        }
        let key = entry.key
        guard let tile = tileLookup[key] else { return }
        // Resolve the symbolic "<home>" link to the active scene's homePageKey
        // at navigation time (Step J). Tiles store "<home>" literally so a
        // runtime change of homePageKey is honored without rebuilding pages.
        // A folder on a system page stays in the system scene.
        let resolvedLink = destination(of: entry)
        // An "audible nav tile" is a single gesture that both adds a tile to the active group
        // AND navigates. We treat it as such in recordings only when the tile key matches the
        // link key (the conventional case for nav tiles like <drinks isAudible=t/>).
        let isAudibleNavTile = entry.isAudible
            && !resolvedLink.isEmpty
            && resolvedLink == key

        if entry.isAudible {
            // Speak the word on tap. Always in single-word mode (the word IS the
            // communication); in sentence mode only when the preview is enabled.
            if tileSpeechEnabled || engine.interactionMode == .singleWord {
                engine.speakTile(entry.shownSays ?? tile.spoken(label: entry.label), key: tile.key,
                                 source: entry.speechSource)
            }
            // Universal: a grid tap adds, never deletes. The engine appends to
            // the FIFO strip (single-word, duplicates allowed) or to the active
            // group (sentence, no-op if the tile is already present). Removal is
            // a tray-chip tap.
            engine.addTile(tile, label: entry.shownLabel, says: entry.shownSays, source: entry.speechSource)
            if recorder.state == .recording {
                if isAudibleNavTile {
                    recorder.recordAudibleNavigate(pageKey: resolvedLink)
                } else {
                    recorder.recordTap(tileKey: key)
                }
            }
        }
        if !resolvedLink.isEmpty {
            BoardHaptics.play(.openPage)
            withAnimation(Self.pageChange) {
                coordinator.navigate(to: resolvedLink, linkKey: key)
            }
            if recorder.state == .recording {
                // Skip a separate navigate record if we already recorded an audible-nav for
                // this gesture (it covers both the tile and the navigation).
                if !isAudibleNavTile {
                    recorder.recordNavigate(pageKey: resolvedLink)
                }
            }
        }
    }
}

/// The system row on a grid narrower than its ten folders (iPhone, iPad
/// Large and Largest): it scrolls sideways, and has to say so. A chevron
/// stands on each edge that has more folders past it, and once a launch the
/// row slides to its end and back, so a child (or a parent) sees there is
/// more of it (Mark 2026-10-28). Not while a script runs: the slide would
/// land in its screenshots.
/// A cell with nothing in it, the shape of a tile — which on a phone on its
/// side is wider than tall (`tileAspect`).
private struct EmptyCell: View {
    @Environment(\.tileAspect) private var tileAspect
    var body: some View { Color.clear.aspectRatio(tileAspect, contentMode: .fit) }
}

private struct ScrollingChromeRow<Content: View>: View {
    let keys: [String]
    /// One folder's width with its gap: how far the row moves per folder.
    let step: CGFloat
    let nudge: Bool
    @ViewBuilder let content: () -> Content

    @State private var moreBefore = false
    @State private var moreAfter = true
    /// The first folder showing, for the tick as each one passes.
    @State private var leading = 0
    /// The launch nudge moves the row on its own; it should not tick.
    @State private var nudging = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                content()
            }
            // Folders land whole, one per tick, so the row can be counted:
            // *places* is so many ticks along (Mark 2026-10-30).
            .scrollTargetBehavior(.viewAligned)
            .onScrollGeometryChange(for: Int.self) { g in
                step > 0 ? Int((g.contentOffset.x / step).rounded()) : 0
            } action: { _, index in
                if index != leading, !nudging { BoardHaptics.play(.folderPassed) }
                leading = index
            }
            .onScrollGeometryChange(for: [Bool].self) { g in
                [g.contentOffset.x > 4,
                 g.contentOffset.x + g.containerSize.width < g.contentSize.width - 4]
            } action: { _, edges in
                withAnimation(.easeOut(duration: 0.2)) {
                    moreBefore = edges[0]
                    moreAfter = edges[1]
                }
            }
            .overlay(alignment: .leading) { chevron("chevron.left", shown: moreBefore) }
            .overlay(alignment: .trailing) { chevron("chevron.right", shown: moreAfter) }
            .task {
                guard nudge, !ChromeRowNudge.done, let first = keys.first, let last = keys.last else { return }
                ChromeRowNudge.done = true
                nudging = true
                defer { nudging = false }
                try? await Task.sleep(for: .milliseconds(800))
                withAnimation(.easeInOut(duration: 0.7)) { proxy.scrollTo(last, anchor: .trailing) }
                try? await Task.sleep(for: .milliseconds(1300))
                withAnimation(.easeInOut(duration: 0.7)) { proxy.scrollTo(first, anchor: .leading) }
                try? await Task.sleep(for: .milliseconds(800))
            }
        }
    }

    private func chevron(_ name: String, shown: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
            .background(.regularMaterial, in: Circle())
            .padding(.horizontal, 2)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Whether the scrolling system row has shown it scrolls since launch.
@MainActor private enum ChromeRowNudge {
    static var done = false
}

extension Array {
    /// Consecutive runs of `size`. The board pages with it, and so do the scene
    /// preview and the page editor, which have to break pages where it does.
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}

#Preview {
    TileGridView()
        .previewEnvironment()
}
