// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  PackImportSheet.swift
//  claudeBlast
//
//  Confirm-before-import preview for a .blasterpack file.
//

import SwiftUI
import SwiftData
import UIKit

/// Routes an incoming file to the sheet that understands it.
///
/// A scene, a pack and a colorway arrive by the identical road — a file open, an
/// iMessage attachment, the in-app picker — and differ only in what they mean.
/// One view owns that decision so no caller has to repeat it, and so a file with
/// the wrong extension fails with an explanation rather than a decode error.
struct ImportRouteSheet: View {
    let url: URL
    let onDismiss: () -> Void

    /// Which importer a file belongs to.
    ///
    /// Split out from the body so the decision can be tested. It is the one of
    /// the four registration places with no other guard on it: `Info.plist` and
    /// `canOpen` are checked against each other by `FileFormatRegistrationTests`,
    /// but a format that reaches here without a case falls through to `.scene`
    /// and reports a parse error about a file that is perfectly fine.
    enum Route: Equatable {
        case scene, pack, kit, colorway, giftedKey, recordings
        /// `blasterai://kits/<id>`: a kit in our directory, not a file.
        case kitLink(String)
    }

    static func route(for url: URL) -> Route {
        if let kitID = KitLink.kitID(in: url) { return .kitLink(kitID) }
        switch url.pathExtension.lowercased() {
        case BlasterSceneFormat.fileExtension, BlasterSceneFormat.legacyFileExtension: return .scene
        case BlasterPackFormat.fileExtension:     return .pack
        case BlasterKitFormat.fileExtension:      return .kit
        case BlasterColorwayFormat.fileExtension: return .colorway
        case BlasterKeyFormat.fileExtension:      return .giftedKey
        case BlasterSoundsFormat.fileExtension:   return .recordings
        default:                                  return .scene
        }
    }

    var body: some View {
        switch Self.route(for: url) {
        case .pack:      PackImportSheet(url: url, onDismiss: onDismiss)
        // A kit adds boards and changes what words say on every board that
        // depends on it, so it takes the same proof as opening Admin.
        case .kit:
            if KitsFeature.isOn {
                AdminGate { KitImportSheet(url: url, onDismiss: onDismiss) }
            } else {
                KitsOffSheet(onDismiss: onDismiss)
            }
        case .kitLink(let kitID):
            if KitsFeature.isOn {
                AdminGate { KitLinkSheet(kitID: kitID, onDismiss: onDismiss) }
            } else {
                KitsOffSheet(onDismiss: onDismiss)
            }
        case .colorway:  ColorwayImportSheet(url: url, onDismiss: onDismiss)
        case .giftedKey:
            // A key costs someone money. On a Patient device a child could tap
            // the file as easily as an adult, so installing one takes the same
            // proof as opening Admin. AdminGate passes straight through on a
            // device with no gate — every Caregiver device, and any device
            // still in onboarding.
            AdminGate { GiftedKeyImportSheet(url: url, onDismiss: onDismiss) }
        // Recordings change what words say, on every board that plays them.
        case .recordings: AdminGate { RecordingsImportSheet(url: url, onDismiss: onDismiss) }
        case .scene:     SceneImportSheet(url: url, onDismiss: onDismiss)
        }
    }
}

struct PackImportSheet: View {
    let url: URL
    let onDismiss: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(TileImageResolver.self) private var resolver

    @State private var pack: ExportablePack?
    @State private var error: String?
    @State private var result: PackImporter.ImportResult?

    /// Words the device already has — their identity will not be touched.
    @State private var knownKeys: Set<String> = []
    /// Whether this pack is new here, an update, or this device's own.
    @State private var standing: PackImporter.Standing = .new

