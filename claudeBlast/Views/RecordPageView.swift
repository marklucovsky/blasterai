// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  RecordPageView.swift
//  claudeBlast
//
//  Record This Page: a page's words in board order, which have a recording,
//  and the recording sheet going from one to the next. A recording belongs to
//  the word, so a page of BlasterAI 60 is recorded as it is, with no copy of
//  the board. docs/design-recorded-audio.md §14.
//

import SwiftUI
import SwiftData

/// The Tools menu's Record This Page: the page on the board, whichever board
/// it belongs to. A mounted topic's words are filed where that topic's board
/// speaks from.
struct RailPageRecorder: View {
    let pageKey: String
    @Query private var scenes: [BlasterScene]

    var body: some View {
        if let active = scenes.first(where: \.isActive), let page = page(on: active) {
            let owner = mounted(pageKey)
            RecordPageView(scene: owner ?? active, page: page,
                           look: owner.flatMap { BoardLanguage.mountedLook($0.languageRaw) })
        } else {
            ContentUnavailableView("Page not found", systemImage: "questionmark.folder")
        }
    }

    private func mounted(_ key: String) -> BlasterScene? {
        TileToken.scenePageKey(key).flatMap { link in scenes.first { $0.sceneID == link.sceneID } }
    }

    private func page(on active: BlasterScene) -> PageSpec? {
        let levels = BoardLevels(scene: active, system: scenes.first(where: \.isDefault),
                                 templates: scenes.filter(\.isTemplate))
        return SystemLinks.page(forKey: pageKey, scenePages: active.visiblePages,
                                systemPages: levels.systemPages,
                                mountedPages: { id in scenes.first { $0.sceneID == id }?.visiblePages })
    }
}

/// Every page a board opens, to record one: Record… on a board in the board
/// list. For BlasterAI 60 it is the way in that needs no copy and no change
/// of board.
struct RecordBoardView: View {
    let scene: BlasterScene
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(ChildProfileResolver.self) private var profileResolver
    @Query private var kits: [Kit]
    @Query private var takes: [TileAudioVariant]
    @State private var search = ""
    @State private var pages: [BoardPages.Page] = []
    @State private var saver = RecordingsSaver()

    init(scene: BlasterScene) {
        self.scene = scene
        let prefix = TileAudioVariant.takePrefix
        _takes = Query(filter: #Predicate { $0.voiceKey.starts(with: prefix) })
    }

    var body: some View {
        NavigationStack {
            let recorded = recordedKeys
            List {
                section("This Board\u{2019}s Pages", shown.filter(\.isOwn), recorded)
                section("Pages It Opens", shown.filter { !$0.isOwn }, recorded)
            }
            .searchable(text: $search, prompt: "Find a page")
            .navigationTitle("Record \(name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !takes.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { saver.saveBoard(scene, kits: kits, recordedVoice: profileResolver.recordedVoiceKey,
                                                 context: modelContext) } label: {
                            if saver.isWorking { ProgressView() } else { Image(systemName: "square.and.arrow.up") }
                        }
                        .disabled(saver.isWorking)
                        .accessibilityLabel("Save This Board\u{2019}s Recordings…")
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .savesRecordings(saver)
        }
        .task {
            guard pages.isEmpty else { return }
            let scenes = (try? modelContext.fetch(FetchDescriptor<BlasterScene>())) ?? []
            pages = BoardPages(scene, scenes: scenes).pages.filter { page in
                !page.isKeyboard && page.page.tiles.contains { !$0.isSpacer }
            }
        }
    }

    private var name: String { scene.isDefault ? BlasterScene.copyRoot(of: scene.name) : scene.name }

    private var shown: [BoardPages.Page] {
        search.isEmpty ? pages : pages.filter { $0.page.title.localizedStandardContains(search) }
    }

    /// Words playing a take, by where it was recorded for.
    private var recordedKeys: [String: Set<String>] {
        Dictionary(grouping: takes.filter(\.isInUse)) { "\($0.languageRaw)\u{1}\($0.voice)" }
            .mapValues { Set($0.map(\.tileKey)) }
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ pages: [BoardPages.Page],
                         _ recorded: [String: Set<String>]) -> some View {
        if !pages.isEmpty {
            Section(title) {
                ForEach(pages) { page in
                    NavigationLink {
                        RecordPageView(scene: page.owner, page: page.page, look: look(page), isPushed: true)
                    } label: {
                        LabeledContent(page.page.title) {
                            let count = count(page, recorded)
                            if count > 0 { Text("\(count) recorded") }
                        }
                    }
                }
            }
        }
    }

