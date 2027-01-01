// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileSoundSection.swift
//  claudeBlast
//
//  Tile Settings › Sound: every sound the word can play on this board, which
//  one it does, and Record. The section only lists and asks; the host presents
//  the recording sheet at its root (`wordSoundSheets`), as it does the photo
//  cropper, since a sheet anchored in a Form section came up and was dismissed
//  at once. docs/design-recorded-audio.md §13.
//

import SwiftUI
import SwiftData
import AVFoundation

/// What the section asks its host to present.
enum WordSoundRequest: Identifiable {
    case record
    case trim(TileAudioVariant)
    case delete(TileAudioVariant)

    var id: String {
        switch self {
        case .record: "record"
        case .trim(let take): "trim " + take.voiceKey
        case .delete(let take): "delete " + take.voiceKey
        }
    }

    var isDelete: Bool { if case .delete = self { true } else { false } }
}

struct TileSoundSection: View {
    let tile: TileModel
    /// What speech says for this cell.
    let spoken: String
    let scene: BlasterScene
    @Binding var request: WordSoundRequest?

    @Environment(\.modelContext) private var modelContext
    @Environment(ChildProfileResolver.self) private var profileResolver
    @Environment(SentenceEngine.self) private var engine
    @Query private var kits: [Kit]
    /// Read so the rows follow a save, a sync or a choice.
    @Query private var clips: [TileAudioVariant]

