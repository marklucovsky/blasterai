// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  SentenceEngine.swift
//  claudeBlast
//

import SwiftUI
import SwiftData
import os

@Observable
@MainActor
final class SentenceEngine {
    // MARK: - Published state

    /// The rightmost (in-progress or just-spoken) group. Always present, may be empty.
    private(set) var activeGroup: TileGroup = TileGroup()

    /// Newest-first rolling buffer of closed groups (newest at index 0). Capped by trayBufferSize.
    /// Closed groups, newest first. **Engine-internal**: it supplies the
    /// conversational context sent with each request and backs repetition
    /// detection. Nothing on the child surface reads it.
    ///
    /// It used to drive a history strip the child could tap to reopen an old
    /// utterance. That was removed because it was destructive rather than
    /// merely awkward: reopening a group *removed* it from the buffer, so
    /// abandoning the reopened group lost it entirely, and re-committing put it
    /// back at index 0 — a move-to-front stack, not a history. The immutable
    /// record a caregiver actually wants already exists as `LoggedUtterance`,
    /// surfaced in Admin → Activity Log.
    private(set) var groupHistory: [TileGroup] = []

    private(set) var isThinking: Bool = false
    private(set) var isWaiting: Bool = false
    /// True after the idle wait has elapsed AND the active group is not yet locked. Drives the
    /// play-button rainbow pulse — only nags the user when tiles have changed and a sentence
    /// hasn't been generated. Cleared when the user adds/removes a tile, taps Go, or generates.
    private(set) var isIdleNudge: Bool = false
    /// Fires `doneAttentionLead` seconds after the active group locks (post-Play). Resets on any
    /// tile add/remove or fresh Play, since those re-arm the idle timer task and reset the
    /// flag. The Done button drives its own escalating animation (blue → green → red, ramping
    /// in border / weight / shadow) internally once this flips true.
    private(set) var isDoneNudge: Bool = false
    private(set) var comparisonSentence: String?

    /// Single-word (classic AAC) mode only: the running FIFO strip of spoken
    /// words, oldest first. New words append on the right; once it exceeds
    /// `spokenStripCap` the oldest drops off the left. Duplicates are allowed —
    /// tapping `dad` twice yields `[dad, dad]`. Empty / unused in sentence mode.
    private(set) var spokenStrip: [TileSelection] = []
    /// Of the strip's typed sums, what Play has said (`SpokenSums`).
    private(set) var stripSpokenSums = SpokenSums()

    /// The word being typed on the keyboard, drawn red at the end of the
    /// message box until Space commits it. See the Typing extension.
    private(set) var typingDraft: String = ""
    /// Set while the numbers page's math helper is on screen: a tap on a
    /// said sum in the message box then replays its working there, as when
    /// it was first worked out (Mark, 2026-11-20). Nil elsewhere, where the
    /// tap just says the sum.
    @ObservationIgnored var mathReplayHandler: ((String) -> Void)?
    /// Which keyboard view set `mathReplayHandler`, so one going away clears
    /// only its own: the page a keyboard leaves disappears *after* the page
    /// it opens has appeared, and used to clear the new one's handler.
    @ObservationIgnored var mathReplayOwner: UUID?

    /// Hard cap on the FIFO strip so it can't grow unbounded; the view shows a
    /// rolling window and older words scroll off as new ones arrive.
    private let spokenStripCap = 20

    // MARK: - Backwards-compatible accessors

    /// The active group's tiles. Used by views built before the timeline refactor.
    var selectedTiles: [TileSelection] { activeGroup.tiles }

    /// The active group's generated sentence (or single-tile preview).
    var generatedSentence: String? { activeGroup.sentence }

    /// Called with the active group's generatedSentence just before the group is flushed to history
    /// or the engine is reset. Used by TileScriptRecorder to finalize the current row.
    var onWillClear: ((String?) -> Void)?

    /// Called when a real multi-tile sentence is generated (from cache or API, 2+ tiles).
    /// Single-tile display names do NOT trigger this.
    var onSentenceReady: ((String) -> Void)?

    var isSpeaking: Bool { speechSynthesizer.isSpeaking }

    // MARK: - Configuration

    private(set) var provider: any SentenceProvider
    var audioEnabled: Bool = true
    var voiceIdentifier: String = ""
    /// The active board's language (`BlasterScene.languageRaw`), set by the
    /// board view. Empty is English. A non-English board speaks with a voice
    /// for its language or not at all, and offers no AI sentences (§11).
    var boardLanguage: String = ""
    /// True on an English board, the only kind AI sentences run on.
    var boardIsEnglish: Bool { BoardLanguage.isEnglish(boardLanguage) }
    /// The active board's recorded voice (`BlasterScene.voiceKey`), set with
    /// `boardLanguage`. Its clips play first on this board's own pages.
    var boardVoice: String = ""
    /// The child's Recorded Voice (`ChildProfile.recordedVoiceKey`): played
    /// where a word's board names no voice of its own, or has no clip in it.
    var fallbackVoice: String { profileResolver?.recordedVoiceKey ?? "" }

    /// The language a word speaks in: its board's (`SpeechSource`), else the
    /// active board's. A word speaks as the board it came from.
    func language(of source: SpeechSource?) -> String { source?.language ?? boardLanguage }

    /// True when a word from another board is not English. Such a word is
    /// never sent for an AI sentence: the prompt, evals and moderation are
    /// English-side (`docs/localization-impact.md` §11).
    func isForeign(_ source: SpeechSource?) -> Bool {
        guard let language = source?.language else { return false }
        return !BoardLanguage.isEnglish(language)
    }

    /// The message is said as it stands, never sent for a sentence: it was
    /// typed, or holds a word from a board in another language.
    var activeGroupIsSaidAsIs: Bool {
        activeGroup.isTyped || activeGroup.tiles.contains { isForeign($0.source) }
    }
    var compareProviders: Bool = false

    /// Max tiles per group. Prefers the active `ChildProfile.maxSelectedTiles`
    /// when the resolver has resolved one; otherwise falls back to the
    /// device-wide `tile_cap_per_group` UserDefault for backward compat
    /// with installs that haven't completed onboarding yet.
    var maxTilesPerGroup: Int {
        if let resolver = profileResolver, resolver.active != nil {
            let cap = resolver.maxSelectedTiles
            return (2...8).contains(cap) ? cap : 4
        }
        let stored = UserDefaults.standard.integer(forKey: AppSettingsKey.tileCapPerGroup)
        return (2...8).contains(stored) ? stored : 4
    }

    /// When set (during scripted TileScript playback), overrides the active
    /// child's interaction mode for the demo's duration, so a script can declare
    /// which mode it demonstrates. The runner sets it on play and clears it on
    /// stop/finish — transient, no model mutation, so it auto-restores.
    var scriptedModeOverride: InteractionMode? = nil

    /// Active child's interaction mode (AI sentences vs. classic single words).
    /// Defaults to `.sentence` before the resolver is wired or pre-onboarding.
    /// The page the child is looking at, set by the board.
    ///
    /// Pushed down from `TileGridView` rather than pulled: the engine has no
    /// business knowing about navigation, and this is the one fact it needs from
    /// it — which page a press came from, stamped at the press. Empty until the
    /// board sets it, and empty is recorded honestly as "unknown" rather than
    /// guessed at.
    var currentPageKey: String = ""

    /// Record a press that changed page. See `LoggedNavigation`.
    func logNavigation(from: String, to: String, linkKey: String) {
        cacheManager?.logNavigation(fromPageKey: from, toPageKey: to, linkKey: linkKey,
                                    childID: profileResolver?.activeChildID)
    }

    var interactionMode: InteractionMode {
        // No usable key forces single-word, whatever the child's stage says.
        //
        // Not a preference being overridden — a stage the device cannot deliver.
        // Sentence mode with a dead key means every tap produces silence, and
        // with no key at all it would mean the mock inventing sentences nobody
        // asked for. Single-word is the honest behaviour in both cases, and it
        // is what a plain AAC device does.
        if !canGenerateSentences { return .singleWord }
        return scriptedModeOverride ?? (profileResolver?.interactionMode ?? .sentence)
    }

    /// Whether tray chips show their pictures: the device's `trayPictures`,
    /// which by default follows the child's stage (`BrownsStage.showsPicturesInTray`).
    ///
    /// Read through the engine because that is where the tray already looks for
    /// everything else about the active child, and one environment object in a
    /// hot view body beats two.
    var trayShowsPictures: Bool {
        switch trayPictures {
        case .pictures: return true
        case .words: return false
        case .auto: return profileResolver?.brownsStage.showsPicturesInTray ?? true
        }
    }

    /// The message box's pictures for whoever is talking: the active
    /// profile's setting, read and written through it. `auto` is the stage's
    /// answer. With no profile it is `auto` and a write goes nowhere.
    var trayPictures: TrayPictures {
        get { profileResolver?.active?.trayPictures ?? .auto }
        set { profileResolver?.active?.trayPictures = newValue }
    }

    /// Set when OpenAI rejects the key outright — revoked, expired, or out of
    /// credit.
    ///
    /// Distinct from an ordinary failure on purpose. A network blip is worth
    /// retrying on the next tap; a 401 is not, and retrying it forever is how a
    /// device ends up silently failing every generation with nothing said to
    /// anyone. This is the state that stops the retrying and says so.
    ///
    /// In memory rather than stored: the fix is usually a new key, and a stale
    /// flag surviving a relaunch would keep a working key in the doghouse. A
    /// dead key re-proves itself dead on the first tap after launch, which costs
    /// one request.
    private(set) var isKeyRejected = false