    private func count(_ page: BoardPages.Page, _ recorded: [String: Set<String>]) -> Int {
        guard !recorded.isEmpty else { return 0 }
        let home = RecordingVoice.on(page.owner, kits: kits, recordedVoice: profileResolver.recordedVoiceKey,
                                     context: modelContext)
        guard let keys = recorded["\(home.language)\u{1}\(home.voice)"] else { return 0 }
        return Set(page.page.tiles.map(\.key)).intersection(keys).count
    }

    private func look(_ page: BoardPages.Page) -> String? {
        page.owner === scene ? BoardLanguage.look(scene.languageRaw) : BoardLanguage.mountedLook(page.owner.languageRaw)
    }
}

extension RecordingsSaver {
    /// Everything recorded for a board, on every page it opens.
    func saveBoard(_ board: BlasterScene, kits: [Kit], recordedVoice: String, context: ModelContext) {
        let scenes = (try? context.fetch(FetchDescriptor<BlasterScene>())) ?? []
        save(BoardPages(board, scenes: scenes).recordings(kits: kits, recordedVoice: recordedVoice, context: context),
             title: "\(BlasterScene.copyRoot(of: board.name)) recordings")
    }
}

struct RecordPageView: View {
    let scene: BlasterScene
    /// As the board shows it: words above its level are concealed cells.
    let page: PageSpec
    /// The look the page's cells inherit when the page has none; nil follows
    /// the board in use.
    let look: String?
    /// `page` holds only the words picked in the page editor.
    let isSelection: Bool
    /// Opened from `RecordBoardView`, in its navigation.
    let isPushed: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(ChildProfileResolver.self) private var profileResolver
    @Environment(SentenceEngine.self) private var engine
    @Query private var kits: [Kit]
    @Query private var tiles: [TileModel]
    /// Every take in the board's language, so the marks follow a save.
    @Query private var takes: [TileAudioVariant]

    @State private var start: Start?
    /// The word whose takes are open.
    @State private var opened: String?
    @State private var isRestoring = false
    @State private var saver = RecordingsSaver()

    private struct Start: Identifiable {
        let id = UUID()
        let key: String
    }

