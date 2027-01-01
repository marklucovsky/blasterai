// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  AdminView.swift
//  claudeBlast
//

import SwiftUI
import SwiftData
import AVFoundation

struct AdminView: View {
    @Query(sort: \BlasterScene.created) var scenes: [BlasterScene]
    @Query(sort: \SentenceCache.hitCount, order: .reverse) var cacheEntries: [SentenceCache]
    @Query(sort: \TileModel.key) var allTiles: [TileModel]
    @Query var deviceProfiles: [DeviceProfile]
    @Query(sort: \ChildProfile.displayName) var childProfiles: [ChildProfile]
    @Environment(ChildProfileResolver.self) var profileResolver

    // Cache hit/miss metrics from MetricEvent log
    @Query(sort: \MetricEvent.timestamp) var allMetricEvents: [MetricEvent]

    /// The authoring row whose Copy button was last tapped, so it can show a
    /// checkmark. Purely visual — a copy with no feedback reads as a dead button.
    @State var copiedEventID: String? = nil

    // Finalized utterances — the activity-first Logs summary reads from here.
    @Query(sort: \LoggedUtterance.createdAt, order: .reverse) var loggedUtterances: [LoggedUtterance]
    @Query(sort: \APIUsageEvent.timestamp, order: .reverse) var apiUsageEvents: [APIUsageEvent]

    /// Sums `MetricEvent.count` rather than counting rows, so a compacted
    /// aggregate row (one row standing for N occurrences) still reports the true
    /// total. Never replace this with `.count { }`.
    func metricTotal(subjectType: String, eventType: MetricType) -> Int {
        allMetricEvents.reduce(0) { total, event in
            (event.subjectType == subjectType && event.eventType == eventType)
                ? total + event.count : total
        }
    }

    var cacheHitCount: Int { metricTotal(subjectType: "cache", eventType: .hit) }
    var cacheMissCount: Int { metricTotal(subjectType: "sentence", eventType: .used) }
    @Environment(\.modelContext) var modelContext
    @Environment(SentenceEngine.self) var sentenceEngine
    @Environment(\.locale) var locale

    // API key lives in the Keychain (per-device, non-synced). @State seeds
    // from the vault when the view is constructed; writes flow through
    // OpenAIKeyVault.setKey in the .onChange handler below.
    @State var apiKey: String = OpenAIKeyVault.currentKey() ?? ""
    /// Provenance for the key above, when it arrived as a `.blasterkey` file.
    ///
    /// `@State` rather than read on every render, because the install happens in
    /// a different sheet: re-seeded in the Device tab's `.onAppear` so opening
    /// Admin after installing a gift shows it.
    @State var giftedKey: GiftedKeyRecord? = GiftedKeyRecord.load()
    @AppStorage(AppSettingsKey.providerChoice) var providerChoice: String = "openai"
    @AppStorage(AppSettingsKey.audioEnabled) var audioEnabled: Bool = true
    @AppStorage(AppSettingsKey.uiFollowsBoardLanguage) var uiFollowsBoardLanguage: Bool = false
    @AppStorage(AppSettingsKey.tileSpeechEnabled) var tileSpeechEnabled: Bool = true
    @AppStorage(AppSettingsKey.hapticsEnabled) var hapticsEnabled: Bool = true
    @AppStorage(AppSettingsKey.keyboardHighlightVowels) var keyboardHighlightVowels: Bool = true
    @AppStorage(AppSettingsKey.keyboardSumStyle) var keyboardSumStyle: String = SumStyle.cards.rawValue
    @AppStorage(AppSettingsKey.keyboardShrinkOldSums) var keyboardShrinkOldSums: Bool = true
    @AppStorage(AppSettingsKey.keyboardShowWorking) var keyboardShowWorking: Bool = true
    @AppStorage(AppSettingsKey.keyboardDefault) var keyboardDefault: String = KeyboardLayout.qwerty.rawValue
    @AppStorage(AppSettingsKey.keyboardHighlightSigns) var keyboardHighlightSigns: Bool = true
    @AppStorage(AppSettingsKey.keyboardMathHelper) var keyboardMathHelper: Bool = true
    @AppStorage(AppSettingsKey.keyboardPrediction) var keyboardPrediction: Bool = true
    @AppStorage(AppSettingsKey.keyboardPredictionOrder) var keyboardPredictionOrder: String =
        WordPredictor.Order.alphabetical.rawValue
    @AppStorage(AppSettingsKey.speechVoiceIdentifier) var voiceIdentifier: String = ""
    @AppStorage(AppSettingsKey.boardLayout) var boardLayoutRaw: String =
        BoardLayout.current().rawValue
    @AppStorage(AppSettingsKey.honorSceneLayouts) var honorSceneLayouts = true
    @AppStorage(AppSettingsKey.imageSet) var imageSetRaw: String = ImageSetID.defaultSet.rawValue