    /// True when there is no key and OpenAI is the chosen provider.
    ///
    /// Deliberately separate from "the provider happens to be the mock". Mock is
    /// a legitimate explicit choice — the eval harness and the load scripts run
    /// on it, and there sentence mode is exactly what is wanted. What must never
    /// happen is a caregiver removing their key and the child silently switching
    /// to invented sentences.
    var isMissingKey = false

    /// Set when the key is valid but the money behind it has run out — a project
    /// spend limit, or an account with no credit left.
    ///
    /// Separate from `isKeyRejected` because the two differ in every way that
    /// matters to the person reading about them. A revoked key is never coming
    /// back and needs a new one pasted in; an exhausted one is the same key,
    /// working again the moment the limit is raised or the month turns over. A
    /// caregiver told to "paste a new key" when the real answer is "add credit"
    /// goes looking for a problem that does not exist.
    ///
    /// In memory for the same reason as `isKeyRejected`: a stale flag surviving
    /// a relaunch would keep a topped-up key in the doghouse.
    private(set) var isQuotaExhausted = false

    /// Whether this device has permission to send words to OpenAI. See
    /// `AIConsent`.
    ///
    /// False until launch sets it from `AIConsent`, so an engine nobody
    /// configured never generates. The Mock provider makes no network call and
    /// is exempt — see `canGenerateSentences`. Changed only through
    /// `grantAIConsent` and `revokeAIConsent`, which keep it and the stored
    /// answer together.
    private(set) var hasAIConsent = false

    /// Set once at launch from the stored answer.
    func loadAIConsent(defaults: UserDefaults = .standard) {
        hasAIConsent = AIConsent.isGranted(defaults)
    }

    /// The caregiver accepted the disclosure: record it, and start using
    /// whatever key the device already holds — a dormant one, or the DEBUG
    /// environment key — without a relaunch.
    func grantAIConsent(defaults: UserDefaults = .standard) {
        grantAIConsent(defaults: defaults, key: OpenAIKeyVault.currentKey())
    }

    /// `key` is explicit here, not a defaulted parameter: a default-argument
    /// expression is nonisolated, and `currentKey()` is main-actor.
    func grantAIConsent(defaults: UserDefaults = .standard, key: String?) {
        AIConsent.accept(defaults)
        hasAIConsent = true
        if let key { adoptKey(key) }
    }

    /// Permission withdrawn. The key stays where it is, unused; the board
    /// drops to single words at once.
    func revokeAIConsent(defaults: UserDefaults = .standard) {
        AIConsent.revoke(defaults)
        hasAIConsent = false
        resetAll()
    }

    /// The key cannot currently generate, for any reason.
    ///
    /// Both states force single-word mode and both are cleared by a new key, so
    /// every site that cares only "can this device generate right now" reads
    /// this rather than remembering to check two flags. The distinction lives in
    /// the copy, not in the behaviour.
    var isKeyUnusable: Bool { isKeyRejected || isQuotaExhausted }

    /// Whether this device can actually produce a sentence right now.
    ///
    /// The one predicate behind the rule, so nothing can offer sentence mode
    /// that `interactionMode` will then silently refuse. That mismatch is what
    /// made the caregiver menu's "Switch to AI Sentences" a dead button on a
    /// keyless device: the tap set the override, `interactionMode` overrode it
    /// straight back, and nothing on screen changed or said why.
    ///
    /// Note it says nothing about the child's stage. A Stage I child on a device
    /// with a perfect key still speaks single words — that is a clinical fact,
    /// not a capability. This is only about whether the machinery works.
    ///
    /// Permission is part of "works": without it every OpenAI request is refused,
    /// so offering sentence mode would mean silence on every tap. Mock is exempt
    /// because it sends nothing anywhere — and is only reachable by choice, in
    /// a development build.
    var canGenerateSentences: Bool {
        // A board in another language never generates: the prompt, evals and
        // moderation are English-side (`docs/localization-impact.md` §11).
        boardIsEnglish
            && !isKeyUnusable && !isMissingKey && (hasAIConsent || provider is MockSentenceProvider)
    }

    /// Clear both refusal states — the caregiver has entered a different key.
    func clearKeyRejection() {
        isKeyRejected = false
        isQuotaExhausted = false
    }

    /// Whether a failure means *this key is finished* rather than *try again*.
    ///
    /// Static and pure so it can be tested without an engine, a network or a
    /// clock — the generation path that consumes it is private, and a test
    /// reaching into that would compile to nothing and silently pass (see the
    /// note in CLAUDE.md).
    ///
    /// Kept as a name for "the key is dead specifically", now that a 429 can
    /// also stop a device. `OpenAIFailure.classify` is the full picture and the
    /// thing to reach for; this asks one question of it.
    static func isKeyRejection(_ error: Error) -> Bool {
        OpenAIFailure.classify(error) == .rejected
    }

    /// Record a generation failure. Terminal ones latch; the rest are ignored.
    ///
    /// A capability refusal — a model this key may not call — deliberately does
    /// nothing here. The key is healthy, and the only model this path uses is
    /// the sentence model, so such a refusal means a misconfigured project
    /// rather than a finished key. Latching it would strand the device on a
    /// problem a caregiver cannot see or fix.
    func noteGenerationFailure(_ error: Error) {
        switch OpenAIFailure.classify(error) {
        case .rejected:
            isKeyRejected = true
            Self.logger.error("generate: key rejected — falling back to single-word")
        case .exhausted:
            isQuotaExhausted = true
            Self.logger.error("generate: key out of quota — falling back to single-word")
        case .capability(let model):
            Self.logger.error("generate: model unavailable to this key (\(model ?? "unnamed")) — not condemning the key")
        case .requestRefused, .transient:
            // Both are about this one request, not this key. Retrying is the
            // caller's business; the device stays exactly as it was.
            break
        }
    }

    /// Idle debounce before auto-generation; backed by AppStorage.
    var idleDebounceDuration: Duration {
        let ms = UserDefaults.standard.integer(forKey: AppSettingsKey.idleDebounceMs)
        let clamped = (500...5000).contains(ms) ? ms : 2500
        return .milliseconds(clamped)
    }

    /// Max number of closed groups retained in groupHistory; backed by AppStorage.
    var trayBufferSize: Int {
        let stored = UserDefaults.standard.integer(forKey: AppSettingsKey.trayBufferSize)
        return (50...500).contains(stored) ? stored : 100
    }

    /// Long idle timeout that auto-commits the active group to history (auto-Done). 0 disables.
    /// Default 30s if no value stored, clamped to 5s..2min when set.
    var autoDoneDuration: Duration {
        let ms = UserDefaults.standard.integer(forKey: AppSettingsKey.autoDoneMs)
        if ms == 0 { return .seconds(0) }
        let clamped = (5000...120000).contains(ms) ? ms : 30000
        return .milliseconds(clamped)
    }

