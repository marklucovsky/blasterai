// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  claudeBlastApp.swift
//  claudeBlast
//
//  Created by MARK LUCOVSKY on 2/5/26.
//

import SwiftUI
import SwiftData
import AVFoundation

@main
struct claudeBlastApp: App {
    private let modelContainer: ModelContainer
    @State private var sentenceEngine: SentenceEngine
    @State private var navigationCoordinator = NavigationCoordinator()
    @State private var scriptRunner = TileScriptRunner()
    @State private var scriptRecorder = TileScriptRecorder()
    @State private var imageResolver = TileImageResolver()
    @State private var profileResolver = ChildProfileResolver()
    @State private var sceneArtCoordinator = SceneArtCoordinator()
    @State private var caregiverMenu = CaregiverMenuCoordinator()
    @State private var adminRoute = AdminRouteCoordinator()
    @State private var syncCoordinator = CloudKitSyncCoordinator()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Register fallback defaults for any keys the engine reads via
        // UserDefaults.standard directly (not via @AppStorage). @AppStorage's
        // default applies only when *reading* through the wrapper — the engine
        // bypasses it, so an unset key returns 0 and engine paths that treat
        // 0 as "disabled" (notably autoDoneMs) end up never firing. Register
        // here so the engine and AdminView see the same defaults.
        UserDefaults.standard.register(defaults: [
            AppSettingsKey.autoDoneMs: 30000,
            AppSettingsKey.idleDebounceMs: 2500,
            AppSettingsKey.trayBufferSize: 100,
            AppSettingsKey.tileCapPerGroup: 4,
        ])
        // iCloud sync default depends on build:
        // - RELEASE: ON. For an AAC app whose threat model is "stop a curious
        //   child," cross-device sync (reinstall recovers data, therapist's
        //   iPad + family iPhone stay in sync, reduces PIN-loss blast radius)
        //   outweighs the marginal privacy concern of the user's own iCloud.
        // - DEBUG: OFF. Local-only store makes testing deterministic — a
        //   factory reset stays local and nothing re-syncs test data back, and
        //   it avoids a dev device clobbering a synced device on the same
        //   account. Toggle in Admin to exercise sync explicitly.
        #if DEBUG
        UserDefaults.standard.register(defaults: [AppSettingsKey.icloudEnabled: false])
        #else
        UserDefaults.standard.register(defaults: [AppSettingsKey.icloudEnabled: true])
        #endif

        // Has this app ever run on this device before?
        //
        // Read **here**, before bootstrap, because bootstrap sets the flag — by
        // the time the key handling further down runs, a fresh install looks
        // exactly like an old one.
        //
        // UserDefaults goes when the app is deleted. The Keychain does not.
        let hasRunHereBefore = UserDefaults.standard.bool(forKey: AppSettingsKey.bootstrapInstalled)

        // Return disk freed by a previous launch's compaction. This is the ONLY
        // moment it can happen: SQLite will not truncate a database file that
        // another connection has open, so it must precede the ModelContainer.
        MetricCompactor.reclaimPendingSpace()

        let icloudEnabled = UserDefaults.standard.bool(forKey: AppSettingsKey.icloudEnabled)
        let container = setModelContainer(icloudEnabled: icloudEnabled)
        self.modelContainer = container

        // Bootstrap only on first launch (or after a forced version bump).
        // Always wipe first — on a fresh store this is a no-op; on a version
        // bump it prevents duplicate records when re-seeding from the bundle.
        // Context-aware: the flag alone can outlive the store it describes.
        if BootstrapLoader.needsBootstrap(context: container.mainContext) {
            // Under CloudKit, a second device may already hold the synced dataset
            // by the time it launches (the seed-once flag is local-only). Don't
            // seed a duplicate full copy — adopt the synced one. Best-effort: if
            // the initial import hasn't landed yet the device still seeds, and
            // CloudKitDedupReconciler collapses the resulting duplicates below.
            if BootstrapLoader.storeAlreadySeeded(context: container.mainContext) {
                // Seeding was skipped, so this device has NOT applied the current
                // bundle — don't stamp its hash. Stamping here would make the
                // bundle-update check below a no-op and swallow the update.
                BootstrapLoader.markBootstrapComplete(appliedBundledContent: false)
            } else {
                BootstrapLoader.wipeAllData(context: container.mainContext)
                _ = BootstrapLoader.loadDefaultVocabulary(context: container.mainContext)
                BootstrapLoader.markBootstrapComplete()
            }
        }