    // Sentence tray timeline settings
    @AppStorage(AppSettingsKey.tileCapPerGroup) var tileCapPerGroup: Int = 4
    @AppStorage(AppSettingsKey.idleDebounceMs) var idleDebounceMs: Int = 2500
    @AppStorage(AppSettingsKey.trayBufferSize) var trayBufferSize: Int = 100
    @AppStorage(AppSettingsKey.autoDoneMs) var autoDoneMs: Int = 30000

    @Environment(TileImageResolver.self) var imageResolver

    @Environment(\.dismiss) var dismiss

    #if DEBUG
    @AppStorage(AppSettingsKey.icloudEnabled) var icloudEnabled: Bool = false
    @State var showResetConfirmation = false
    @State var isResetting = false
    /// The iCloud value awaiting confirmation. Nil when nothing is pending —
    /// deliberately `Bool?` rather than a flag plus a value, because two
    /// separate pieces of state admit a combination that means nothing.
    @State var pendingICloud: Bool?

    #if DEBUG
    /// Outcome of the last CloudKit schema exercise — see CloudKitSchemaExerciser.
    @State var schemaProbeResult: String?
    /// Whether the probe's rows are currently in the store awaiting a console
    /// check. Persisted, because the wait between Populate and Clean Up is a
    /// sync round trip and a look at CloudKit — minutes, possibly a relaunch.
    @AppStorage(AppSettingsKey.schemaProbePopulated) var schemaProbePopulated = false
    #endif
    #endif

    // Shipping surfaces, deliberately outside the DEBUG block above.
    //
    // These three were inside it while being used unguarded by the Activity and
    // Scenes tabs, so **the app did not compile in Release at all** — found
    // 2026-09-17, the first time anything built that configuration. Nothing in
    // the Debug workflow touches it: `xcodebuild build` and `test` both default
    // to Debug, and only an Archive would have caught it, which is the step that
    // produces build 1.
    //
    // The usage report and the activation notice are caregiver-facing features,
    // not development affordances; they were never meant to be in there.

    /// The usage-report share sheet, opened from the Activity tab. Declared here
    /// because the tab lives in an extension and cannot hold its own state.
    @State var showUsageReport = false

    /// What the last scene activation had to repair, warn about, or refuse.
    @State var activationNotice: ActivationNotice?

    /// Shown after activating a scene that was not clean. Identifiable so it can
    /// drive an alert directly, with no separate "is showing" flag to fall out of
    /// step with it.
    struct ActivationNotice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    @State var navigateToNewScene: BlasterScene?
    @State var isCreatingScene = false
    @State var isImportingBoard = false
    /// Boards and Vocabulary's list: filter, search, sort, and whether the
    /// Templates group is open. See `AdminView+ScenesTab.swift`.
    @State var boardFilter: BoardFilter = .all
    @State var boardSearch = ""
    @AppStorage("boardsSortByName") var boardsSortByName = false
    @State var isTemplatesExpanded = false
    @State var importError: String?
    @State var pendingImportURL: ImportSheetURL?
    /// The scene the caregiver is sharing, if any. Drives `ShareBoardSheet`,
    /// which replaced this tab's hand-rolled export + raw ActivityView.
    @State var sceneToShare: BlasterScene?

    @State var isAddingProfile = false
    @State var profileToDelete: ChildProfile?