    // MARK: - Dependencies

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "claudeBlast", category: "SentenceEngine")
    private var cacheManager: SentenceCacheManager?
    private let speechSynthesizer = SpeechSynthesizer()
    private let clipPlayer = ClipPlayer()
    /// The clip, or the clip-and-TTS strip, now playing. A new tap cancels it.
    private var playbackTask: Task<Void, Never>?
    /// Active-child resolver wired in `configure(modelContext:resolver:)`.
    /// `nil` until configured — `maxTilesPerGroup` and `speak()` handle that
    /// with UserDefaults fallbacks.
    private(set) var profileResolver: ChildProfileResolver?
    /// Where a typed word is looked up in the vocabulary (`TypedWords`).
    private var modelContext: ModelContext?

    // MARK: - Internal state

    /// The idle / auto-advance timeline (pulse → Done attention → auto-Done). Owns
    /// ONLY idle timing — never an in-flight request — so re-arming it can't cancel
    /// a generation. Paired with `generationTask` below; keeping them on separate
    /// handles is what removes the "cancelling the timer cancels the request" bug.
    private var idleTask: Task<Void, Never>?
    /// The in-flight sentence generation, if any. Cancelled only when a newer
    /// request supersedes it or the active group is cleared — never by idle timing.
    private var generationTask: Task<Void, Never>?

    /// Launch a generation, superseding any prior request and stopping idle timing.
    /// The generation's own completion re-arms the idle timers (via `generate`).
    private func launchGeneration(_ operation: @escaping () async -> Void) {
        idleTask?.cancel()
        generationTask?.cancel()
        generationTask = Task { await operation() }
    }
    /// Number of consecutive replays / repeats on the current active group.
    /// Resets when the user starts a new selection. Surfaced to the UI as
    /// the escalation counter next to the play button's replay badge.
    private(set) var repetitionCount: Int = 0
    private var lastTileKey: String?
    private let maxConversationHistory = 5

    /// Last N generated sentences fed back as conversational context to the model.
    private var conversationHistory: [String] {
        Array(
            groupHistory
                .compactMap { $0.sentence }
                .prefix(maxConversationHistory)
                .reversed()
        )
    }

    // MARK: - Init

    init(provider: any SentenceProvider) {
        self.provider = provider
    }

    /// Must be called after init to wire up SwiftData cache. Pass the shared
    /// `ChildProfileResolver` so the engine reads age, voice, and tile cap
    /// from the active child instead of UserDefaults.
    func configure(modelContext: ModelContext, profileResolver: ChildProfileResolver? = nil) {
        self.cacheManager = SentenceCacheManager(modelContext: modelContext)
        self.profileResolver = profileResolver
        self.modelContext = modelContext
    }

    // MARK: - Provider switching

    func switchProvider(_ newProvider: any SentenceProvider) {
        resetAll()
        provider = newProvider
    }

    /// Start using a key that has just been stored.
    ///
    /// Storing a key is not the same as using one, and the gap between them is
    /// invisible. The provider is chosen once at launch from whatever the vault
    /// held then, so a key written afterwards changes nothing until the app is
    /// relaunched: sentence mode turns on, sentences appear, and they come from
    /// `MockSentenceProvider` — invented, plausible, and nothing says so. On a
    /// child's communication device that is the worst possible way to be wrong.
    ///
    /// Found 2026-09-17 installing a verified key from a file tap. `AdminView`
    /// already did all of this through `applyProvider` on `.onChange(of:
    /// apiKey)`, which is why typing a key had always worked — the bug was that
    /// a second way to install one existed and had to remember the same three
    /// steps. Naming them here is what stops the third way getting it wrong.
    func adoptKey(_ key: String) {
        // A refusal belonged to the key being replaced, not to this one.
        clearKeyRejection()
        isMissingKey = false
        switchProvider(OpenAISentenceProvider(apiKey: key))
    }

    // MARK: - Tile management

    /// Add a tile in response to a grid tap.
    ///
    /// Single-word mode routes to the FIFO spoken strip (duplicates allowed).
    ///
    /// Sentence mode: a grid tap **adds, never deletes** (the universal rule —
    /// re-tapping a tile already in the group is a no-op; remove it by tapping
    /// its tray chip). If there's room under the cap the tile is appended; a
    /// locked group transitions to `.unlockedEditable` (its sentence is now
    /// stale) and the idle timers restart. At cap the tap is ignored.
    /// `label` is the placement's own name for the word (`TileEntry.label`),
    /// so the chip and the spoken word match the tile that was pressed.
    func addTile(_ tile: TileModel, label: String? = nil, says: String? = nil, source: SpeechSource? = nil) {
        // A grid tap resumes normal flow — clears any lingering edit-pause left by
        // a bubble long-press the caregiver dismissed without acting.
        caregiverEditing = false
        if interactionMode == .singleWord {
            appendSpokenWord(tile, label: label, says: says, source: source)
            return
        }

        var selection = TileSelection(from: tile, label: label, says: says)
        selection.source = source

        // Mash-to-escalate: re-tapping the MOST RECENT tile is the child turning
        // up the volume ("she really means chocolate"). Route it into the
        // escalation machinery instead of the old no-op — mashing the tile on the
        // grid now raises urgency, the same signal as repeatedly hitting Play/Done.
        if activeGroup.tiles.last?.key == selection.key {
            mashEscalate()
            return
        }

        // Universal: adds, never deletes. Re-tapping a present (non-last) tile is
        // a no-op (no toggle-off, no duplicate). Removal happens from the tray chip.
        if activeGroup.tiles.contains(where: { $0.key == selection.key }) { return }

        // A typed line is not held to the cap (`TileGroup.isTyped`).
        guard activeGroup.isTyped || activeGroup.tiles.count < maxTilesPerGroup else { return }

        // Locked → unlocked: the stale sentence will be cleared by scheduleGeneration().
        if activeGroup.state == .locked {
            activeGroup.state = .unlockedEditable
        }

        activeGroup.tiles.append(selection)
        // Recorded at the press, like a referrer. The page cannot be recovered
        // later: a sentence is routinely built across pages, and asking which
        // pages carry a word credits all of them.
        activeGroup.pageKeys.append(currentPageKey)
        refreshActiveSuppressed()   // re-detect a suppressed combo as it's rebuilt
        cacheManager?.logEvent(subjectType: "tile", subjectKey: tile.key, eventType: .selected)
        scheduleGeneration()
    }

    /// A grid tap on the most-recent tile — the "mash the tile harder" volume
    /// knob. A lone tile bumps its repeat count and re-speaks the word; a 2+ tile
    /// group generates if it hasn't locked yet, then escalates (rising urgency)
    /// on each further mash. Ignored while a generation is already in flight so
    /// rapid taps debounce naturally.
    private func mashEscalate() {
        guard !isThinking else { return }
        if activeGroup.tiles.count == 1 {
            // A lone tile has no sentence to escalate — a mash just re-speaks the
            // word ("say it again"). Do NOT populate the sentence bubble with the
            // raw word (that read as a bogus one-word "sentence").
            if let tile = activeGroup.tiles.first { speakTile(tile.value, key: tile.key, source: tile.source) }
        } else if canReplay {
            replay()
        } else if activeGroup.tiles.count >= 2 {
            triggerGo()
        }
    }

    // MARK: - Single-word (classic AAC) strip

    /// Append a spoken word to the FIFO strip (single-word mode). Duplicates are
    /// allowed; the oldest word drops off once the cap is exceeded. **Every
    /// press is logged as its own utterance**, mashes included, so the therapist
    /// activity log stays meaningful in this mode. Speech itself is driven by the
    /// grid tap (the view), so this is data-only and won't double-speak.
    private func appendSpokenWord(_ tile: TileModel, label: String? = nil, says: String? = nil,
                                  source: SpeechSource? = nil) {
        var selection = TileSelection(from: tile, label: label, says: says)
        selection.source = source

        // Mash-to-escalate: re-tapping the same word bumps a run count on the last
        // strip tile (surfaced as an escalation badge) instead of flooding the
        // strip with duplicates. The grid tap still speaks the word (view-driven),
        // so the child hears each insistent tap; the strip just stops growing.
        let isMash = spokenStrip.last?.key == selection.key
        if isMash {
            repetitionCount += 1
        } else {
            // A different word starts a fresh run — reset the escalation counter.
            repetitionCount = 0
            spokenStrip.append(selection)
            if spokenStrip.count > spokenStripCap {
                stripSpokenSums.dropFirst(spokenStrip.count - spokenStripCap)
                spokenStrip.removeFirst(spokenStrip.count - spokenStripCap)
            }
        }
        lastTileKey = selection.key
        cacheManager?.logEvent(subjectType: "tile", subjectKey: tile.key, eventType: .selected)

        // EVERY press is logged, mashes included.
        //
        // The mash used to return here, before the log. The strip not growing is
        // a deliberate child-surface choice and stays — but the log is a
        // different consumer, and pressing "bathroom" ten times is ten
        // communication acts however few chips the strip shows. Dropping nine of
        // them made a mash indistinguishable from a single calm press, which is
        // the opposite of what a therapist reading this needs to see.
        //
        // `repetitionCount` stays 0 on purpose. It means "this one utterance was
        // said again, louder" — an escalation *within* an act — and in
        // single-word mode there is no such act to escalate: the repeat is its
        // own press, already recorded as its own row. `ActivityGrouping.clusters`
        // is what surfaces the mash, as "bathroom ×10 within a minute", where the
        // span is doing the work the badge does in sentence mode.
        cacheManager?.logUtterance(
            tiles: [selection],
            sentence: selection.value,
            repetitionCount: 0,
            pageKeys: [currentPageKey],
            childID: profileResolver?.activeChildID
        )
    }

    /// Remove one word from the FIFO strip (tapping its chip in the strip).
    func removeStripWord(at index: Int) {
        guard spokenStrip.indices.contains(index) else { return }
        spokenStrip.remove(at: index)
        stripSpokenSums.remove(at: index)
        // Editing the strip ends the current escalation run.
        repetitionCount = 0
        lastTileKey = nil
    }

    /// Clear the entire spoken strip (the strip's ✕ button).
    func clearStrip() {
        spokenStrip.removeAll()
        stripSpokenSums = SpokenSums()
        typingDraft = ""
        repetitionCount = 0
        lastTileKey = nil
    }

    /// Remove the most recently added tile — the backspace control at Stage IV+.
    ///
    /// Routed through `removeTile(at:)` rather than popping the array, so a
    /// locked group still unlocks and a pending generation is still rescheduled.
    /// A backspace that skipped that would leave the tray showing a sentence
    /// built from a word that is no longer in it.
    func removeLastSelectedTile() {
        guard !activeGroup.tiles.isEmpty else { return }
        removeTile(at: activeGroup.tiles.count - 1)
    }

    /// Remove a tile from the active group.
    /// - From a locked group: transitions to .unlockedEditable; the stale sentence stays visible
    ///   until the next generation completes.
    /// - From an editable group: simply removes and reschedules generation.
    func removeTile(at index: Int) {
        guard activeGroup.tiles.indices.contains(index) else { return }

        let wasLocked = activeGroup.state == .locked
        activeGroup.tiles.remove(at: index)
        activeGroup.spokenSums.remove(at: index)
        refreshActiveSuppressed()   // combo changed → may no longer be suppressed

        if wasLocked {
            activeGroup.state = .unlockedEditable
        }

        if activeGroup.tiles.isEmpty {
            idleTask?.cancel()
            generationTask?.cancel()
            activeGroup.sentence = nil
            activeGroup.isTyped = false
            activeGroup.state = .building
            comparisonSentence = nil
            isThinking = false
            isWaiting = false
            isIdleNudge = false
            isDoneNudge = false
            stopPlayback()
        } else {
            scheduleGeneration()
        }
    }

    /// Explicit "Go" tap — generate immediately. The default path now (auto-generation on idle is
    /// disabled except at cap). No-op if there aren't enough tiles or the group is already locked.
    func triggerGo() {
        // A typed line is said as typed, never generated; so is a line with a
        // word from a board in another language.
        if activeGroupIsSaidAsIs {
            speakTypedLine()
            return
        }
        guard activeGroup.tiles.count >= 2 else { return }
        guard activeGroup.state != .locked else { return }
        // Already asked. `isThinking` only flips once the task runs, so a second
        // Play (or a grid mash) in that gap used to cancel this request and
        // re-launch it as a repeat: a stray ↻ badge and a cache-bypassing call.
        guard !isWaiting, !isThinking else { return }

        isWaiting = true
        isIdleNudge = false
        isDoneNudge = false

        let tilesSnapshot = activeGroup.tiles
        let repetition = updateRepetitionState(for: tilesSnapshot)
        launchGeneration { [weak self] in
            await self?.generate(tiles: tilesSnapshot, repetition: repetition)
        }
    }

    // MARK: - Caregiver refinement (refine / hand-type / suppress)

    /// True while the caregiver is interacting with the sentence bubble (long-press
    /// menu open, or a refine / hand-type sheet up). Pauses auto-advance so the
    /// idle pulse + auto-Done timeout can't clear the tray and lose the tiles or
    /// the original sentence a refine/hand-type depends on — or the text being typed.
    private var caregiverEditing = false

    /// Pause auto-advance (call when the bubble long-press / edit sheet opens).
    /// Only stops idle timing; an in-flight generation (`generationTask`) is
    /// untouched.
    func beginCaregiverEdit() {
        caregiverEditing = true
        idleTask?.cancel()
        isIdleNudge = false
        isDoneNudge = false
    }

    /// Resume auto-advance (call when the caregiver finishes / the sheet dismisses).
    /// `startIdleTimers` only touches `idleTask`, so this can no longer cancel an
    /// in-flight refine/un-suppress; and it self-guards on `isThinking`, so if a
    /// generation is running the timers simply re-arm when it completes.
    func endCaregiverEdit() {
        caregiverEditing = false
        startIdleTimers()
    }

    /// Refine: regenerate the active sentence with a caregiver `instruction`
    /// (e.g. "make it shorter", "she's asking, not telling") plus the sentence
    /// they're reacting to, so the model revises rather than blindly rerolls.
    /// Bypasses cache/override, and keeps the fresh result as a durable (pinned)
    /// accepted-refine override. An empty instruction is a plain try-again.
    func refineActive(instruction: String) {
        let tiles = activeGroup.tiles
        guard tiles.count >= 2 else { return }
        let original = activeGroup.sentence
        isThinking = true
        isIdleNudge = false
        isDoneNudge = false
        launchGeneration { [weak self] in
            await self?.generate(tiles: tiles, repetition: 0, refine: true,
                                 refineInstruction: instruction, originalSentence: original)
        }
    }

    /// Replace the active sentence with a caregiver-typed one and store it as a
    /// durable, authoritative override for this tile combination + child.
    func handTypeActive(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tiles = activeGroup.tiles
        guard !trimmed.isEmpty, !tiles.isEmpty else { return }
        cacheManager?.setHandTyped(tiles: tiles, stage: currentStage, sentence: trimmed,
                                   childID: profileResolver?.activeChildID)
        activeGroup.sentence = trimmed
        activeGroup.state = .locked
        onSentenceReady?(trimmed)
        speak(trimmed)
        startIdleTimers()
    }

    /// True when the active tile combination is a caregiver-suppressed (blocked)
    /// set — the tray shows a muted bubble that long-presses to un-suppress.
    /// CACHED: recomputed only on combo/override changes (`refreshActiveSuppressed`),
    /// never on render, so the tray view doesn't fetch SwiftData every frame.
    private(set) var activeIsSuppressed = false

    /// Recompute `activeIsSuppressed` from the current combo + override store.
    /// Called whenever the active tiles or their override state change.
    private func refreshActiveSuppressed() {
        activeIsSuppressed = !activeGroup.tiles.isEmpty
            && cacheManager?.overrideLookup(tiles: activeGroup.tiles,
                                            childID: profileResolver?.activeChildID)?.isSuppressed == true
    }

    /// Un-suppress the active combination: clear the block and regenerate a fresh
    /// sentence so the caregiver immediately sees it restored.
    func unsuppressActive() {
        let tiles = activeGroup.tiles
        guard !tiles.isEmpty else { return }
        cacheManager?.clearOverride(tiles: tiles, childID: profileResolver?.activeChildID)
        activeIsSuppressed = false
        isThinking = true
        isIdleNudge = false
        launchGeneration { [weak self] in
            await self?.generate(tiles: tiles, repetition: 0)
        }
    }

    /// Suppress the active tile combination: a HARD BLOCK — this set never speaks
    /// a generated sentence again (it shows the tiles only). Drops any matching
    /// history bubble so a suppressed set can't be replayed, and clears the active
    /// sentence. Reversible via a later refine/hand-type (or the admin manager).
    func suppressActive() {
        let tiles = activeGroup.tiles
        guard !tiles.isEmpty else { return }
        cacheManager?.setSuppressed(tiles: tiles, stage: currentStage,
                                    childID: profileResolver?.activeChildID)
        stopPlayback()
        let keys = Set(tiles.map(\.key))
        groupHistory.removeAll { Set($0.tiles.map(\.key)) == keys }
        activeGroup.sentence = nil
        activeGroup.state = .locked
        activeIsSuppressed = true
    }

    /// Clear the active group (no history change). Used by scene switching, the bubble's "×"
    /// dismiss, and speakPromoted's overwrite path. Fires onWillClear so script recording can
    /// finalize the row.
    func clearSelection() {
        onWillClear?(activeGroup.sentence)
        idleTask?.cancel()
        generationTask?.cancel()
        activeGroup = TileGroup()
        typingDraft = ""
        activeIsSuppressed = false
        comparisonSentence = nil
        isThinking = false
        isWaiting = false
        isIdleNudge = false
        isDoneNudge = false
        // Preserve repetitionCount and lastTileKey so escalation works across clear cycles
        // (e.g., TileScript rows). They reset naturally when a different combo is selected.
        stopPlayback()
    }

    /// Full reset: clear active group AND history AND escalation state.
    /// Used by AdminView "Reset session" and by switchProvider.
    func resetAll() {
        clearSelection()
        groupHistory.removeAll()
        spokenStrip.removeAll()
        stripSpokenSums = SpokenSums()
        repetitionCount = 0
        lastTileKey = nil
    }

    /// Admin-only: reset the visible session (active + history).
    func resetSession() {
        resetAll()
    }

    // MARK: - Replay

    var canReplay: Bool {
        // 2+ tiles only: a single word has no generated sentence to replay or
        // escalate, so a locked single-tile group stays in the cancel-✕ path
        // rather than showing Play + a stale escalation badge.
        activeGroup.state == .locked && activeGroup.sentence != nil
            && activeGroup.tiles.count >= 2 && !isThinking
    }

    /// Replay the active group's sentence using escalation (repetition increments, cache bypassed).
    /// Only valid when the active group is locked.
    func replay() {
        guard canReplay else { return }
        repetitionCount += 1
        let tilesSnapshot = activeGroup.tiles
        let repetition = repetitionCount
        // Set isThinking synchronously so external observers (notably TileScriptRunner.waitFor-
        // Sentence) can race-freely detect that generation is in flight. generate() will also set
        // it at its top; the redundant assignment is harmless.
        isThinking = true
        isIdleNudge = false
        launchGeneration { [weak self] in
            await self?.generate(tiles: tilesSnapshot, repetition: repetition)
        }
    }

    /// Speak the lone selected tile, counting repeats — the "mashing the
    /// chocolate tile when she really wants chocolate" volume knob applied to a
    /// single word. Wired to the repurposed Done-slot control when one tile is
    /// active. It only ever says the *raw word*: a single tile is never run
    /// through the sentence model. Generating from one word produced odd,
    /// context-bled results (escalating "sick", clearing, then playing "down"
    /// yielded "I feel sick down"), and a single word should stay literal.
    /// Repeated presses bump the count (surfaced as the button's badge — the
    /// visible "how insistent" signal; prosody escalation is a later step) and
    /// re-arm the idle timers so the mashed tile stays alive.
    func playSingleTile() {
        guard activeGroup.tiles.count == 1, let tile = activeGroup.tiles.first else { return }
        // Bump the repeat count for the badge; a different tile resets it.
        _ = updateRepetitionState(for: activeGroup.tiles)
        // Lock with the word as its own "sentence" so the badge gating
        // (locked → show count) distinguishes a played tile from a freshly
        // selected one. Single tiles never flush to history (see
        // flushActiveToHistory), so this is display-only.
        activeGroup.sentence = tile.value
        activeGroup.state = .locked
        isIdleNudge = false
        if activeGroup.isTyped {
            // A sum said here is said: the next Play says only what follows.
            if tile.isMath, activeGroup.spokenSums.count == 0 { markSpoken(from: 0) }
            speak(SpeechNormalizer.line(tile.value))
        } else {
            speak(tile.value, key: tile.key, source: tile.source)
        }
        startIdleTimers()
    }

    // MARK: - Idle timer (no-op shim)

    /// Retained for callers that used to cancel the 30s idle clear. The idle clear is gone in
    /// the timeline model, so this is now a no-op. Kept to avoid touching every call site.
    func cancelIdleTimer() {
        // Intentionally no-op.
    }

    // MARK: - Flush

    /// Move the active group into history (newest-first) and reset the active slot.
    /// By default only flushes groups that produced a sentence — empty or in-flight groups are
    /// discarded. Pass `allowWithoutSentence: true` (used by the tray's explicit clear/Done
    /// button) to commit a partially-built group; the spelled-out tile values are stored as the
    /// sentence so the history chip and conversation context both have text to show.
    private func flushActiveToHistory(allowWithoutSentence: Bool = false) {
        onWillClear?(activeGroup.sentence)
        idleTask?.cancel()
        generationTask?.cancel()
        isIdleNudge = false
        isDoneNudge = false

        // 2+ tiles only. A single tile is ephemeral (spoken on tap; the ✕ /
        // auto-clear discard it) and must never land in history — otherwise a
        // recalled single word reopens as a locked group and loses its
        // cancel-✕ behavior. Empty groups are likewise never flushed. A
        // suppressed combination is a hard block and must never enter history.
        // `activeIsSuppressed` is kept current on every tile/override change, so
        // read the cached flag rather than re-fetching the override store here.
        let shouldFlush = activeGroup.tiles.count >= 2 && !activeIsSuppressed
            && (activeGroup.sentence != nil || allowWithoutSentence)

        if shouldFlush {
            var finalized = activeGroup
            finalized.state = .locked
            if finalized.sentence == nil {
                finalized.sentence = activeGroup.tiles.map(\.value).joined(separator: " ")
            }
            // Stamp the live escalation depth onto the group. The engine tracks
            // escalation in `self.repetitionCount` (bumped on each replay); the
            // TileGroup's own field is otherwise never updated, so without this
            // every logged utterance recorded 0 escalations.
            finalized.repetitionCount = repetitionCount
            groupHistory.insert(finalized, at: 0)
            // Trim to configured buffer size.
            let limit = trayBufferSize
            if groupHistory.count > limit {
                groupHistory.removeLast(groupHistory.count - limit)
            }
            // Persist the finalized utterance for therapist review (AdminView → Activity Log).
            // Final-state only: replay escalation is captured by repetitionCount, not as
            // separate rows.
            cacheManager?.logUtterance(
                tiles: finalized.tiles,
                sentence: finalized.sentence ?? "",
                repetitionCount: finalized.repetitionCount,
                pageKeys: finalized.pageKeys,
                childID: profileResolver?.activeChildID
            )
        }

        activeGroup = TileGroup()
        comparisonSentence = nil
        isThinking = false
        isWaiting = false
        stopPlayback()
    }

    /// Explicit commit: flush the active group to history (even without a generated sentence)
    /// and reset. Wired to the tray's Done/clear button under the play control.
    func commitActiveAndStartNew() {
        flushActiveToHistory(allowWithoutSentence: true)
        typingDraft = ""
    }

    // MARK: - Generation pipeline

    /// The active child's Brown's Stage — folded into every cache key so a
    /// sentence generated for one stage is never served to another. Stable
    /// within a generation call (the resolver doesn't change mid-flight).
    private var currentStage: BrownsStage {
        profileResolver?.brownsStage ?? ChildProfileResolver.fallbackStage
    }

    private func updateRepetitionState(for tiles: [TileSelection]) -> Int {
        let currentKey = SentenceCacheManager.cacheKey(for: tiles, stage: currentStage)
        if currentKey == lastTileKey {
            repetitionCount += 1
        } else {
            repetitionCount = 0
            lastTileKey = currentKey
        }
        return repetitionCount
    }

    private func scheduleGeneration() {
        idleTask?.cancel()
        generationTask?.cancel()
        activeGroup.sentence = nil
        comparisonSentence = nil
        isThinking = false
        isIdleNudge = false
        isDoneNudge = false

        // A typed line is never sent for a sentence; Play says it as typed.
        // Nor is a line with a word from a board in another language.
        if activeGroupIsSaidAsIs {
            isWaiting = false
            startIdleTimers()
            return
        }

        // Single tile: no sentence generation (the view shows the spelled-out
        // tile and the primary button becomes a cancel-✕). Still run the idle
        // timeline so the ✕ pulses after the pulse-after interval and a
        // lingering single tile auto-clears at the auto-Done interval.
        guard activeGroup.tiles.count >= 2 else {
            isWaiting = false
            if activeGroup.tiles.count == 1 { startIdleTimers() }
            return
        }

        let hitCap = activeGroup.tiles.count >= maxTilesPerGroup

        if hitCap {
            // Hit cap: auto-generate immediately, no idle nudge needed.
            isWaiting = true
            let tilesSnapshot = activeGroup.tiles
            let repetition = updateRepetitionState(for: tilesSnapshot)
            launchGeneration { [weak self] in
                await self?.generate(tiles: tilesSnapshot, repetition: repetition)
            }
        } else {
            // Pre-cap: do NOT auto-generate. Run the two-stage idle timer (pulse → auto-Done).
            isWaiting = false
            startIdleTimers()
        }
    }

    /// Idle-timeline staging anchored to T=0 = "user just did something tile-related" — either
    /// added/removed a tile (state is building or unlocked-editable) or tapped Play and locked
    /// the group. Stages fire in time order:
    ///
    ///   1. Play-button pulse at `idleDebounceDuration` (~2.5s) — only for non-locked groups
    ///      (locked groups have already been spoken; no nag).
    ///   2. Done-button attention at `doneAttentionLead` (~5s post-lock) — only for locked
    ///      groups. Once true, the Done button owns its own internal escalation animation; the
    ///      engine just provides the binary trigger.
    ///   3. Auto-Done at `autoDoneWait` — `commitActiveAndStartNew()`.
    ///
    /// Auto-Done is skipped when `autoDoneDuration == .seconds(0)`. The Done attention stage is
    /// skipped when its trigger time falls behind a prior stage (e.g. user picked a very short
    /// pulse or auto-Done that overlaps).
    private static let doneAttentionLead: Duration = .seconds(5)

    private func startIdleTimers() {
        idleTask?.cancel()
        // Never auto-advance while the caregiver is editing the bubble (a timeout
        // must not clear the tray from under a refine/hand-type), nor while a
        // generation is in flight (idle timing is meaningless mid-request — the
        // request re-arms the timers when it finishes).
        guard !caregiverEditing, !isThinking else { return }
        // Runs for a single tile (cancel-✕ pulse + auto-clear) as well as 2+
        // tiles (play pulse + auto-Done). Empty groups have no timeline.
        guard activeGroup.tiles.count >= 1 else { return }
        let isSingle = activeGroup.tiles.count == 1

        let pulseWait = idleDebounceDuration
        let autoDoneWait = autoDoneDuration
        idleTask = Task { [weak self] in
            // Stage 1: primary-button pulse (play for 2+ tiles, cancel-✕ for a
            // single tile). Skipped once a group locks (it's already been spoken).
            do { try await Task.sleep(for: pulseWait) } catch { return }
            guard !Task.isCancelled, let self else { return }
            if self.activeGroup.state != .locked {
                self.isIdleNudge = true
            }

            // Auto-Done disabled → stop here.
            guard autoDoneWait > pulseWait else { return }

            var elapsed = pulseWait

            // Stage 2: Done attention at T=doneAttentionLead. Only for locked groups; the Done
            // button handles its own ramp from here.
            let attentionAt = Self.doneAttentionLead
            if attentionAt > elapsed && attentionAt < autoDoneWait {
                let until = attentionAt - elapsed
                do { try await Task.sleep(for: until) } catch { return }
                guard !Task.isCancelled else { return }
                if self.activeGroup.state == .locked {
                    self.isDoneNudge = true
                }
                elapsed = attentionAt
            }

            // Stage 3: auto-finish. A single tile is ephemeral — it auto-clears
            // (discarded, not logged), matching the cancel-✕. A 2+ tile group
            // auto-Dones (committed to history).
            let remaining = autoDoneWait - elapsed
            guard remaining > .seconds(0) else { return }
            do { try await Task.sleep(for: remaining) } catch { return }
            guard !Task.isCancelled else { return }
            if isSingle {
                self.clearSelection()
            } else {
                self.commitActiveAndStartNew()
            }
        }
    }

    private func generate(tiles: [TileSelection], repetition: Int, refine: Bool = false,
                          refineInstruction: String? = nil, originalSentence: String? = nil) async {
        isWaiting = false
        isThinking = true
        isIdleNudge = false
        isDoneNudge = false

        // One override lookup, matched on the version-independent stableKey so it
        // outlives prompt/model/grade/class changes. `refine` forces a fresh
        // instruction-guided regeneration, so it ignores overrides entirely.
        let childID = profileResolver?.activeChildID
        let override = refine ? nil : cacheManager?.overrideLookup(tiles: tiles, childID: childID)

        // SUPPRESSED is a HARD BLOCK on EVERY path — escalation/replay included.
        // (Deliberately NOT gated on repetition==0: re-tapping a suppressed set
        // counts as a repeat, which must still stay silent, never escalate.)
        if let override, override.isSuppressed {
            guard tiles == activeGroup.tiles else { isThinking = false; return }
            Self.logger.info("generate: source=override.suppressed (blocked)")
            activeIsSuppressed = true
            activeGroup.sentence = nil          // show the tiles, say nothing
            activeGroup.state = .locked
            isThinking = false
            startIdleTimers()
            return
        }
        activeIsSuppressed = false   // reaching here means this combo isn't blocked

        // Escalation: still count the hit even though we bypass the cached sentence
        if repetition > 0 {
            cacheManager?.recordHit(tiles: tiles, stage: currentStage)
        }

        // Durable hand-typed / accepted-refine override — served on first play.
        if repetition == 0, let override {
            guard tiles == activeGroup.tiles else { isThinking = false; return }
            override.hitCount += 1
            override.lastUsed = .now
            let src = override.isCaregiverEdited ? "override.handTyped" : "override.refine"
            Self.logger.info("generate: source=\(src) sentence=\"\(override.sentence)\"")
            activeGroup.sentence = override.sentence
            activeGroup.state = .locked
            onSentenceReady?(override.sentence)
            speak(override.sentence)
            isThinking = false
            startIdleTimers()
            return
        }

        // Cache lookup (skip for replay/escalation/refine)
        if repetition == 0, !refine, let cached = cacheManager?.lookup(tiles: tiles, stage: currentStage) {
            guard tiles == activeGroup.tiles else {
                isThinking = false
                return
            }
            // Demo mode: hold the "Generating…" beat even on a cache hit so a
            // scripted demo reads as live AI, not an instant cache fetch.
            if DemoMode.isOn {
                try? await Task.sleep(for: .milliseconds(900))
                guard tiles == activeGroup.tiles else { isThinking = false; return }
            }
            let tileKeys = tiles.map(\.key).joined(separator: ", ")
            Self.logger.info("generate: source=cache tiles=[\(tileKeys)] sentence=\"\(cached.sentence)\"")
            cacheManager?.logEvent(subjectType: "cache", subjectKey: cached.cacheKey, eventType: .hit)
            activeGroup.sentence = cached.sentence
            activeGroup.state = .locked
            onSentenceReady?(cached.sentence)
            speak(cached.sentence)
            isThinking = false
            startIdleTimers()
            return
        }

        // Build prompt. The stage comes from the active child profile when
        // the resolver is wired; the fallback keeps tests/preview paths working.
        let stage = currentStage
        var promptBuilder = SentencePromptBuilder(brownsStage: stage)
        promptBuilder.repetitionCount = repetition
        if repetition > 0 { promptBuilder.escalatingFrom = activeGroup.sentence }
        promptBuilder.conversationContext = conversationHistory
        var systemPrompt = promptBuilder.buildSystemPrompt()
        // Instruction-guided refine (mirrors the tile-art refine flow): feed the
        // caregiver's suggestion plus the sentence they're reacting to, so the
        // model revises rather than blindly rerolls. An empty instruction is a
        // plain "try again".
        if refine, let instruction = refineInstruction,
           !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            systemPrompt.append(PromptMessage(role: .system, content: SentencePromptBuilder.refinePrompt(
                previous: originalSentence ?? "", instruction: instruction)))
        }
        // Frozen: the `async let`s below run concurrently and can't capture a var.
        let prompt = systemPrompt
        let userPrompt = promptBuilder.formatUserPrompt(tiles: tiles)

        // Fire comparison provider in parallel when enabled
        let shouldCompare = compareProviders && repetition == 0
        let comparisonProvider: (any SentenceProvider)? = shouldCompare ? makeAppleProviderIfAvailable() : nil

        let context = SentencePromptBuilder.context(
            history: conversationHistory,
            escalatingFrom: repetition > 0 ? activeGroup.sentence : nil,
            refining: refine ? originalSentence : nil,
            userPrompt: userPrompt)
        let apiStart = ContinuousClock.now

        // A plain sentence, an escalation, and a caregiver refine all reach the
        // same line in `OpenAISentenceProvider`; only this method knows which is
        // happening. The task-local carries that down without changing the
        // `SentenceProvider` protocol (whose other two implementations make no
        // network call at all). Escalation is worth separating because it
        // deliberately bypasses the cache, so it is pure API spend.
        let usage = UsageContext(
            cause: refine ? .sentenceRefine : (repetition > 0 ? .sentenceEscalate : .sentenceGenerate),
            childID: profileResolver?.active?.id ?? ""
        )

        do {
            let result: SentenceResult
            let comparisonText: String?

            if let compProvider = comparisonProvider {
                // Run both providers concurrently
                (result, comparisonText) = try await UsageContext.$current.withValue(usage) {
                    async let primaryTask = provider.generateSentence(
                        tiles: tiles, systemPrompt: prompt, conversationContext: context)
                    async let compTask = Self.safeGenerate(
                        provider: compProvider, tiles: tiles, systemPrompt: prompt, context: context)
                    return try await (primaryTask, compTask)
                }
            } else {
                result = try await UsageContext.$current.withValue(usage) {
                    try await provider.generateSentence(
                        tiles: tiles, systemPrompt: prompt, conversationContext: context)
                }
                comparisonText = nil
            }

            let elapsed = apiStart.duration(to: .now)

            if repetition == 0 {
                if refine {
                    // Keep the fresh result as a durable, pinned accepted-refine override.
                    cacheManager?.setAcceptedRefine(tiles: tiles, stage: stage,
                                                    sentence: result.text, childID: childID)
                } else {
                    cacheManager?.store(tiles: tiles, stage: stage, sentence: result.text, childID: childID)
                }
                let usedKey = SentenceCacheManager.cacheKey(for: tiles, stage: stage)
                cacheManager?.logEvent(subjectType: "sentence", subjectKey: usedKey, eventType: .used)
            }

            guard tiles == activeGroup.tiles else {
                isThinking = false
                return
            }

            activeGroup.sentence = result.text
            activeGroup.state = .locked
            comparisonSentence = comparisonText
            onSentenceReady?(result.text)

            let tileKeys = tiles.map(\.key).joined(separator: ", ")
            let secs = String(format: "%.3f", elapsed.timeInterval)
            if let u = result.usage {
                Self.logger.info("""
                generate: source=api elapsed=\(secs)s tiles=[\(tileKeys)] model=\(u.model) \
                sentence=\"\(result.text)\" \
                tokens(total=\(u.totalTokens) prompt=\(u.promptTokens) completion=\(u.completionTokens) cached=\(u.promptCachedTokens))
                """)
            } else {
                Self.logger.info("generate: source=api elapsed=\(secs)s tiles=[\(tileKeys)] sentence=\"\(result.text)\"")
            }
            if let comp = comparisonText {
                Self.logger.info("generate: comparison(apple)=\"\(comp)\"")
            }

            speak(result.text)
            isThinking = false
            startIdleTimers()
            return
        } catch {
            let elapsed = apiStart.duration(to: .now)
            let tileKeys = tiles.map(\.key).joined(separator: ", ")
            let secs = String(format: "%.3f", elapsed.timeInterval)
            Self.logger.error("generate: source=api elapsed=\(secs)s tiles=[\(tileKeys)] error=\"\(error.localizedDescription)\"")
            // 401/403 is terminal, not transient. Recording it flips
            // `interactionMode` to single-word, so the very next tap speaks its
            // word instead of reaching for a model that will refuse again.
            noteGenerationFailure(error)
            guard tiles == activeGroup.tiles else {
                isThinking = false
                return
            }
            comparisonSentence = nil
            // Never destroy a sentence that's already on screen when a request
            // fails. Generation never overwrites `activeGroup.sentence` until it
            // succeeds, so a refine or a replay (escalation) that fails simply
            // keeps the sentence it was working from — a harmless offline no-op,
            // NOT a blanked `.locked` limbo. Only a fresh generation (no sentence
            // yet) drops back to editable so Play can be retried.
            if let sentence = activeGroup.sentence {
                // A failed REPLAY couldn't reach the model to escalate, but the
                // user tapped to hear it — repeat the existing sentence unchanged
                // so there's still audible feedback (just not louder/escalated).
                if repetition > 0 { speak(sentence) }
            } else if isKeyUnusable, !tiles.isEmpty {
                // The tap that discovered the key was dead — or out of credit —
                // still deserves an answer. Speak the words themselves rather
                // than leaving the child with silence and a tray they have to
                // clear by hand.
                speak(tiles.map(\.value).joined(separator: " "),
                      key: tiles.count == 1 ? tiles.first?.key : nil)
                activeGroup.state = .unlockedEditable
            } else {
                activeGroup.state = .unlockedEditable
            }
            isThinking = false
            startIdleTimers()   // recover auto-advance after the failure
            return
        }
    }

    /// Play a promoted (cached) phrase directly — no API call, instant feedback.
    /// Populates the active group with the entry's tiles so the child sees what was selected.
    func speakPromoted(_ entry: SentenceCache) {
        clearSelection()
        // Reconstruct tile selections from cached keys
        if let ctx = cacheManager?.context {
            let keys = entry.tileKeys
            let descriptor = FetchDescriptor<TileModel>()
            if let allTiles = try? ctx.fetch(descriptor) {
                let lookup = Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
                for key in keys {
                    if let tile = lookup[key] {
                        activeGroup.tiles.append(TileSelection(from: tile))
                        // Unknown, and left that way. This restores a cached
                        // combination, which records no page — and stamping the
                        // page the caregiver happens to be on would invent an
                        // attribution nobody made.
                        activeGroup.pageKeys.append("")
                    }
                }
            }
        }
        activeGroup.sentence = entry.sentence
        activeGroup.state = .locked
        cacheManager?.logEvent(subjectType: "promoted", subjectKey: entry.cacheKey, eventType: .hit)
        speak(entry.sentence)
    }

    /// Speak every word in the strip, in the order they were chosen.
    ///
    /// **No grammar, no generation, no cleanup.** This is the word-mode Play at
    /// Stage IV+: the child assembled a line and wants to hear the line. Mark:
    /// *"in word mode, we TTS the collection of words which may or may not make
    /// sense."* Making sense is not this control's job — a child arranging
    /// words and hearing exactly what they arranged is the point, and a tidy-up
    /// pass would quietly teach that the board says something other than what
    /// was pressed.
    func speakStrip() {
        // A word still being typed is said with the rest, as on Play.
        if !typingDraft.isEmpty { commitTypedWord(speaking: false) }
        // Sums are said once each, as on a typed line.
        if saySumsOnce() { return }
        // Through `line` as well, for typed words: "2 + 2" typed is three
        // strip words and one sum.
        sayWords(spokenStrip.map {
            (selection: $0, text: SpeechNormalizer.tile($0.value, wordClass: $0.wordClass,
                                                         inLine: spokenStrip.count > 1))
        })
    }

    /// Say a line of words, each as the board it came from. Words with a
    /// recorded clip play it, back to back with TTS runs for the rest, and a
    /// run breaks where the language changes. A line of one language with no
    /// clips takes the one-utterance path.
    private func sayWords(_ words: [(selection: TileSelection, text: String)]) {
        let languages = words.map { $0.selection.source?.language }
        if words.count > 1 {
            let segments = SpokenSegment.segments(
                words.map { (key: $0.selection.key, text: $0.text, language: $0.selection.source?.language) }
            ) { _, index in clip(for: words[index].selection.key, source: words[index].selection.source) }
            let mixed = Set(languages.map { $0.map { BoardLanguage.clipLanguage($0) } ?? BoardLanguage.clipLanguage(boardLanguage) }).count > 1
            if mixed || segments.contains(where: { if case .clip = $0 { true } else { false } }) {
                play(segments)
                return
            }
        }
        let line = SpeechNormalizer.line(words.map(\.text).joined(separator: " "))
        guard !line.isEmpty else { return }
        let only = words.count == 1 ? words.first?.selection : nil
        speak(line, key: only?.key, source: words.first?.selection.source)
    }

    /// One tile's word, on its own. `key` lets a word the voice would read as a
    /// letter (*I*) be said as a word (`SpeechSynthesizer.loneSpeech`).
    func speakTile(_ text: String, key: String? = nil, source: SpeechSource? = nil) {
        speak(SpeechNormalizer.tile(text), key: key, source: source)
    }

    private func speak(_ text: String, key: String? = nil, source: SpeechSource? = nil) {
        guard audioEnabled else { return }
        stopPlayback()
        // A word's recorded clip, when the board has one, instead of TTS. It
        // is also what makes a word speak at all on a board whose language
        // has no installed voice.
        if let key, let data = clip(for: key, source: source) {
            playbackTask = Task { [clipPlayer] in await clipPlayer.play(data) }
            return
        }
        sayWithTTS(text, key: key, language: language(of: source))
    }

    /// The clip for a word, as the board it came from: that board's language
    /// and voice, then the child's Recorded Voice, then a universal clip.
    private func clip(for key: String, source: SpeechSource? = nil) -> Data? {
        guard let modelContext, !key.isEmpty else { return nil }
        let voice = source?.voice ?? (source?.language == nil ? boardVoice : "")
        return TileAudioVariant.clip(for: key, language: BoardLanguage.clipLanguage(language(of: source)),
                                     voice: voice, fallbackVoice: fallbackVoice, context: modelContext)
    }

    /// Play a strip's segments in order, ~120 ms apart. Cancelled by the next
    /// tap, like everything else that speaks.
    private func play(_ segments: [SpokenSegment]) {
        guard audioEnabled else { return }
        stopPlayback()
        playbackTask = Task { [weak self] in
            for (index, segment) in segments.enumerated() {
                guard let self, !Task.isCancelled else { return }
                switch segment {
                case .clip(let data):
                    await self.clipPlayer.play(data)
                case .text(let text):
                    self.sayWithTTS(SpeechNormalizer.line(text), key: nil)
                    await self.speechSynthesizer.waitUntilDone()
                case .speech(let text, let language):
                    self.sayWithTTS(SpeechNormalizer.line(text), key: nil, language: language)
                    await self.speechSynthesizer.waitUntilDone()
                }
                if index < segments.count - 1, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(120))
                }
            }
        }
    }

    /// Play one sound from a settings screen, whatever the board would play
    /// for the word. Not gated on `audioEnabled`: Play was tapped.
    func preview(_ data: Data) {
        stopPlayback()
        playbackTask = Task { [clipPlayer] in await clipPlayer.play(data) }
    }

    /// The word in speech, passing over any recording of it.
    func previewSpeech(_ text: String, key: String, language: String) {
        stopPlayback()
        sayWithTTS(SpeechNormalizer.tile(text), key: key, language: language)
    }

    /// Whether speech can say anything in `language` on this device.
    func hasSpeech(in language: String) -> Bool {
        BoardLanguage.isEnglish(language)
            || BoardLanguage.voice(for: language, preferred: nil, voices: BoardLanguage.installedVoices) != nil
    }

    /// Stop whatever is speaking: a clip, a strip in progress, or TTS.
    func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        clipPlayer.stop()
        speechSynthesizer.stop()
    }

    private func sayWithTTS(_ text: String, key: String?, language: String? = nil) {
        let language = language ?? boardLanguage
        // Resolution order for voice: engine override (still set by some
        // AdminView code paths) → active ChildProfile.voiceIdentifier →
        // nil (system default). Rate + volume come straight from the
        // resolver when an active profile exists; otherwise nil leaves
        // the AVSpeechUtterance defaults in place.
        let override = voiceIdentifier.isEmpty ? nil : voiceIdentifier
        let resolverVoice = profileResolver?.voiceIdentifier
        let fromResolver: String? = (resolverVoice?.isEmpty ?? true) ? nil : resolverVoice
        let rate: Float? = profileResolver?.active != nil ? profileResolver?.ttsRate : nil
        let volume: Float? = profileResolver?.active != nil ? profileResolver?.ttsVolume : nil
        var voice = override ?? fromResolver
        var spokenKey = key
        if !BoardLanguage.isEnglish(language) {
            // A voice for the word's language, or silence rather than an
            // English voice reading words it cannot say. `loneSpeech` is
            // English (it says "I" as a word) and does not apply.
            guard let match = BoardLanguage.voice(for: language, preferred: voice,
                                                  voices: BoardLanguage.installedVoices)
            else { return }
            voice = match
            spokenKey = nil
        }
        speechSynthesizer.speak(text,
                                key: spokenKey,
                                voiceIdentifier: voice,
                                rate: rate,
                                volume: volume)
    }

    // MARK: - Comparison helpers

    private func makeAppleProviderIfAvailable() -> (any SentenceProvider)? {
        if #available(iOS 26, *) {
            return AppleSentenceProvider()
        }
        return nil
    }

    /// Runs a provider's generateSentence without throwing — returns nil on failure.
    private static func safeGenerate(
        provider: any SentenceProvider,
        tiles: [TileSelection],
        systemPrompt: [PromptMessage],
        context: [String]
    ) async -> String? {
        do {
            let result = try await provider.generateSentence(
                tiles: tiles, systemPrompt: systemPrompt, conversationContext: context)
            return result.text
        } catch {
            logger.warning("comparison provider failed: \(error.localizedDescription)")
            return nil
        }
    }
}

