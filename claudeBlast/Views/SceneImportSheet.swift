// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  SceneImportSheet.swift
//  claudeBlast
//
//  Confirm-before-import preview for a .blasterscene file (file open / iMessage
//  share / in-app picker). Shows what the import adds — new words, auto-filled
//  art for words you have without an image — and asks per-word consent before
//  replacing any image you already customized.
//

import SwiftUI
import SwiftData
import UIKit

struct SceneImportSheet: View {
    let url: URL
    let onDismiss: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale
    @Environment(TileImageResolver.self) private var resolver

    @State private var preview: ExportableScene?
    @Query(sort: \ChildProfile.displayName) private var profiles: [ChildProfile]
    /// Profiles whose Me page now includes the Me page just imported.
    @State private var includedFor: Set<String> = []
    /// Profiles whose Me page could not include it, because it already
    /// includes that profile's page (a loop).
    @State private var refusedFor: Set<String> = []
    @State private var error: String?
    @State private var importResult: SceneImporter.ImportResult?

    // Analysis vs this device's vocabulary.
    @State private var newWords: [ExportableTile] = []
    @State private var fillWords: [ExportableTile] = []
    /// New words that are another copy of a word already here under the
    /// board's language prefix (`ny-people` beside `people`): how boards were
    /// built before pictures came by look. A file full of them is out of date.
    @State private var forkCount = 0
    @State private var collisions: [ExportableTile] = []
    /// Device's current image for each collision key (the "Yours" thumbnail).
    @State private var deviceImage: [String: UIImage] = [:]
    /// Per-collision choice: true = take the shared image, false = keep yours.
    @State private var useShared: [String: Bool] = [:]
    /// Words whose pictures here differ and were not brought by this board.
    @State private var artChanges: [ExportableTile] = []
    /// Take the board's pictures for `artChanges`. Off: yours are kept.
    @State private var replaceArt = false

    /// Conflict detected before writing (an update to a locally-edited scene).
    @State private var conflict: SceneImporter.SceneImportConflict = .none
    /// The level Replace Mine moves the board from and to, when it changes it.
    @State private var levelChange: (yours: Int, file: Int)?
    /// The resolution actually applied — for the result banner's wording.
    @State private var lastResolution: SceneImporter.SceneImportResolution?
    /// Receiver's local "from …" tag for an import that carried no author.
    @State private var receiverLabel: String = ""