        // Push a newer bundled system board silently. This is only safe — and is
        // the reason it's automatic rather than a prompt — because system scenes
        // are immutable (`BlasterScene.isSystemOwned`): there is no caregiver work
        // inside one to lose, since edits go to a clone. It replaces the old
        // "Update Available" affordance, which asked permission and offered to
        // save a copy first, and which a naive user could decline forever.
        // No-op on a fresh bootstrap (markBootstrapComplete stamps the hash).
        if BootstrapLoader.isBundleUpdateAvailable() {
            BootstrapLoader.updateSystemScene(context: container.mainContext)
        }
        BootstrapLoader.restoreRetiredPackWords(context: container.mainContext)

        ProfileMigration.ensureProfilesAfterBootstrap(context: container.mainContext)

        // An unattended run cannot tap through onboarding, and onboarding is
        // the first thing a fresh install shows — so `-TileScriptAutorun` marks
        // the device set up. Launch-argument only: it cannot be left switched on
        // and does not exist for anyone who did not type it.
        if TileScriptView.autorunScriptName != nil {
            let device = DeviceProfileStore.ensure(context: container.mainContext)
            if !device.onboardingCompleted {
                device.onboardingCompleted = true
                device.modifiedAt = .now
                try? container.mainContext.save()
            }
        }

        // One-time: mark bundled tiles as system on installs that predate
        // TileModel.isSystem. No-op on fresh bootstraps (already flagged).
        BootstrapLoader.backfillTileProvenance(context: container.mainContext)

        // Collapse any CloudKit multi-device duplicates already present at launch
        // and enforce single-active invariants. Duplicates that arrive later via
        // async CloudKit import are handled by CloudKitSyncCoordinator (below).
        CloudKitDedupReconciler.reconcile(context: container.mainContext)

        // Sweep the sentence cache: drop stale-version and expired entries and
        // enforce the size cap (pinned exempt). Runs after dedup so duplicates
        // are already collapsed before entries are counted. Cheap; every launch.
        let cacheSwept = SentenceCacheManager(modelContext: container.mainContext).evictStale()
        if cacheSwept > 0 {
            try? container.mainContext.save()
        }

        // Keep the device-local usage history inside its space budget. Measures
        // one file and returns; on any real device it is far under the mark and
        // this does nothing at all. See MetricCompactor for why the trigger is
        // measured bytes rather than a calendar. Any space this frees is handed
        // back to the filesystem by reclaimPendingSpace on the NEXT launch.
        // Collect what reclaimPendingSpace freed a moment ago (it ran before the
        // container existed, so it could only park the number). Must come BEFORE
        // run(), which starts a new record and would otherwise leave the previous
        // one permanently missing its second half.
        MetricCompactor.attachPendingReclaim(container: container)
        MetricCompactor.run(container: container)

        // Stamp decentralized identity onto any pre-identity scenes so existing
        // installs show provenance + bind scripts by stable id. Idempotent.
        SceneIdentityBackfill.run(context: container.mainContext)

        // Move any prior UserDefaults-stored API key into the Keychain on
        // the first launch after upgrade. Idempotent; no-op on fresh installs.
        OpenAIKeyVault.migrateFromUserDefaultsIfNeeded()

        // A fresh install must not inherit the last install's key.
        //
        // iOS deletes an app's container and its UserDefaults when the app is
        // removed, but **not its Keychain items**. So a reinstall silently comes
        // up holding whatever key was there before, and nothing on screen says
        // so: onboarding's key field starts empty, so the caregiver is looking
        // at a blank field while the vault is full.
        //
        // Found 2026-09-17: on a fresh install, tapping "Someone sent me a key
        // file" in onboarding answered "this device already has a key". It did.
        //
        // The dialog was the small half. The real one is that an iPad passed to
        // another child, or handed back by the therapist who lent it, keeps
        // billing the previous family's OpenAI account — invisibly, because
        // nothing in a fresh setup ever mentions a key that is already there.
        // `AdminView+DeviceTab` names that exact handover as why Remove exists;
        // it just could not help someone who had no idea there was anything to
        // remove.
        //
        // Gated on a flag read before bootstrap, so an *upgrade* — where
        // UserDefaults survives and the caregiver's key is theirs — is
        // untouched. A genuinely first-ever install has nothing to clear and
        // this is a no-op.
        if OpenAIKeyVault.clearIfInherited(hasRunBefore: hasRunHereBefore) {
            GiftedKeyRecord.clear()
        }