private extension Duration {
    var timeInterval: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}

// MARK: - Typing

/// The keyboard's side of the message box (`docs/keyboard-design.md`).
///
/// A typed word joins whichever message box is showing — the active group in
/// sentence mode, the strip in single-word mode — so there is one message box,
/// not a second one for typing. The word being typed is `typingDraft`, drawn
/// red at the end until Space commits it. A committed word that is in the
/// vocabulary becomes that word's chip; anything else is a text chip.
///
/// Each key is spoken as it is pressed, and each word as it is committed,
/// through `SpeechNormalizer`. A line with anything typed in it is never sent
/// for a sentence.
extension SentenceEngine {

    /// A letter, digit or symbol key — or a multi-character key such as `:15`.
    /// `speaking: false` types it silently: the math helper's `?`, which says
    /// the working instead.
    func typeKey(_ key: String, speaking: Bool = true) {
        guard !key.isEmpty else { return }
        caregiverEditing = false
        typingDraft += key
        if speaking { speak(SpeechNormalizer.key(key)) }
        rearmForTyping()
    }

    /// The line as it reads: the message box's words, then the word being
    /// typed.
    var typingLine: String {
        let words = interactionMode == .singleWord ? spokenStrip.map(\.value) : activeGroup.tiles.map(\.value)
        return (words + (typingDraft.isEmpty ? [] : [typingDraft])).joined(separator: " ")
    }