    init(tile: TileModel, spoken: String, scene: BlasterScene, request: Binding<WordSoundRequest?>) {
        self.tile = tile
        self.spoken = spoken
        self.scene = scene
        _request = request
        let key = tile.key
        _clips = Query(filter: #Predicate { $0.tileKey == key })
    }

    var body: some View {
        let home = RecordingVoice.on(scene, kits: kits, recordedVoice: profileResolver.recordedVoiceKey,
                                     context: modelContext)
        let takes = clips.filter { $0.isTake && $0.voice == home.voice && $0.languageRaw == home.language }
            .sorted { $0.recorded < $1.recorded }
        let inUse = takes.filter(\.isInUse).max { $0.chosen < $1.chosen }
        let original = TileAudioVariant.playing(
            for: tile.key, language: home.language, voice: scene.speakingVoice(kits: kits),
            fallbackVoice: profileResolver.recordedVoiceKey, ignoringTakesOf: home.voice, context: modelContext)

        Section {
            row(title: String(localized: "Original", comment: "A word's own sound, under any recordings made here."),
                detail: describe(original), isOn: inUse == nil,
                canPlay: original != nil || engine.hasSpeech(in: scene.languageRaw)) {
                TileAudioVariant.useOriginal(for: tile.key, language: home.language, voice: home.voice,
                                             context: modelContext)
                try? modelContext.save()
            } play: {
                if let original { engine.preview(original.audioData) }
                else { engine.previewSpeech(spoken, key: tile.key, language: scene.languageRaw) }
            }
            ForEach(Array(takes.enumerated()), id: \.element.voiceKey) { index, take in
                row(title: String(localized: "Take \(index + 1)", comment: "One of several recordings of a word."),
                    detail: describe(take: take), isOn: take.voiceKey == inUse?.voiceKey, canPlay: true) {
                    TileAudioVariant.choose(take, context: modelContext)
                    try? modelContext.save()
                } play: {
                    engine.preview(take.audioData)
                } menu: {
                    Button { request = .trim(take) } label: { Label("Trim…", systemImage: "scissors") }
                    Button(role: .destructive) { request = .delete(take) } label: {
                        Label("Delete Take…", systemImage: "trash")
                    }
                }
                .swipeActions {
                    Button("Delete") { request = .delete(take) }.tint(.red)
                }
            }
            Button { request = .record } label: {
                Label(takes.isEmpty ? "Record…" : "Record a New Take…", systemImage: "mic")
            }
        } header: {
            Text("Sound")
        } footer: {
            Text(takes.isEmpty ? String(localized: "Record the word in your own voice.") : home.heard)
        }
    }

    private func row(title: String, detail: String, isOn: Bool, canPlay: Bool,
                     choose: @escaping () -> Void, play: @escaping () -> Void) -> some View {
        row(title: title, detail: detail, isOn: isOn, canPlay: canPlay, choose: choose, play: play) { EmptyView() }
    }

    private func row<Items: View>(title: String, detail: String, isOn: Bool, canPlay: Bool,
                                  choose: @escaping () -> Void, play: @escaping () -> Void,
                                  @ViewBuilder menu: () -> Items) -> some View {
        HStack(spacing: 14) {
            Button(action: choose) {
                HStack(spacing: 12) {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).foregroundStyle(.primary)
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            if canPlay {
                Button(action: play) { Image(systemName: "play.circle").font(.title2) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Play \(title)")
            }
            if Items.self != EmptyView.self {
                Menu { menu() } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("More for \(title)")
            }
        }
    }

    private func describe(_ original: TileAudioVariant?) -> String {
        guard let original else {
            return engine.hasSpeech(in: scene.languageRaw)
                ? String(localized: "Speech", comment: "The word is said by the device's voice.")
                : String(localized: "No sound: this device has no voice for this language")
        }
        if original.isTake { return String(localized: "Your recording for other boards") }
        let source = original.sourceID
        if let kit = kits.first(where: { "kit:" + $0.kitID == source }) {
            return String(localized: "From \(kit.name)", comment: "Where a sound came from: a kit or a board.")
        }
        if !source.isEmpty,
           let board = try? modelContext.fetch(FetchDescriptor<BlasterScene>(predicate: #Predicate {
               $0.sceneID == source
           })).first {
            return String(localized: "From \(board.name)", comment: "Where a sound came from: a kit or a board.")
        }
        return String(localized: "Recorded sound")
    }

    private func describe(take: TileAudioVariant) -> String {
        let date = take.recorded.formatted(date: .abbreviated, time: .shortened)
        guard let length = try? AVAudioPlayer(data: take.audioData).duration else { return date }
        return String(localized: "\(date), \(length.formatted(.number.precision(.fractionLength(1)))) s",
                      comment: "A recording's date and length in seconds.")
    }
}

extension View {
    /// Presents what `TileSoundSection` asks for, from the host's root.
    func wordSoundSheets(_ request: Binding<WordSoundRequest?>, tile: TileModel?, word: String,
                         scene: BlasterScene) -> some View {
        modifier(WordSoundSheets(request: request, tile: tile, word: word, scene: scene))
    }
}

private struct WordSoundSheets: ViewModifier {
    @Binding var request: WordSoundRequest?
    let tile: TileModel?
    let word: String
    let scene: BlasterScene

    @Environment(\.modelContext) private var modelContext
    @Environment(ChildProfileResolver.self) private var profileResolver
    @Query private var kits: [Kit]

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { request?.isDelete == true ? nil : request }, set: { request = $0 })) { asked in
                if let tile { sheet(asked, tile: tile) }
            }
            .alert("Delete this take?", isPresented: Binding(get: { request?.isDelete == true },
                                                            set: { if !$0 { request = nil } }),
                   presenting: request) { asked in
                Button("Delete", role: .destructive) {
                    if case .delete(let take) = asked {
                        modelContext.delete(take)
                        try? modelContext.save()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { asked in
                if case .delete(let take) = asked, take.isInUse {
                    Text("The word goes back to its original sound. This can't be undone.")
                } else {
                    Text("This can't be undone.")
                }
            }
    }

    @ViewBuilder
    private func sheet(_ asked: WordSoundRequest, tile: TileModel) -> some View {
        let home = RecordingVoice.on(scene, kits: kits, recordedVoice: profileResolver.recordedVoiceKey,
                                     context: modelContext)
        switch asked {
        case .record:
            RecordClipSheet(word: word, heard: home.heard) { data, use in
                TileAudioVariant.addTake(tileKey: tile.key, language: home.language, voice: home.voice,
                                         audioData: data, use: use,
                                         author: DeviceProfileStore.authorName(context: modelContext),
                                         context: modelContext)
                try? modelContext.save()
            } picture: {
                TileImageView(key: tile.key, wordClass: tile.wordClass)
            }
        case .trim(let take):
            RecordClipSheet(word: word, heard: home.heard, existing: take.audioData) { data, _ in
                take.audioData = data
                take.modified = .now
                try? modelContext.save()
            } picture: {
                TileImageView(key: tile.key, wordClass: tile.wordClass)
            }
        case .delete:
            EmptyView()
        }
    }
}
