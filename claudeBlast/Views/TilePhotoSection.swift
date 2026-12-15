// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TilePhotoSection.swift
//  claudeBlast
//
//  Reusable Form section for attaching / removing a caregiver photo on a tile.
//  A photo overrides the tile's picture everywhere it appears (see
//  TileImageResolver) and syncs across the family's devices via CloudKit.
//
//  Presentation split: this section ONLY hosts the PhotosPicker + remove button.
//  Picking reports the chosen image up via `onPick`; the HOST presents the
//  square cropper at its root and commits via `TilePhotoCommit`. Presenting the
//  cropper from inside a Form Section (a non-view anchor) while the system photo
//  picker is still dismissing causes "already presenting" modal conflicts/crashes.
//

import SwiftUI
import SwiftData
import PhotosUI
import UIKit

struct TilePhotoSection: View {
    @Bindable var tile: TileModel
    /// What AI art is of, when it is more than the tile's name: a scene's
    /// description for its cover. Used when no detail is typed.
    var subjectDetail: String = ""
    /// Offers another word's picture. The host presents `ExistingArtPicker`
    /// at its root, as it does the cropper: a sheet anchored in a Form section
    /// came up and was dismissed at once. Nil where the host has its own word
    /// list for that (a cover).
    var onUseExistingArt: (() -> Void)? = nil
    /// Called with a freshly picked (uncropped) image. The host presents the
    /// cropper and, on confirm, calls `TilePhotoCommit.apply`.
    let onPick: (UIImage) -> Void

    @Environment(TileImageResolver.self) private var resolver
    @Environment(\.modelContext) private var modelContext
    /// The cell's look (the tile sheet sets it): what this section shows,
    /// refines and writes to. Nil is the board's.
    @Environment(\.artLook) private var artLook

    @State private var pickerItem: PhotosPickerItem?
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var isGenerating = false
    /// Which of the two AI actions `isGenerating` belongs to, so the spinner
    /// lands on the row that was tapped.
    @State private var isRefining = false
    @State private var imageDetail = ""
    /// The AI controls start folded away. The Photo section's job is the photo,
    /// and a caregiver reaching for it usually wants the camera roll — three
    /// buttons, a toggle and a text field stacked above that made the common
    /// action the hardest one to find.
    @State private var showArtOptions = false
    /// The style currently being filled, so its row can show a spinner.
    @State private var fillingStyle: String? = nil

    private var apiKey: String { OpenAIKeyVault.currentKey() ?? "" }

    /// Whether this tile currently shows a real picture (bundled or AI variant) in
    /// the active set — i.e. there's something to Refine / Regenerate. Reading
    /// `resolver.revision` keeps the labels in sync after art is (re)generated.
    private var hasActiveArt: Bool {
        _ = resolver.revision
        return resolver.image(for: tile.key, in: resolver.activeSet, look: artLook) != nil
    }

    /// Refine is offered only when there's active-set art AND no photo override —
    /// a photo would hide the refined variant, which would be confusing.
    private var canRefine: Bool { hasActiveArt && !tile.hasUserImage }