    /// Where the sum being typed starts in the message box: after the sums
    /// Play has said, and after any finished sum (`1+1=2`) typed before it.
    /// The math helper works on this one alone.
    private var questionStart: Int {
        let words = interactionMode == .singleWord ? spokenStrip : activeGroup.tiles
        var start = min(lineSums.count, words.count)
        for i in words.indices where i >= start {
            let more = i < words.count - 1 || !typingDraft.isEmpty
            if more, MathHelper.isFinishedStatement(words[i].value) { start = i + 1 }
        }
        return start
    }

    /// The sum being typed, for the math helper: `typingLine` from
    /// `questionStart` on.
    var typingQuestion: String {
        let words = interactionMode == .singleWord ? spokenStrip.map(\.value) : activeGroup.tiles.map(\.value)
        let tail = Array(words[min(questionStart, words.count)...])
        return (tail + (typingDraft.isEmpty ? [] : [typingDraft])).joined(separator: " ")
    }

    /// Put the math helper's answer in: each `?` in `typingQuestion`, by its
    /// place among them, becomes its edit (an empty edit takes it out). The
    /// word being typed is committed, so the answered sum is one word, and the
    /// sum counts as said: the helper said it.
    func fillTypedQuestions(_ edits: [Int: String]) {
        let start = questionStart
        var ordinal = 0
        func rewrite(_ text: String) -> String {
            guard text.contains("?") else { return text }
            var out = ""
            for ch in text {
                if ch == "?" { out += edits[ordinal] ?? "?"; ordinal += 1 } else { out.append(ch) }
            }
            return out
        }
        let words = interactionMode == .singleWord ? spokenStrip : activeGroup.tiles
        var emptied: [Int] = []
        for (i, word) in words.enumerated() where i >= start && word.value.contains("?") {
            let new = rewrite(word.value)
            if new.isEmpty {
                emptied.append(i)
            } else if interactionMode == .singleWord {
                spokenStrip[i] = .typed(new)
            } else {
                activeGroup.tiles[i] = .typed(new)
            }
        }
        for i in emptied.reversed() {
            if interactionMode == .singleWord { removeStripWord(at: i) } else { removeTile(at: i) }
        }
        typingDraft = rewrite(typingDraft)
        if !typingDraft.isEmpty { commitTypedWord(speaking: false) }
        markSpoken(from: min(start, lineWords.count))
    }