        // Env var wins (DEBUG only, read fresh and never stored), then
        // Keychain, then Mock. The rule lives in `ProviderSelection` rather than here
        // because nothing in an App initializer can be tested, and the keyless
        // branch is the one our own devices never take.
        let selection = ProviderSelection.choose()
        let engine = SentenceEngine(provider: ProviderSelection.makeProvider())
        // A keyless launch is a single-word device, not a device quietly running
        // on the mock. See `ProviderSelection.Choice`.
        engine.isMissingKey = (selection == .noKey)
        // Permission to use whichever key that was. Without it the key is
        // dormant and the board speaks single words. See `AIConsent`.
        engine.loadAIConsent()
        let storedAudio = UserDefaults.standard.object(forKey: AppSettingsKey.audioEnabled)
        engine.audioEnabled = (storedAudio as? Bool) ?? true
        engine.voiceIdentifier = UserDefaults.standard.string(forKey: AppSettingsKey.speechVoiceIdentifier) ?? ""
        self._sentenceEngine = State(initialValue: engine)

        // Restore image set preference. Only restore a set this build can
        // actually resolve: a stored id from a set that has since been removed —
        // or from a build that had one this one doesn't — would otherwise leave
        // every tile falling through to the backfill with no explanation.
        let resolver = TileImageResolver()
        resolver.activeSet = ImageSetID.resolved(
            UserDefaults.standard.string(forKey: AppSettingsKey.imageSet))
        self._imageResolver = State(initialValue: resolver)

        // Configure audio session at launch so speech plays regardless of the
        // ringer/silent switch. .playback bypasses the mute switch; .spokenAudio
        // mode ducks other audio and resumes it after each utterance.
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(
            .playback, mode: .spokenAudio, options: .duckOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    @State private var importCoordinator = ImportCoordinator()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(sentenceEngine)
                .environment(navigationCoordinator)
                .environment(scriptRunner)
                .environment(scriptRecorder)
                .environment(imageResolver)
                .environment(profileResolver)
                .environment(sceneArtCoordinator)
                .environment(caregiverMenu)
                .environment(adminRoute)
                .onAppear {
                    profileResolver.configure(modelContext: modelContainer.mainContext)
                    imageResolver.configure(modelContext: modelContainer.mainContext)
                    // Therapist corrections to a word's part of speech. Loaded
                    // here so the coverage report counts a word the same way the
                    // board colors it — see PartOfSpeechIndex.
                    PartOfSpeechIndex.refreshStored(from: modelContainer.mainContext)
                    // Until this runs, API usage recording is a silent no-op —
                    // never a crash, so previews and tests work unconfigured.
                    UsageRecorder.shared.configure(context: modelContainer.mainContext)
                    sentenceEngine.configure(
                        modelContext: modelContainer.mainContext,
                        profileResolver: profileResolver
                    )
                    scriptRunner.configure(
                        engine: sentenceEngine,
                        coordinator: navigationCoordinator,
                        modelContext: modelContainer.mainContext,
                        resolver: imageResolver
                    )
                    scriptRecorder.configure(engine: sentenceEngine, runner: scriptRunner, coordinator: navigationCoordinator)
                    // Keep collapsing CloudKit duplicates as they arrive via async
                    // import; refresh the active-profile cache if a pass changed it.
                    // Art and photos sync too, and the resolver's negative caches
                    // would otherwise keep showing a placeholder for a word another
                    // device has since illustrated.
                    syncCoordinator.configure(
                        modelContext: modelContainer.mainContext,
                        onRemoteChange: { imageResolver.invalidateSyncedArt() },
                        onReconciled: { profileResolver.refresh() })
                }
                .environment(importCoordinator)
                .onChange(of: scenePhase) { _, phase in
                    // Reliable belt-and-suspenders: remote-change notifications can
                    // be flaky under SwiftData, so reconcile on every foreground too.
                    if phase == .active { syncCoordinator.reconcileSoon() }
                }
                .onOpenURL { url in
                    // Every file format Blaster owns has to be listed here, not
                    // just the scene. A pack arriving from Messages or Files was
                    // silently dropped by this guard — the app opened, nothing
                    // happened, and there was nothing to tell the caregiver why.
                    // `ImportRouteSheet` is what decides which importer handles it.
                    // A blasterai://kits/<id> link takes the same road.
                    guard BlasterFileFormat.canOpen(url) else { return }
                    importCoordinator.pendingURL = url
                }
        }
        .modelContainer(modelContainer)
    }
}