    var body: some View {
        Section("Photo") {
            if tile.hasUserImage {
                Label("Custom photo set", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Button(role: .destructive, action: removePhoto) {
                    Label("Remove Photo", systemImage: "trash")
                }
            }

            PhotosPicker(selection: $pickerItem, matching: .images) {
                Label(tile.hasUserImage ? "Replace Photo" : "Add Photo",
                      systemImage: "photo.badge.plus")
            }
            .disabled(isLoading || isGenerating)

            if let onUseExistingArt {
                Button { onUseExistingArt() } label: {
                    Label("Use Existing Art…", systemImage: "photo.on.rectangle")
                }
                .disabled(isLoading || isGenerating)
                if TileArtBorrow.isBorrowed(tile) {
                    Button {
                        TileArtBorrow.restoreOwn(tile)
                        TileArtBorrow.changed(tile, context: modelContext, resolver: resolver)
                    } label: {
                        Label("Use This Word's Own Art", systemImage: "arrow.uturn.backward")
                    }
                }
            }

            // Status sits between the two actions, above the Artwork rows. At the
            // bottom of the section it fell below the fold once Artwork was
            // expanded: a caregiver tapped Classic, saw the spinner stop, and had
            // to know to scroll down to learn the key can't draw.
            //
            // Generate and Refine show theirs on their own row instead
            // (`ArtActionLabel`): up here it sat above the open Artwork group,
            // scrolled out of view, and a refine looked like a dead tap.
            if isLoading {
                ProgressView()
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !apiKey.isEmpty {
                DisclosureGroup("Artwork", isExpanded: $showArtOptions) {
                    styleCoverage

                    Button {
                        Task { await generateImage() }
                    } label: {
                        ArtActionLabel(title: hasActiveArt ? "Regenerate (fresh image)" : "Generate with AI",
                                       busyTitle: "Generating image…",
                                       systemImage: "wand.and.stars",
                                       busy: isGenerating && !isRefining)
                    }
                    .disabled(isLoading || isGenerating)

                    if canRefine {
                        Button {
                            Task { await refineImage() }
                        } label: {
                            ArtActionLabel(title: "Refine this image",
                                           busyTitle: "Refining image…",
                                           systemImage: "wand.and.rays",
                                           busy: isRefining)
                        }
                        .disabled(isLoading || isGenerating || imageDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    HStack(spacing: 6) {
                        TextField(canRefine ? "Describe a change, e.g. give her red hair" : "Add a detail to guide the image (optional)",
                                  text: $imageDetail, axis: .vertical)
                            .font(.caption)
                            .lineLimit(1...2)
                            .disabled(isLoading || isGenerating)
                            .onChange(of: imageDetail) { _, value in
                                if value.count > TileImageGenerator.maxDetailLength {
                                    imageDetail = String(value.prefix(TileImageGenerator.maxDetailLength))
                                }
                            }
                        if !imageDetail.isEmpty {
                            Button { imageDetail = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(isLoading || isGenerating)
                            .accessibilityLabel("Clear text")
                        }
                    }
                    if canRefine {
                        Text("Refine keeps this picture and applies your change (active style only). Regenerate makes a brand-new image.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if imageDetail.count >= TileImageGenerator.detailCounterThreshold {
                        Text("\(imageDetail.count)/\(TileImageGenerator.maxDetailLength)")
                            .font(.caption2)
                            .foregroundStyle(imageDetail.count >= TileImageGenerator.maxDetailLength ? .red : .secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .font(.subheadline)
            }

            Text("A photo replaces this word's picture everywhere it appears, on every device signed in to your iCloud.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: pickerItem) { _, newItem in
            guard let newItem else { return }
            Task { await loadPhoto(newItem) }
        }
    }

    /// This word's art, style by style, with a one-tap fill for each gap.
    ///
    /// The per-tile mirror of the scene editor's Art Coverage, and it exists for
    /// the same reason: Regenerate draws the word *afresh*, so with "Generate all
    /// styles" on it replaces the picture the caregiver picked and kept. There
    /// was no way to say "leave what I have and fill the rest" for one word.
    ///
    /// Filling runs through `TileArtCompletion`, the same code the scene-level
    /// batch uses, so the two surfaces cannot mean different things by it.
    @ViewBuilder
    private var styleCoverage: some View {
        let _ = resolver.revision       // re-render as art lands
        let gaps = TileArtCompletion.incompleteStyles(for: tile, resolver: resolver)
        if gaps.isEmpty {
            Label("Art in every style", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        } else {
            ForEach(gaps, id: \.style.id) { work in
                Button {
                    Task { await fill(work) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(work.style.displayName)
                                .foregroundStyle(.primary)
                            // Named apart because they are different work: a
                            // recolour keeps this figure, a drawing makes a new one.
                            // Named, not counted: "missing 2 of 3" sat next to
                            // the scene editor's "1 word to recolor" for the same
                            // style and read as a contradiction. The scene counts
                            // words; this counts tones within one style, and
                            // saying which ones removes the question.
                            Text(work.needsDrawing
                                 ? "not drawn in this style yet"
                                 : "missing \(work.missing.map(\.shortName).joined(separator: ", "))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if fillingStyle == work.style.id {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: work.needsDrawing ? "wand.and.stars" : "square.on.square")
                                .foregroundStyle(.tint)
                        }
                    }
                }
                .font(.caption)
                .disabled(isLoading || isGenerating || fillingStyle != nil)
            }
            // Mirrors the scene editor's "Finish all N styles". Only shown with
            // more than one gap: with a single one this would be the row above
            // it, worded differently.
            if gaps.count > 1 {
                Button {
                    Task { for work in gaps { await fill(work) } }
                } label: {
                    Label("Fill all \(gaps.count) styles",
                          systemImage: "square.stack.3d.up.fill")
                }
                .font(.caption.weight(.medium))
                .disabled(isLoading || isGenerating || fillingStyle != nil)
            }
        }
    }

    /// Fill one style's gap, leaving every picture this tile already has alone.
    private func fill(_ work: TileArtCompletion.Work) async {
        fillingStyle = work.style.id
        errorMessage = nil
        defer { fillingStyle = nil }
        let images = await TileArtCompletion.generate(
            completing: work.style, for: tile, apiKey: apiKey, resolver: resolver)
        for (set, image) in images.images {
            if let err = TilePhotoCommit.applyVariant(image, to: tile, imageSet: set,
                                                      look: artLook,
                                                      context: modelContext, resolver: resolver) {
                errorMessage = err
            }
        }
        if images.isEmpty {
            errorMessage = images.failureMessage ?? "Couldn't generate \(work.style.displayName)."
        } else if images.images.count < work.missing.count {
            // Name what is still missing rather than reporting a bare success —
            // a style that silently never appears reads as the app ignoring it.
            let landed = Set(images.images.keys)
            let missing = work.missing.filter { !landed.contains($0) }.map(\.shortName)
            let what = "Couldn't generate: \(missing.joined(separator: ", "))."
            errorMessage = images.failureMessage.map { "\(what) \($0)" } ?? what
        }
    }

    /// Decode the picked item to a UIImage and hand it up for cropping. Awaiting
    /// the transfer also lets the system photo picker finish dismissing before
    /// the host presents the cropper.
    private func loadPhoto(_ item: PhotosPickerItem) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false; pickerItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                errorMessage = "Couldn't read that photo."
                return
            }
            onPick(image)
        } catch {
            errorMessage = "Couldn't read that photo."
        }
    }

    /// Generate a first-pass image for this tile and store it directly — the
    /// result is already a centered square, so no crop step.
    private func generateImage() async {
        isGenerating = true
        errorMessage = nil
        defer { isGenerating = false }
        let plan = ArtPlan.plan(activeSet: resolver.activeSet)
        let expected = ArtPlan.expectedSets(plan)
        let images = await TileImageGenerator.generate(
            displayName: tile.displayName, wordClass: tile.wordClass,
            plan: plan,
            detail: imageDetail.isEmpty ? String(subjectDetail.prefix(TileImageGenerator.maxDetailLength)) : imageDetail,
            apiKey: apiKey)

        for (set, image) in images.images {
            if let err = TilePhotoCommit.applyVariant(image, to: tile, imageSet: set,
                                                      look: artLook,
                                                      context: modelContext, resolver: resolver) {
                errorMessage = err
            }
        }
        // The reason when there is one, the symptom when there isn't.
        //
        // This button used to fail in complete silence: `generate` swallowed the
        // error and handed back an empty dictionary, so an out-of-credit key and
        // a word the model refused to draw were indistinguishable — and neither
        // said anything at all.
        if images.isEmpty {
            errorMessage = images.failureMessage ?? "Couldn't generate an image."
        } else if images.images.count < expected.count {
            // Name what is missing rather than reporting a bare success — a style
            // that silently never appears reads as the app ignoring the request.
            let missing = expected.filter { images[$0] == nil }.map(\.shortName)
            let what = "Couldn't generate: \(missing.joined(separator: ", "))."
            errorMessage = images.failureMessage.map { "\(what) \($0)" } ?? what
        }
    }

    /// Image-to-image refine of the active set's current art (bundled or variant),
    /// storing the result as this set's canonical variant. Each refine builds on
    /// the last image, so context is preserved.
    private func refineImage() async {
        guard let base = resolver.image(for: tile.key, in: resolver.activeSet, look: artLook)
                ?? resolver.image(for: tile.key, look: artLook) else { return }
        isGenerating = true
        isRefining = true
        errorMessage = nil
        defer { isGenerating = false; isRefining = false }
        do {
            let image = try await TileImageGenerator.edit(
                baseImage: base, instruction: imageDetail, apiKey: apiKey)
            if let err = TilePhotoCommit.applyVariant(image, to: tile, imageSet: resolver.activeSet,
                                                      look: artLook,
                                                      context: modelContext, resolver: resolver) {
                errorMessage = err
            }
        } catch {
            errorMessage = OpenAIFailure.caregiverMessage(for: error)
        }
    }

    private func removePhoto() {
        tile.userImageData = Data()   // empty == no override; reverts to canonical art
        tile.markLocal()              // an edit here: no board or pack removes it now
        try? modelContext.save()
        resolver.invalidatePhoto(for: tile.key)
    }
}

// MARK: - Commit helper (shared by every host that uses TilePhotoSection)

enum TilePhotoCommit {
    /// Compress the cropped square into a CloudKit-safe blob and store it on the
    /// tile. Returns a user-facing error string on failure, or nil on success.
    @MainActor
    static func apply(_ square: UIImage,
                      to tile: TileModel,
                      context: ModelContext,
                      resolver: TileImageResolver) -> String? {
        do {
            let processed = try TilePhotoProcessor.process(square)
            tile.userImageData = processed
            tile.markLocal()          // an edit here: no board or pack removes it now
            try context.save()
            resolver.invalidatePhoto(for: tile.key)
            return nil
        } catch let err as TilePhotoProcessor.ProcessError {
            return err.errorDescription
        } catch {
            return "Couldn't save that photo."
        }
    }

    /// Store an AI-generated image as the tile's CANONICAL art for `imageSet` (a
    /// synced TileArtVariant), not the camera-photo override. Returns a
    /// user-facing error on failure, nil on success.
    @MainActor
    static func applyVariant(_ image: UIImage,
                             to tile: TileModel,
                             imageSet: ImageSetID,
                             look: String? = nil,
                             context: ModelContext,
                             resolver: TileImageResolver) -> String? {
        do {
            let processed = try TilePhotoProcessor.processArt(image, for: imageSet)
            // `artKey`, not `key`: reads resolve the alias, so a write that did
            // not would store an aliased tile's art where nothing looks.
            // In the layer the cell draws (`look`, else the board's): on a
            // Malawi cell a universal write would sit hidden under the MW
            // picture. A cell pinned to universal writes the universal one.
            TileArtVariant.upsert(tileKey: tile.artKey, imageSet: imageSet,
                                  look: look ?? resolver.look,
                                  imageData: processed, context: context)
            try context.save()
            resolver.invalidateVariants(for: tile.artKey)
            return nil
        } catch let err as TilePhotoProcessor.ProcessError {
            return err.errorDescription
        } catch {
            return "Couldn't save that image."
        }
    }
}

/// Every word's picture, searchable: the one tapped is handed to `onPick`.
/// The tile editor uses it to borrow art; a profile uses it for its picture.
struct ExistingArtPicker: View {
    /// A word left out of the grid: the tile being given art, never its own.
    var excludingKey: String? = nil
    var title = "Use Existing Art"
    /// When set, a toolbar button that takes the picture away.
    var onClear: (() -> Void)? = nil
    var onPick: (TileModel) -> Void = { _ in }
    /// For a cell: every word's picture in every look, its own word too, and
    /// the look picked handed back with the word (`LookArtChooser`).
    private var cellLook: (own: String, onPick: (TileModel, String) -> Void)? = nil

    init(tile: TileModel, onPick: @escaping (TileModel) -> Void) {
        self.excludingKey = tile.key
        self.onPick = onPick
    }

    /// A cell showing `look`: picking hands back the word and the look.
    init(tile: TileModel, look: String, onPick: @escaping (TileModel, String) -> Void) {
        self.excludingKey = tile.key
        self.cellLook = (look, onPick)
    }

    init(title: String, onClear: (() -> Void)? = nil, onPick: @escaping (TileModel) -> Void) {
        self.title = title
        self.onClear = onClear
        self.onPick = onPick
    }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let cellLook, let excludingKey {
                    LookArtChooser(ownKey: excludingKey, ownLook: cellLook.own, onPick: cellLook.onPick)
                } else {
                    WordChooser(layout: .grid,
                                rules: .init(excluding: excludingKey.map { [$0] } ?? []),
                                pick: .one(onPick))
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if let onClear {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("No Picture", role: .destructive, action: onClear)
                    }
                }
            }
        }
    }
}

/// A Generate / Refine row's label that turns into its own progress row while
/// that action runs: the spinner where the finger was, a busy title, and a tap
/// on start. An image request takes 10–20 s, and with nothing near the button a
/// caregiver taps again — which pays for a second picture.
struct ArtActionLabel: View {
    let title: String
    let busyTitle: String
    let systemImage: String
    let busy: Bool

    var body: some View {
        HStack {
            Label(busy ? busyTitle : title, systemImage: systemImage)
            Spacer()
            if busy { ProgressView().controlSize(.small) }
        }
        .sensoryFeedback(.start, trigger: busy) { _, now in now }
    }
}
