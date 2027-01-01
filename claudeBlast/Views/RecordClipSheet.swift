// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  RecordClipSheet.swift
//  claudeBlast
//
//  Record one word or phrase, or trim a take already saved: Record, Stop, the
//  waveform with its two handles set, Play, Save.
//  docs/design-recorded-audio.md §13.
//

import SwiftUI
import UIKit

/// Where the sheet is in a page being recorded word by word, and how it moves.
struct RecordSteps {
    let position: Int
    let total: Int
    /// Nil at the first word.
    let back: (() -> Void)?
    /// Nil when nothing after this is left to record: Save closes the sheet.
    let next: (() -> Void)?
    /// The recording the word already has; nil when it has none.
    let playCurrent: (() -> Void)?
}

struct RecordClipSheet<Picture: View>: View {
    /// The word as the board shows it.
    let word: String
    /// Where the recording will be heard (`RecordingVoice.heard`).
    let heard: String
    /// A saved take to trim. Nil records a new one.
    var existing: Data? = nil
    /// Offers "Save Without Using": pointless for a word not made yet.
    var canKeepUnused = true
    /// Set when this is one word of a page (`RecordPageView`).
    var steps: RecordSteps? = nil
    /// The clip, and whether it is the one to play.
    let onSave: (Data, Bool) -> Void
    @ViewBuilder let picture: Picture

    @Environment(\.dismiss) private var dismiss
    @Environment(SentenceEngine.self) private var engine