    var body: some View {
        NavigationStack {
            Group {
                if let error {
                    ContentUnavailableView("Import Failed", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else if let result {
                    resultView(result)
                } else if let pack {
                    preview(pack)
                } else {
                    ProgressView("Loading pack…")
                }
            }
            .navigationTitle("Add Words")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? "Cancel" : "Done") { onDismiss() }
                }
                if let pack, result == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") { performImport(pack) }
                    }
                }
            }
        }
        .task { load() }
    }

    // MARK: - Preview

    @ViewBuilder
    private func preview(_ pack: ExportablePack) -> some View {
        let newWords = pack.words.filter { !knownKeys.contains($0.key) }
        let existing = pack.words.filter { knownKeys.contains($0.key) }

        List {
            if let prompt = standingPrompt {
                Section {
                    Label(prompt.title, systemImage: "info.circle.fill")
                        .font(.headline)
                    Text(prompt.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                LabeledContent("Pack", value: pack.displayName)
                if let author = pack.authorName, !author.isEmpty {
                    LabeledContent("From", value: author)
                }
                if let scene = pack.sourceScene, !scene.isEmpty {
                    LabeledContent("Made for", value: scene)
                }
            } footer: {
                // Say plainly what this does and does not do. A caregiver who
                // expects a ready-made page and gets loose words has been
                // surprised by the app, which is the one thing an AAC tool
                // cannot afford to do.
                Text("These words join your vocabulary with their pictures. No page or board is created — you can build one from them whenever you like, using **New Page → From a pack**.")
            }

            if !newWords.isEmpty {
                Section("Adds \(newWords.count) word\(newWords.count == 1 ? "" : "s")") {
                    ForEach(newWords, id: \.key) { word in
                        wordRow(word)
                    }
                }
            }

            if !existing.isEmpty {
                Section {
                    ForEach(existing, id: \.key) { word in
                        wordRow(word)
                    }
                } header: {
                    Text("Already in your vocabulary")
                } footer: {
                    Text("These stay exactly as they are. Pictures are added only for styles you have none for.")
                }
            }
        }
    }

    /// What the sheet says first when this pack is already here: a newer copy
    /// of one received before, or this device's own pack coming back.
    private var standingPrompt: (title: String, detail: String)? {
        switch standing {
        case .new:
            return nil
        case .update(let name, let received, let from, let to):
            let when = received.formatted(date: .abbreviated, time: .omitted)
            var detail = "You received it on \(when). Adding this file updates it"
            if let from, let to { detail += " from version \(from) to \(to)" }
            detail += ". Words already in your vocabulary stay as they are."
            return ("\u{201C}\(name)\u{201D} is already here", detail)
        case .ownPack(let name):
            return ("\u{201C}\(name)\u{201D} was made on this device",
                    "Its words are already in your vocabulary. Adding it lists it with the packs you\u{2019}ve received.")
        }
    }

    private func wordRow(_ word: ExportablePackWord) -> some View {
        HStack(spacing: 12) {
            packArtThumbnail(word)
            VStack(alignment: .leading, spacing: 2) {
                Text(word.displayName.isEmpty ? word.key : word.displayName)
                Text(word.wordClass)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The picture this word will actually have **on this device**.
    ///
    /// It used to show `word.art?.first` — the first embedded variant, sorted by
    /// set id, which is an arbitrary one of the *sender's* styles. That was wrong
    /// twice over: a preview in the sender's skin misrepresents what the
    /// recipient is about to get, and system words carry no embedded art at all
    /// (deliberately — the recipient already ships it), so most rows drew an
    /// empty grey box.
    ///
    /// So: resolve locally first, which covers every word this device already
    /// has, and fall back to the embedded art only for a genuinely new word —
    /// preferring the entry for the style the recipient is actually using.
    @ViewBuilder
    private func packArtThumbnail(_ word: ExportablePackWord) -> some View {
        if let image = localArt(for: word.key) ?? embeddedArt(word) {
            Image(uiImage: image)
                .resizable().scaledToFit()
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(.quaternary)
                .frame(width: 40, height: 40)
        }
    }

    /// Art already on this device, in the recipient's own style.
    private func localArt(for key: String) -> UIImage? {
        resolver.image(for: key, in: resolver.activeSet)
            ?? resolver.image(for: key, in: ImageSetID.universalBackfill)
    }

    /// Art carried by the file, preferring the recipient's active style so a new
    /// word previews as close to its eventual appearance as the pack allows.
    private func embeddedArt(_ word: ExportablePackWord) -> UIImage? {
        let art = word.art ?? []
        let preferred = art.first { $0.imageSet == resolver.activeSet.rawValue }
            ?? art.first { $0.imageSet == ImageSetID.universalBackfill.rawValue }
            ?? art.first
        let encoded = preferred?.imageData ?? word.imageData
        guard let encoded, let data = Data(base64Encoded: encoded) else { return nil }
        return UIImage(data: data)
    }

    // MARK: - Result

    @ViewBuilder
    private func resultView(_ result: PackImporter.ImportResult) -> some View {
        List {
            Section {
                LabeledContent("Added", value: "\(result.newWordCount) new word\(result.newWordCount == 1 ? "" : "s")")
                if result.existingWordCount > 0 {
                    LabeledContent("Already had", value: "\(result.existingWordCount)")
                }
                if !result.artUpdatedKeys.isEmpty {
                    LabeledContent("Pictures added", value: "\(result.artUpdatedKeys.count)")
                }
            } header: {
                Text(result.wasUpdate ? "Pack updated" : "Pack added")
            } footer: {
                Text("Find these words under **\(result.pack.displayName)** in the tile picker, or start a board from them with **New Board from Collections**.")
            }

            if !result.oversizedImages.isEmpty {
                Section("Pictures skipped") {
                    ForEach(result.oversizedImages, id: \.self) { key in
                        Text(key).font(.callout)
                    }
                }
            }
        }
    }

    // MARK: - Work

    private func load() {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try PackImporter.preview(data)
            let deviceTiles = (try? modelContext.fetch(FetchDescriptor<TileModel>())) ?? []
            knownKeys = Set(deviceTiles.map(\.key))
            standing = PackImporter.standing(of: decoded, context: modelContext)
            pack = decoded
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func performImport(_ pack: ExportablePack) {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let imported = try PackImporter.importJSON(data, context: modelContext)
            // Newly arrived art is invisible until the resolver drops its
            // negative caches — it remembers which keys had no variant.
            for key in imported.artUpdatedKeys {
                resolver.invalidateVariants(for: key)
                resolver.invalidatePhoto(for: key)
            }
            // New tiles can carry an art alias, so the cached table is stale.
            resolver.invalidateAliases()
            result = imported
        } catch {
            self.error = error.localizedDescription
        }
    }
}