    /// A word from the prediction bar: it takes the place of the word being
    /// typed, and is committed and said as if typed in full.
    func choosePrediction(_ word: String) {
        caregiverEditing = false
        typingDraft = word
        commitTypedWord()
    }

    /// The last word in the message box, for next-word prediction: nil when
    /// there is none, or it is a sum.
    var lastTypedLineWord: String? {
        guard let last = lineWords.last, !last.isMath else { return nil }
        return last.value
    }

    /// The last sum Play or the helper said, as one line: what the
    /// calculator's display shows when nothing new is typed.
    var lastSaidSum: String? {
        let words = lineWords
        guard let start = lineSums.starts.last, start < words.count else { return nil }
        let end = min(lineSums.count, words.count)
        guard start < end else { return nil }
        return words[start..<end].map(\.value).joined()
    }

    /// Say a line of the math helper's working, as a sum is said.
    func speakMath(_ text: String) {
        speak(SpeechNormalizer.line(text))
    }

    /// Space: commit the word being typed and say it. With nothing typed,
    /// nothing happens — a space is not a word.
    func typeSpace() {
        guard !typingDraft.isEmpty else { return }
        caregiverEditing = false
        commitTypedWord()
    }

    /// Backspace: a letter off the word being typed, or, with none being
    /// typed, the last word off the line.
    func typeBackspace() {
        caregiverEditing = false
        if !typingDraft.isEmpty {
            typingDraft.removeLast()
            rearmForTyping()
        } else {
            removeLastWord()
        }
    }