    var body: some View {
        NavigationStack {
            Group {
                if let error {
                    ContentUnavailableView("Import Failed", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else if let preview {
                    importPreview(preview)
                } else {
                    ProgressView("Loading board…")
                }
            }
            .navigationTitle("Import Board")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onDismiss() }
                }
            }
        }
        .task { loadPreview() }
    }

    // MARK: - Preview

    @ViewBuilder
    private func importPreview(_ scene: ExportableScene) -> some View {
        VStack(spacing: 0) {
            List {
                Section {
                    LabeledContent("Name", value: scene.name)
                    if !scene.description.isEmpty {
                        LabeledContent("Description", value: scene.description)
                    }
                    // So a file for the wrong place, or an out-of-date copy,
                    // shows before it is imported.
                    if let language = scene.language, !language.isEmpty {
                        LabeledContent("Language", value: BoardLanguage.displayName(language))
                        LabeledContent("Pictures", value: BoardLanguage.lookName(BoardLanguage.look(language)))
                    }
                    LabeledContent("Pages", value: "\(scene.pages.count)")
                    let tileCount = scene.pages.reduce(0) { $0 + $1.tiles.count }
                    LabeledContent("Tiles", value: "\(tileCount)")
                }

                if !newWords.isEmpty {
                    Section {
                        thumbStrip(newWords)
                    } header: {
                        Label("Adds \(newWords.count) new word\(newWords.count == 1 ? "" : "s") to your vocabulary",
                              systemImage: "sparkles")
                    } footer: {
                        if forkCount > 0 {
                            Text("\(forkCount) of these copy a word you already have under another name. Boards made before pictures came by place were built that way: ask for a newer copy of this file.")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if !fillWords.isEmpty {
                    Section {
                        thumbStrip(fillWords)
                    } header: {
                        // These words are already here, most with pictures of
                        // their own: the file brings more (another tile style,
                        // or another place's look), never replacing one.
                        let looks = Set(fillWords.flatMap { ($0.art ?? []).compactMap(\.look) }.filter { !$0.isEmpty })
                        if looks.count == 1, let look = looks.first {
                            Label("Brings \(BoardLanguage.lookName(look)) pictures for \(fillWords.count) word\(fillWords.count == 1 ? "" : "s") you have",
                                  systemImage: "photo.badge.plus")
                        } else {
                            Label("Brings pictures for \(fillWords.count) word\(fillWords.count == 1 ? "" : "s") you have",
                                  systemImage: "photo.badge.plus")
                        }
                    }
                }

                if !collisions.isEmpty {
                    Section {
                        ForEach(collisions, id: \.key) { tile in
                            collisionRow(tile)
                        }
                    } header: {
                        Label("\(collisions.count) word\(collisions.count == 1 ? "" : "s") already have your own image",
                              systemImage: "exclamationmark.2")
                    } footer: {
                        Text("Choose which image to keep. Your image is kept unless you pick the shared one.")
                    }
                }

                if !artChanges.isEmpty {
                    Section {
                        thumbStrip(artChanges)
                        Toggle("Use the board's pictures", isOn: $replaceArt)
                    } header: {
                        Label("\(artChanges.count) word\(artChanges.count == 1 ? " has" : "s have") a different picture here",
                              systemImage: "photo.on.rectangle.angled")
                    } footer: {
                        Text("These pictures were made on this device or came from another board. They are kept unless you turn this on. Pictures this board brought before are updated without asking.")
                    }
                }

                if newWords.isEmpty && fillWords.isEmpty && collisions.isEmpty && artChanges.isEmpty {
                    Section {
                        Label("No vocabulary changes — everything is already on this device.",
                              systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let result = importResult {
                importResultBanner(result)
            } else {
                importActions()
            }
        }
    }

    /// Bottom action area: a single Import button, or — when this file updates a
    /// scene the receiver has locally edited — a keep-mine / take-update /
    /// keep-both prompt.
    @ViewBuilder
    private func importActions() -> some View {
        VStack(spacing: 10) {
            if let prompt = conflictPrompt {
                VStack(alignment: .leading, spacing: 3) {
                    Label(prompt.title, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline).foregroundStyle(.orange)
                    Text(prompt.detail)
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button { performImport(resolution: .keepBoth) } label: {
                    Label("Keep Both", systemImage: "plus.square.on.square").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Button(role: .destructive) { performImport(resolution: .takeUpdate) } label: {
                    Label("Replace Mine with the Update", systemImage: "arrow.down.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).controlSize(.large)
                if let change = levelChange {
                    Text("Replace Mine moves the board from level \(change.yours) to the file\u{2019}s level \(change.file).")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { performImport(resolution: .keepMine) } label: {
                    Label("Keep Mine (skip the update)", systemImage: "hand.raised").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).controlSize(.large)
            } else {
                Button { performImport() } label: {
                    Label("Import Board", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .padding()
    }

    /// What the import prompt says: edited since it arrived, or a board that
    /// was never received here (likely the importer's own, coming back).
    private var conflictPrompt: (title: String, detail: String)? {
        switch conflict {
        case .none:
            return nil
        case .modifiedExisting(let name):
            return (String(localized: "You've edited your copy of \u{201C}\(name)\u{201D}", in: locale),
                    String(localized: "This file is a newer version. Choose what to do with your edited copy:", in: locale))
        case .neverImported(let name):
            return (String(localized: "\u{201C}\(name)\u{201D} is already on this device", in: locale),
                    String(localized: "This file is another version of it. Choose what to do with the one you have:", in: locale))
        }
    }

    /// Horizontal strip of word thumbnails (shared image or letter placeholder).
    @ViewBuilder
    private func thumbStrip(_ tiles: [ExportableTile]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(tiles, id: \.key) { tile in
                    VStack(spacing: 3) {
                        thumb(sharedImage(tile), wordClass: tile.wordClass, name: tile.displayName)
                        Text(tile.displayName)
                            .font(.system(size: 9, weight: .medium))
                            .lineLimit(1).frame(width: 56)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// A collision row: the word, with tappable Yours / Shared image choices.
    @ViewBuilder
    private func collisionRow(_ tile: ExportableTile) -> some View {
        let shared = useShared[tile.key] ?? false
        VStack(alignment: .leading, spacing: 6) {
            Text(tile.displayName).font(.subheadline.weight(.medium))
            HStack(spacing: 16) {
                choice(label: "Yours", image: deviceImage[tile.key], wordClass: tile.wordClass,
                       name: tile.displayName, selected: !shared) { useShared[tile.key] = false }
                choice(label: "Shared", image: sharedImage(tile), wordClass: tile.wordClass,
                       name: tile.displayName, selected: shared) { useShared[tile.key] = true }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func choice(label: String, image: UIImage?, wordClass: String, name: String,
                        selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                thumb(image, wordClass: wordClass, name: name)
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .stroke(selected ? Color.accentColor : .clear, lineWidth: 3))
                Label(label, systemImage: selected ? "checkmark.circle.fill" : "circle")
                    .font(.caption2)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func thumb(_ image: UIImage?, wordClass: String, name: String) -> some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(TileColorResolver.color(forWordClass: wordClass))
                    .overlay {
                        Text(String(name.prefix(1)).uppercased())
                            .font(.headline).bold().foregroundStyle(.white)
                    }
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// Anything the caregiver should know landed differently from what the
    /// sender presumably meant. Not fatal — the scene imported — but the banner
    /// must not read as an unqualified success when it is one of these.
    private func problems(_ result: SceneImporter.ImportResult) -> [String] {
        var lines: [String] = []
        if !result.skippedKeys.isEmpty {
            lines.append("\(result.skippedKeys.count) word\(result.skippedKeys.count == 1 ? "" : "s") "
                         + "not on this device, left out: \(result.skippedKeys.joined(separator: ", "))")
        }
        for warning in result.warnings {
            switch warning {
            case .noReachableWords:
                lines.append("Nothing on this board can be pressed — every cell is a gap or is concealed. "
                             + "That may be deliberate; reveal words in the page editor when you're ready.")
            case .missingWords(let keys):
                lines.append("Words this board points at that aren't here: \(keys.joined(separator: ", "))")
            }
        }
        if !result.oversizedImages.isEmpty {
            lines.append("\(result.oversizedImages.count) image\(result.oversizedImages.count == 1 ? " was" : "s were") "
                         + "too large and were not copied.")
        }
        return lines
    }

    @ViewBuilder
    private func importResultBanner(_ result: SceneImporter.ImportResult) -> some View {
        let problems = problems(result)
        let isClean = problems.isEmpty
        VStack(alignment: .leading, spacing: 4) {
            Label(isClean ? bannerTitle(result) : String(localized: "\(bannerTitle(result)) — check this one", in: locale),
                  systemImage: isClean ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(isClean ? .green : .orange).font(.headline)
            if result.wasUpdate {
                Text("This board was already on your device (matched by id) — refreshed in place, not duplicated.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let kept = result.keptLevel {
                Text("Kept your level \(kept).").font(.caption).foregroundStyle(.secondary)
            }
            if result.newTileCount > 0 {
                Text("\(result.newTileCount) new word\(result.newTileCount == 1 ? "" : "s") added").font(.caption)
            }
            if !result.imageUpdatedKeys.isEmpty {
                Text("\(result.imageUpdatedKeys.count) image\(result.imageUpdatedKeys.count == 1 ? "" : "s") updated").font(.caption)
            }
            ForEach(problems, id: \.self) { line in
                Text(line).font(.caption).foregroundStyle(.orange)
            }
            if MeScene.isMeScene(result.scene), result.scene.isImported {
                includeOffer(result.scene)
            }
            // The file carried no author — let the receiver tag who it's from
            // ("from Greta"), like naming a contact. Optional; saved on Done too.
            if result.needsReceiverLabel {
                Divider().padding(.vertical, 2)
                Text("This board didn't include an author. Tag who it's from (optional):")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("e.g. from Greta", text: $receiverLabel)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.words)
                    .onSubmit { saveReceiverLabel(result.scene) }
            }
            HStack {
                Button("Done") {
                    if result.needsReceiverLabel { saveReceiverLabel(result.scene) }
                    onDismiss()
                }
                .buttonStyle(.bordered)
                // Offered only alongside a problem, and only for a scene this
                // import created. On an update it would delete the caregiver's
                // own board and could not put the old version back.
                if !problems.isEmpty && result.isUndoable {
                    Button("Delete Import", role: .destructive) { undoImport(result) }
                        .buttonStyle(.bordered)
                }
            }
            .padding(.top, 4)
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(.green.opacity(0.1)))
        .padding(.horizontal)
    }

    // MARK: - Data

    private func sharedImage(_ tile: ExportableTile) -> UIImage? {
        guard let b64 = tile.imageData, let data = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: data)
    }

    private func loadPreview() {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let scene = try SceneImporter.preview(data)
            preview = scene
            // Detect (without writing) whether this updates a scene the receiver
            // has locally edited — so we can prompt instead of clobbering.
            conflict = SceneImporter.conflict(for: data, context: modelContext)
            levelChange = SceneImporter.levelChange(for: data, context: modelContext)

            let deviceTiles = (try? modelContext.fetch(FetchDescriptor<TileModel>())) ?? []
            let variants = (try? modelContext.fetch(FetchDescriptor<TileArtVariant>())) ?? []
            let analysis = SceneImporter.analyze(scene, deviceTiles: deviceTiles, variants: variants)
            newWords = analysis.newWords
            fillWords = analysis.fillWords
            collisions = analysis.collisions
            artChanges = analysis.artChanges

            let byKey = Dictionary(deviceTiles.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            forkCount = SceneImporter.languageForks(newWords.map(\.key), language: scene.language ?? "",
                                                    existing: Set(byKey.keys))
            for tile in collisions {
                if let data = byKey[tile.key]?.userImageData, let img = UIImage(data: data) {
                    deviceImage[tile.key] = img
                }
            }
            useShared = Dictionary(collisions.map { ($0.key, false) }, uniquingKeysWith: { first, _ in first })
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func performImport(resolution: SceneImporter.SceneImportResolution? = nil) {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let accepted = Set(useShared.filter { $0.value }.map { $0.key })
            let result = try SceneImporter.importJSON(
                data, context: modelContext,
                sourceURL: url.scheme == "https" ? url.absoluteString : "",
                acceptedImageCollisions: accepted,
                replaceArt: replaceArt,
                resolution: resolution)
            // Re-render any tiles whose image was filled or replaced. Per-set
            // art is cached under the picture's key, which may be an alias, so
            // a replaced picture clears the whole art cache.
            for key in result.imageUpdatedKeys { resolver.invalidatePhoto(for: key) }
            if !result.imageUpdatedKeys.isEmpty { resolver.invalidateSyncedArt() }
            // And drop the art-alias table: an imported scene mints tiles whose
            // picture lives under another key — every page link for a bundled
            // pack points at `packcover_<slug>`. The table is loaded once, so
            // without this those tiles draw letter placeholders until relaunch.
            resolver.invalidateAliases()
            lastResolution = resolution
            importResult = result
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// A Me page from someone else is added to a profile's Me page rather
    /// than used as a board: "Add to Aubrey's Me Page". A page a profile
    /// already reaches — included directly, or through a page it includes,
    /// as Room 4 is through Aubrey — is listed as already there: an update to
    /// it has applied, and nothing more is asked.
    @ViewBuilder
    private func includeOffer(_ received: BlasterScene) -> some View {
        let byID = { (id: String) in
            (try? modelContext.fetch(FetchDescriptor<BlasterScene>(
                predicate: #Predicate { $0.sceneID == id })))?.first
        }
        // Never a page into itself: the caregiver profile's Me page has the
        // same id on every device, so a file of it is that page, not another.
        let candidates = profiles.filter { MeScene.sceneID(forProfileID: $0.id) != received.sceneID }
        let reached = candidates.filter { profile in
            includedFor.contains(profile.id)
                || byID(MeScene.sceneID(forProfileID: profile.id)).map {
                    MeScene.layers(of: $0, find: byID).contains { $0.sceneID == received.sceneID }
                } == true
        }
        let reachedIDs = Set(reached.map(\.id))
        Divider().padding(.vertical, 2)
        if !reached.isEmpty {
            Label("Part of " + ListFormatter.localizedString(byJoining: reached.map { $0.possessive == "Your" ? "your" : $0.possessive })
                  + " Me page" + (reached.count == 1 ? "" : "s") + ". Changes in it apply there now.",
                  systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        }
        let others = candidates.filter { !reachedIDs.contains($0.id) }
        if !others.isEmpty {
            Text("A Me page adds its words and folders to the Me page of a profile on this device.")
                .font(.caption).foregroundStyle(.secondary)
        }
        ForEach(others) { profile in
            Button {
                let me = MeScene.ensure(profileID: profile.id, context: modelContext)
                if MeScene.addInclude(received, to: me, find: byID) {
                    try? modelContext.save()
                    includedFor.insert(profile.id)
                } else {
                    refusedFor.insert(profile.id)
                }
            } label: {
                Label("Add to \(profile.possessive) Me Page", systemImage: "plus.circle")
            }
            .font(.subheadline)
            if refusedFor.contains(profile.id) {
                Text("Can\u{2019}t add: this Me page already includes \(profile.possessiveAlone).")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func bannerTitle(_ result: SceneImporter.ImportResult) -> String {
        switch lastResolution {
        case .keepMine: return String(localized: "Kept Your Version", in: locale)
        case .keepBoth: return String(localized: "Imported as a Copy", in: locale)
        default:        return String(localized: result.wasUpdate ? "Updated" : "Imported", in: locale)
        }
    }

    private func saveReceiverLabel(_ scene: BlasterScene) {
        scene.receivedLabel = receiverLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        try? modelContext.save()
    }

    private func undoImport(_ result: SceneImporter.ImportResult) {
        do {
            try SceneImporter.undo(result, context: modelContext)
            try? modelContext.save()
            onDismiss()
        } catch {
            // Leave the sheet up. The scene is still there and still usable —
            // saying nothing and dismissing would look like the delete worked.
            self.error = error.localizedDescription
        }
    }
}