    @State private var recorder = ClipRecorder()
    @State private var player = ClipPlayer()
    @State private var recording: Task<Void, Never>?
    @State private var playing: Task<Void, Never>?
    @State private var take: ClipAudio?
    @State private var trim = ClipTrim(duration: 0, sound: nil, range: nil)
    @State private var isPlaying = false
    /// Something here that closing would lose.
    @State private var isUnsaved = false
    @State private var isAsking = false
    /// Where to go once an unsaved take is settled; nil closes.
    @State private var leaving: (() -> Void)?
    @State private var isRefused = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    picture
                        .frame(width: 120, height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .accessibilityHidden(true)
                    Text(word)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                    if let take, !recorder.isRecording {
                        editor(take)
                    } else if existing == nil {
                        recordControls
                        if let play = steps?.playCurrent, !recorder.isRecording {
                            VStack(spacing: 8) {
                                Button(action: play) { Label("Play Current Recording", systemImage: "play.fill") }
                                    .buttonStyle(.bordered)
                                Text("A new take plays instead. This one is kept.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let message {
                        Text(message).font(.callout).foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                    if isRefused { refused }
                    Text(heard)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(steps == nil ? "Cancel" : "Done") { leave(nil) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(steps?.next == nil ? "Save" : "Save and Next") { save(use: true, then: steps?.next) }
                        .disabled(take == nil || recorder.isRecording || (existing != nil && !isUnsaved))
                }
                if let steps {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button("Back") { leave(steps.back) }
                            .disabled(steps.back == nil)
                        Spacer()
                        Button("Skip") { leave(steps.next) }
                            .disabled(steps.next == nil)
                    }
                }
            }
        }
        // An alert, not a dialog on a button: Back and Skip ask it too.
        .alert("Keep this recording?", isPresented: $isAsking) {
            if take != nil {
                Button("Save") { save(use: true, then: leaving) }
                if canKeepUnused, existing == nil {
                    Button("Save Without Using") { save(use: false, then: leaving) }
                }
            }
            Button("Discard", role: .destructive) { go(leaving) }
            Button("Cancel", role: .cancel) {}
        }
        .interactiveDismissDisabled(isUnsaved || recorder.isRecording)
        .onAppear(perform: loadExisting)
        .onDisappear {
            recording?.cancel()
            stopPlaying()
        }
    }

    private var title: LocalizedStringKey {
        if let steps { return "\(steps.position) of \(steps.total)" }
        return existing == nil ? "Record" : "Trim"
    }

    // MARK: - Recording

    private var recordControls: some View {
        VStack(spacing: 14) {
            Button {
                recorder.isRecording ? recorder.stop() : record()
            } label: {
                Image(systemName: recorder.isRecording ? "stop.fill" : "mic.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(.white)
                    .frame(width: 96, height: 96)
                    .background(Circle().fill(.red))
            }
            .buttonStyle(.plain)
            .disabled(recording != nil && !recorder.isRecording)
            .accessibilityLabel(recorder.isRecording ? "Stop" : "Record")
            if recorder.isRecording {
                ProgressView(value: recorder.level)
                    .tint(.red)
                    .frame(maxWidth: 260)
                    .accessibilityHidden(true)
                Text("\(seconds(recorder.elapsed)) of \(Int(ClipAudio.maxSeconds)) s")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("Tap, say or sing it, then tap again.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var refused: some View {
        VStack(spacing: 10) {
            Text("BlasterAI isn't allowed to use the microphone.")
                .multilineTextAlignment(.center)
            // The app has no settings pane of its own on a Mac.
            if RuntimePlatform.isMac {
                Text("Allow it in System Settings › Privacy & Security › Microphone.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func record() {
        message = nil
        isRefused = false
        stopPlaying()
        engine.stopPlayback()
        recording = Task {
            defer { recording = nil }
            do {
                let captured = try await recorder.record()
                guard captured.speechRange != nil else {
                    message = String(localized: "Nothing was recorded. Try again.")
                    return
                }
                take = captured
                trim = ClipTrim(recorded: captured)
                isUnsaved = true
            } catch ClipRecorder.Failure.refused {
                isRefused = true
            } catch is CancellationError {
            } catch {
                message = String(localized: "The microphone isn't available right now.")
            }
        }
    }

    private func loadExisting() {
        guard take == nil, let existing else { return }
        guard let audio = try? ClipAudio(clip: existing) else {
            message = String(localized: "This recording can't be opened.")
            return
        }
        take = audio
        trim = ClipTrim(saved: audio)
    }

    // MARK: - Trimming

    private func editor(_ take: ClipAudio) -> some View {
        VStack(spacing: 16) {
            WaveformTrimmer(take: take, trim: Binding(get: { trim }, set: change))
                .frame(height: 110)
            TrimParts(trim: trim)
            if trim.canCenter {
                Toggle(isOn: Binding(get: { trim.isCentered }, set: { on in
                    var changed = trim
                    changed.setCentered(on)
                    change(changed)
                })) {
                    Text("Keep Centered")
                    Text(trim.isCentered ? "Both ends move together and never cut the sound."
                                         : "Each end moves on its own.")
                }
            }
            HStack(spacing: 12) {
                Button { isPlaying ? stopPlaying() : play(take) } label: {
                    Label(isPlaying ? "Stop" : "Play", systemImage: isPlaying ? "stop.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                if existing == nil {
                    Button {
                        // Back to the first screen, microphone off: recording
                        // always starts with a tap on Record.
                        stopPlaying()
                        self.take = nil
                        isUnsaved = false
                    } label: {
                        Label("Try Again", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
            if canKeepUnused, existing == nil {
                Button("Save Without Using") { save(use: false, then: steps?.next) }
                    .font(.callout)
            }
        }
    }

    private func change(_ changed: ClipTrim) {
        if changed.range != trim.range {
            isUnsaved = true
            stopPlaying()
        }
        trim = changed
    }

    /// Plays what would be saved, level and all, not the raw take.
    private func play(_ take: ClipAudio) {
        guard let data = try? ClipAudio.clip(from: take, range: trim.range) else { return }
        engine.stopPlayback()
        isPlaying = true
        playing = Task {
            await player.play(data)
            if !Task.isCancelled { isPlaying = false }
        }
    }

    private func stopPlaying() {
        playing?.cancel()
        playing = nil
        player.stop()
        isPlaying = false
    }

    /// Go to another word, or close (nil), asking first about an unsaved take.
    private func leave(_ step: (() -> Void)?) {
        guard isUnsaved || recorder.isRecording else { return go(step) }
        leaving = step
        isAsking = true
    }

    private func go(_ step: (() -> Void)?) {
        if let step { step() } else { dismiss() }
    }

    private func save(use: Bool, then step: (() -> Void)?) {
        guard let take else { return }
        do {
            onSave(try ClipAudio.clip(from: take, range: trim.range), use)
            go(step)
        } catch {
            message = String(localized: "This recording couldn't be saved.")
        }
    }

    private func seconds(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }
}

/// How long each part of the clip is, in the waveform's colors.
private struct TrimParts: View {
    let trim: ClipTrim

    var body: some View {
        VStack(spacing: 8) {
            if trim.sound != nil {
                HStack(alignment: .top) {
                    part("Before", trim.before, .orange)
                    part("Sound", trim.body, .accentColor)
                    part("After", trim.after, .orange)
                }
                // In the order of the waveform, which runs left to right.
                .environment(\.layoutDirection, .leftToRight)
            }
            Text("Total \(Self.seconds(trim.total)) s")
                .font(.callout.weight(.semibold).monospacedDigit())
        }
    }

    private func part(_ name: LocalizedStringKey, _ value: Double, _ color: Color) -> some View {
        VStack(spacing: 3) {
            Capsule().fill(color).frame(width: 28, height: 4)
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text("\(Self.seconds(value)) s").font(.callout.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// Two places: the air around a word is a few hundredths.
    static func seconds(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)))
    }
}

/// The take's waveform with a handle at each end of the part to keep. The
/// sound is in the accent color, the air kept around it in orange.
private struct WaveformTrimmer: View {
    let take: ClipAudio
    @Binding var trim: ClipTrim

    @State private var peaks: [Float] = []
    /// The trim when the finger came down: a drag moves an end by how far the
    /// finger went, so touching a handle never makes it jump.
    @State private var grabbed: ClipTrim?
    private static let handle: CGFloat = 28
    private static let space = "waveform"
    private static let nudge = 0.02

    var body: some View {
        GeometryReader { geometry in
            let window = trim.window
            let width = max(1, geometry.size.width - Self.handle)
            let scale = width / max(window.upperBound - window.lowerBound, 0.01)
            let start = (trim.range.lowerBound - window.lowerBound) * scale
            let end = (trim.range.upperBound - window.lowerBound) * scale
            let soundStart = start + trim.before * scale
            let soundEnd = end - trim.after * scale
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    for (from, to, color) in [(start, soundStart, Color.orange), (soundStart, soundEnd, .accentColor),
                                              (soundEnd, end, .orange)] where to > from {
                        context.fill(Path(CGRect(x: from, y: 0, width: to - from, height: size.height)),
                                     with: .color(color.opacity(0.18)))
                    }
                    guard !peaks.isEmpty else { return }
                    let step = size.width / CGFloat(peaks.count)
                    for (index, peak) in peaks.enumerated() {
                        let x = (CGFloat(index) + 0.5) * step
                        let height = max(2, CGFloat(peak) * size.height * 0.9)
                        let bar = CGRect(x: x - step * 0.3, y: (size.height - height) / 2, width: step * 0.6, height: height)
                        let color: Color = x < start || x > end ? .secondary.opacity(0.35)
                            : x < soundStart || x > soundEnd ? .orange : .accentColor
                        context.fill(Path(roundedRect: bar, cornerRadius: step * 0.3), with: .color(color))
                    }
                }
                .frame(width: width)
                .padding(.horizontal, Self.handle / 2)
                .accessibilityHidden(true)

                handle(.start, at: start, scale: scale, label: "Start", value: trim.range.lowerBound)
                handle(.end, at: end, scale: scale, label: "End", value: trim.range.upperBound)
            }
            .coordinateSpace(name: Self.space)
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1)))
        // Time runs left to right in every language.
        .environment(\.layoutDirection, .leftToRight)
        .task(id: trim.window) { peaks = take.trimmed(to: trim.window).peaks(100) }
    }

    private func handle(_ which: ClipTrim.End, at x: CGFloat, scale: CGFloat, label: LocalizedStringKey,
                        value: Double) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.accentColor)
            .frame(width: 6)
            .frame(width: Self.handle)
            .contentShape(Rectangle())
            .offset(x: x)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged {
                    let from = grabbed ?? trim
                    grabbed = from
                    trim = from.moving(which, by: $0.translation.width / scale)
                }
                .onEnded { _ in grabbed = nil })
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(Text("\(TrimParts.seconds(value)) seconds"))
            .accessibilityAdjustableAction {
                trim = trim.moving(which, by: $0 == .increment ? Self.nudge : -Self.nudge)
            }
    }
}