    /// Delete word: the word being typed, or else the last word.
    func typeDeleteWord() {
        caregiverEditing = false
        if !typingDraft.isEmpty {
            typingDraft = ""
            rearmForTyping()
        } else {
            removeLastWord()
        }
    }

    /// Say the line as typed — Play on a typed line. A word still being
    /// typed is committed first, so what is said is what is shown.
    ///
    /// Sums are said once (Mark, 2026-11-20): when what is new since the last
    /// Play is all sums, Play says just that, so `1+1=2`, Play, `2+2=4`, Play
    /// says each once; with nothing new it says the last sum again. A line
    /// with words in it is said whole, as before.
    func speakTypedLine() {
        if !typingDraft.isEmpty { commitTypedWord(speaking: false) }
        guard !activeGroup.tiles.isEmpty else { return }
        isIdleNudge = false
        if !saySumsOnce() {
            if activeGroup.isTyped {
                speak(SpeechNormalizer.line(activeGroup.tiles.map(\.value).joined(separator: " ")))
            } else {
                // Said as is because a word came from another language's board:
                // each word as its board, clips included.
                sayWords(activeGroup.tiles.map { (selection: $0, text: SpeechNormalizer.tile($0.value)) })
            }
        }
        startIdleTimers()
    }

    /// The message box's words: the strip in single-word mode, the line
    /// otherwise.
    private var lineWords: [TileSelection] {
        interactionMode == .singleWord ? spokenStrip : activeGroup.tiles
    }