    init(scene: BlasterScene, page: PageSpec, look: String?, isSelection: Bool = false,
         isPushed: Bool = false) {
        self.isSelection = isSelection
        self.isPushed = isPushed
        self.scene = scene
        self.page = page
        self.look = look
        let keys = page.tiles.filter { !$0.isSpacer }.map(\.key)
        _tiles = Query(filter: #Predicate { keys.contains($0.key) })
        let language = BoardLanguage.clipLanguage(scene.languageRaw)
        let prefix = TileAudioVariant.takePrefix
        _takes = Query(filter: #Predicate { $0.languageRaw == language && $0.voiceKey.starts(with: prefix) })
    }

    var body: some View {
        if isPushed { list } else { NavigationStack { list } }
    }

    private var list: some View {
        let words = PageWords(page: page, look: look, scene: scene, kits: kits, tiles: tiles,
                              isSelection: isSelection)
        let home = RecordingVoice.on(scene, kits: kits, recordedVoice: profileResolver.recordedVoiceKey,
                                     context: modelContext)
        let here = takes.filter { $0.voice == home.voice }
        let recorded = Set(here.filter(\.isInUse).map(\.tileKey))
        let kept = Set(here.map(\.tileKey))
        let done = words.order.recordedCount(recorded)
        let total = words.order.words.count
        let hasSpeech = engine.hasSpeech(in: scene.languageRaw)
        let keys = Set((words.order.words + words.order.others).map(\.key))
        let playing = keys.intersection(recorded), waiting = keys.intersection(kept).subtracting(recorded)

        return List {
            if total > 0 {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("\(done) of \(total) recorded")
                            .font(.headline.monospacedDigit())
                        ProgressView(value: Double(done), total: Double(total))
                            .accessibilityHidden(true)
                        if let next = words.order.start(recorded: recorded) {
                            Button { start = Start(key: next) } label: {
                                Text(done == 0 ? "Start Recording" : done == total ? "Record Again" : "Continue Recording")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                        }
                    }
                    .padding(.vertical, 6)
                } footer: {
                    Text(home.heard)
                }
                if !playing.isEmpty || !waiting.isEmpty {
                    Section {
                        if !playing.isEmpty {
                            Button("Use Original Sound for All") { isRestoring = true }
                                .confirmationDialog("Use the original sound for all of these words?",
                                                    isPresented: $isRestoring, titleVisibility: .visible) {
                                    Button("Use Original Sound") {
                                        TileAudioVariant.useOriginals(for: playing, language: home.language,
                                                                      voice: home.voice, context: modelContext)
                                        try? modelContext.save()
                                    }
                                } message: {
                                    Text("Every recording is kept.")
                                }
                        }
                        if !waiting.isEmpty {
                            Button("Use Recordings for All") {
                                TileAudioVariant.useTakes(for: waiting, language: home.language,
                                                          voice: home.voice, context: modelContext)
                                try? modelContext.save()
                            }
                        }
                    } footer: {
                        Text("Switching keeps every recording. Tap \u{22EF} on a word for its takes.")
                    }
                }
                Section("Words") {
                    ForEach(words.order.words, id: \.key) { row($0, words, recorded, kept, hasSpeech) }
                }
            }
            if !words.order.others.isEmpty {
                Section {
                    ForEach(words.order.others, id: \.key) { row($0, words, recorded, kept, hasSpeech) }
                } header: {
                    Text("Folders and Hidden Words")
                } footer: {
                    Text("Not counted. Tap one to record it.")
                }
            }
        }
        .navigationTitle(isSelection ? "Record Selected Words" : "Record \(page.title)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !takes.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { saveMenu(title: page.title) }
            }
            if !isPushed {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .savesRecordings(saver)
        .navigationDestination(item: $opened) { key in
            if let tile = words.lookup[key], let entry = words.entry(key) {
                WordSoundsView(tile: tile, word: words.shown(entry), spoken: words.spoken(entry), scene: scene)
            }
        }
        .sheet(item: $start) { start in
            PageRecordingSheet(scene: scene, words: words, home: home, takes: here, key: start.key)
        }
    }

    private func saveMenu(title: String) -> some View {
        Menu {
            let here = Set(page.tiles.map(\.key))
            if takes.contains(where: { here.contains($0.tileKey) }) {
                Button(isSelection ? "Save These Recordings…" : "Save This Page\u{2019}s Recordings…") {
                    let only = BoardPages.Page(id: page.key, page: page, owner: scene, isOwn: true)
                    saver.save(BoardPages.recordings(on: [only], board: scene, kits: kits,
                                                     recordedVoice: profileResolver.recordedVoiceKey,
                                                     context: modelContext),
                               title: "\(title) recordings")
                }
            }
            Button("Save This Board\u{2019}s Recordings…") {
                saver.saveBoard(scene, kits: kits, recordedVoice: profileResolver.recordedVoiceKey, context: modelContext)
            }
        } label: {
            if saver.isWorking { ProgressView() } else {
                Image(systemName: "square.and.arrow.up").accessibilityLabel("Save Recordings…")
            }
        }
        .menuOrder(.fixed)
        .disabled(saver.isWorking)
    }

    private func row(_ entry: TileEntry, _ words: PageWords, _ recorded: Set<String>, _ kept: Set<String>,
                     _ hasSpeech: Bool) -> some View {
        let word = words.shown(entry)
        let isRecorded = recorded.contains(entry.key)
        return HStack(spacing: 14) {
            Button { start = Start(key: entry.key) } label: {
                HStack(spacing: 12) {
                    words.picture(entry)
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(word).foregroundStyle(.primary)
                        // Not a Label: a List gives its icon a column.
                        HStack(spacing: 4) {
                            if isRecorded { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
                            Text(isRecorded ? "Recorded" : "Original")
                        }
                        .font(.caption)
                        .foregroundStyle(isRecorded ? Color.green : Color.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Records this word")
            if hasSpeech || playing(entry.key) != nil {
                Button {
                    if let clip = playing(entry.key) { engine.preview(clip.audioData) }
                    else { engine.previewSpeech(words.spoken(entry), key: entry.key, language: scene.languageRaw) }
                } label: {
                    Image(systemName: "play.circle").font(.title2)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Play \(word)")
            }
            // Takes of a BlasterAI 60 word have no Tile Settings to be chosen
            // or deleted in: that board is not edited.
            if kept.contains(entry.key) {
                Button { opened = entry.key } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Recordings of \(word)")
            }
        }
    }

    /// What the word plays on this board now; nil is speech.
    private func playing(_ key: String) -> TileAudioVariant? {
        TileAudioVariant.playing(for: key, language: BoardLanguage.clipLanguage(scene.languageRaw),
                                 voice: scene.speakingVoice(kits: kits),
                                 fallbackVoice: profileResolver.recordedVoiceKey, context: modelContext)
    }
}

/// The page's cells as the board shows them: kit labels and looks included.
private struct PageWords {
    let order: PageRecording
    let lookup: [String: TileModel]

    @MainActor
    init(page: PageSpec, look: String?, scene: BlasterScene, kits: [Kit], tiles: [TileModel],
         isSelection: Bool) {
        lookup = Dictionary(tiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let cells = BoardLanguage.stamping(page.tiles, pageLook: page.artLook ?? look)
        order = PageRecording(tiles: KitLabels(kits: kits).stamping(cells, board: scene), vocabulary: lookup,
                              isSelection: isSelection)
    }

    func entry(_ key: String) -> TileEntry? { (order.words + order.others).first { $0.key == key } }

    func shown(_ entry: TileEntry) -> String { lookup[entry.key]?.name(label: entry.shownLabel) ?? entry.key }

    func spoken(_ entry: TileEntry) -> String {
        entry.shownSays ?? lookup[entry.key]?.spoken(label: entry.shownLabel) ?? entry.key
    }

    func picture(_ entry: TileEntry) -> some View {
        TileImageView(key: entry.key, wordClass: lookup[entry.key]?.wordClass ?? "")
            .environment(\.artLook, entry.artLook)
    }
}

/// The recording sheet, one word after another without closing.
private struct PageRecordingSheet: View {
    let scene: BlasterScene
    let words: PageWords
    let home: RecordingVoice
    let takes: [TileAudioVariant]
    @State var key: String

    @Environment(\.modelContext) private var modelContext
    @Environment(SentenceEngine.self) private var engine

    var body: some View {
        if let entry = words.entry(key) {
            RecordClipSheet(word: words.shown(entry), heard: home.heard, steps: steps) { data, use in
                TileAudioVariant.addTake(tileKey: entry.key, language: home.language, voice: home.voice,
                                         audioData: data, use: use,
                                         author: DeviceProfileStore.authorName(context: modelContext),
                                         context: modelContext)
                try? modelContext.save()
            } picture: {
                words.picture(entry)
            }
            // A new word is a new sheet inside the one on screen.
            .id(key)
        }
    }

    private var steps: RecordSteps? {
        guard let position = words.order.position(of: key) else { return nil }
        let inUse = takes.filter(\.isInUse)
        let next = words.order.next(after: key, recorded: Set(inUse.map(\.tileKey)))
        let previous = words.order.previous(before: key)
        let current = inUse.filter { $0.tileKey == key }.max { $0.chosen < $1.chosen }
        return RecordSteps(
            position: position, total: words.order.words.count,
            back: previous.map { previous in { key = previous } },
            next: next.map { next in { key = next } },
            playCurrent: current.map { take in { engine.preview(take.audioData) } })
    }
}

/// A word's sounds on their own: the Sound section of Tile Settings.
private struct WordSoundsView: View {
    let tile: TileModel
    let word: String
    let spoken: String
    let scene: BlasterScene
    @State private var request: WordSoundRequest?

    var body: some View {
        Form {
            TileSoundSection(tile: tile, spoken: spoken, scene: scene, request: $request)
        }
        .navigationTitle(word)
        .navigationBarTitleDisplayMode(.inline)
        .wordSoundSheets($request, tile: tile, word: word, scene: scene)
    }
}