    /// Mirrors `device.role` for the picker. Lets us intercept a switch to
    /// `.patient` without committing it until the confirmation sheet wraps
    /// the loose ends (PIN setup + API key disposition).
    @State var displayedRole: DeviceRole = .caregiver
    @Environment(AdminRouteCoordinator.self) var adminRoute

    /// Pages pushed on Settings' one stack. Set by hand, and by a TileScript
    /// `screen:` route through `AdminRouteCoordinator`.
    @State var path: [AdminPage] = []

    /// Which collapsible groups are open, on the first screen and on Advanced,
    /// as comma-separated keys. Several can be open at once, and the choice
    /// survives closing Settings. See `expandedBinding(_:)`.
    /// The first-screen row whose page is showing. Nil on iPad shows the
    /// overview: current profile and quick settings.
    @State var selection: AdminPage?
    /// Confirmation before the API key is deleted from the Keychain.
    @State var isRemovingAPIKey = false
    /// AI permission: the disclosure sheet, the turn-off confirmation, and
    /// removing a key that is installed but unused. See `aiFeaturesSection`.
    @State var isShowingAIDisclosure = false
    /// Provider Settings on the AI page starts folded.
    @State var isProviderExpanded = false
    @State var isConfirmingAIRevoke = false
    @State var isRemovingDormantKey = false
    /// Admin → Device → "Install key from file…".
    @State var isPickingKeyFile = false
    @State var keyFileToInstall: ImportSheetURL?

    /// Set when "Lock Admin" is switched on with no PIN stored, so the PIN is
    /// chosen there and then rather than at the next gate.
    @State var isEnrollingPIN = false
    @State var pendingPatientTransition = false
    @State var pendingCaregiverTransition = false

    /// Whether the bundled Core-First content differs from what's installed.
    /// System-owned scene the caregiver tried to edit. Drives the clone-on-write
    /// confirmation; on confirm we take an editable copy and open that instead.
    @State var sceneToClone: BlasterScene?
    /// The board whose pages are being recorded.
    @State var sceneToRecord: BlasterScene?
    /// A template being deleted while other scenes are built on it: the
    /// warning names them before anything goes (`TemplateRemoval`).
    @State var templateToDelete: BlasterScene?
    /// A board waiting on the delete confirmation, and what would go with it.
    @State var sceneToDelete: BlasterScene?
    @State var sceneDeleteFootprint = FootprintPlan(owner: "")

    /// DEBUG only; always false in a shipping build.
    var envKeyOverride: Bool {
        OpenAIKeyVault.environmentOverride() != nil
    }


    var body: some View {
        // One list with pages pushed from it, in place of five tabs. See
        // `AdminView+Root.swift` for the layout and why.
        let stack = settingsSplit
        settingsLifecycle(deviceModals(scenesModals(profilesModals(stack))))
            .sheet(isPresented: $showUsageReport) { UsageReportSheet() }
            // Activation happens on the first screen, on Board and on My
            // Boards; the alert sits above all of them so a page popping
            // cannot tear it down.
            .alert(item: $activationNotice) { notice in
                Alert(title: Text(notice.title),
                      message: Text(notice.message),
                      dismissButton: .default(Text("OK")))
            }
            // Where a Patient device's caregiver meets the one-time ask — the
            // child's board never shows it. Not while a demo is being captured.
            .modifier(AIConsentPrompt(
                isEnabled: !UserDefaults.standard.bool(forKey: AppSettingsKey.demoMode)))
    }

    // MARK: - Tile Lookup

    var tileLookup: [String: TileModel] {
        Dictionary(allTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func tileSelections(for entry: SentenceCache) -> [TileSelection] {
        entry.tileKeys.compactMap { key in
            guard let tile = tileLookup[key] else { return nil }
            return TileSelection(from: tile)
        }
    }

    // MARK: - Shared toolbar

    @ToolbarContentBuilder
    var adminDoneToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Done") { dismiss() }
        }
        ToolbarItem(placement: .primaryAction) {
            EmptyView()
        }
    }
}

#Preview {
    AdminView()
        .previewEnvironment()
}