    /// What Play has said of the message box's sums.
    private var lineSums: SpokenSums {
        get { interactionMode == .singleWord ? stripSpokenSums : activeGroup.spokenSums }
        set {
            if interactionMode == .singleWord { stripSpokenSums = newValue } else { activeGroup.spokenSums = newValue }
        }
    }

    /// Say the sums typed since the last Play, once; with nothing new, the
    /// last sum again. False when what is new is not all sums: the caller
    /// says the line whole, as before.
    private func saySumsOnce() -> Bool {
        let words = lineWords
        let from = min(lineSums.count, words.count)
        let fresh = words[from...]
        if !fresh.isEmpty, fresh.allSatisfy(\.isMath) {
            markSpoken(from: from)
            speak(SpeechNormalizer.line(fresh.map(\.value).joined(separator: " ")))
            return true
        }
        if fresh.isEmpty, !words.isEmpty, words.allSatisfy(\.isMath), let start = lineSums.starts.last {
            speak(SpeechNormalizer.line(words[start...].map(\.value).joined(separator: " ")))
            return true
        }
        return false
    }

    /// The words from `from` on have been said. Each sum among them becomes
    /// one word — `1`, `+`, `1`, `=`, `2` typed with spaces is `1+1=2` — so it
    /// is one thing in the message box: drawn as one, said again with one
    /// tap, taken off with one backspace (Mark, 2026-11-20). A word that is a
    /// whole sum already ends one.
    private func markSpoken(from: Int) {
        let words = lineWords
        guard from < words.count else { return }
        var units: [String] = []
        var piece = ""
        for word in words[from...] {
            if MathHelper.isFinishedStatement(word.value) {
                if !piece.isEmpty { units.append(piece); piece = "" }
                units.append(word.value)
            } else {
                piece += word.value
            }
        }
        if !piece.isEmpty { units.append(piece) }
        if units.count < words.count - from {
            let merged = units.map(TileSelection.typed)
            if interactionMode == .singleWord {
                spokenStrip.replaceSubrange(from..., with: merged)
            } else {
                activeGroup.tiles.replaceSubrange(from..., with: merged)
                let keep = activeGroup.tiles.count
                if activeGroup.pageKeys.count > keep {
                    activeGroup.pageKeys.removeSubrange(keep...)
                }
            }
        }
        lineSums.said(starts: Array(from..<(from + units.count)), to: from + units.count)
    }

    /// A tap on a word in the message box. A sum is said again; any other
    /// word comes off, as it always has.
    func tapTile(at index: Int) {
        let words = lineWords
        guard words.indices.contains(index) else { return }
        guard words[index].isMath else {
            if interactionMode == .singleWord { removeStripWord(at: index) } else { removeTile(at: index) }
            return
        }
        isIdleNudge = false
        let sum = words[lineSums.range(around: index)]
        if index < lineSums.count, let replay = mathReplayHandler {
            replay(sum.map(\.value).joined())
        } else {
            speak(SpeechNormalizer.line(sum.map(\.value).joined(separator: " ")))
        }
        if interactionMode != .singleWord { startIdleTimers() }
    }

    /// The keyboard's speak key: commit the word being typed and say the line
    /// — the strip in single-word mode, the active line otherwise. Never a
    /// generated sentence: the keyboard is typing.
    func typeSpeakLine() {
        caregiverEditing = false
        if interactionMode == .singleWord { speakStrip() } else { speakTypedLine() }
    }

    /// The vocabulary's tile for a typed word, or a text chip.
    func selection(forTyped word: String) -> TileSelection {
        let tiles = (try? modelContext?.fetch(FetchDescriptor<TileModel>())) ?? []
        return TypedWords.match(word, in: tiles).map { TileSelection(from: $0) } ?? .typed(word)
    }

    private func commitTypedWord(speaking: Bool = true) {
        let word = typingDraft
        typingDraft = ""
        guard !word.isEmpty else { return }
        let selection = selection(forTyped: word)
        if interactionMode == .singleWord {
            // Every typed word is its own chip, a repeat included: typing
            // "no no" is two words, not a mash.
            repetitionCount = 0
            spokenStrip.append(selection)
            if spokenStrip.count > spokenStripCap {
                stripSpokenSums.dropFirst(spokenStrip.count - spokenStripCap)
                spokenStrip.removeFirst(spokenStrip.count - spokenStripCap)
            }
            lastTileKey = selection.key
            cacheManager?.logUtterance(tiles: [selection], sentence: word, repetitionCount: 0,
                                       pageKeys: [currentPageKey],
                                       childID: profileResolver?.activeChildID)
        } else {
            if activeGroup.state == .locked { activeGroup.state = .unlockedEditable }
            activeGroup.isTyped = true
            activeGroup.tiles.append(selection)
            activeGroup.pageKeys.append(currentPageKey)
            refreshActiveSuppressed()
            scheduleGeneration()
        }
        if speaking { speak(SpeechNormalizer.line(word)) }
    }

    private func removeLastWord() {
        if interactionMode == .singleWord {
            guard !spokenStrip.isEmpty else { return }
            removeStripWord(at: spokenStrip.count - 1)
        } else {
            removeLastSelectedTile()
        }
    }

    /// Typing is activity: keep the message box from timing out under it.
    private func rearmForTyping() {
        guard interactionMode != .singleWord, !activeGroup.tiles.isEmpty else { return }
        startIdleTimers()
    }
}
