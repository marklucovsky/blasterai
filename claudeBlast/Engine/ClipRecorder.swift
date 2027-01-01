// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  ClipRecorder.swift
//  claudeBlast
//
//  The microphone, for one take at a time. On between `start` and the end of
//  the take and at no other time. The take goes to a temporary file that is
//  deleted once it is read. docs/design-recorded-audio.md §13.
//

import AVFoundation
import Observation

@MainActor @Observable
final class ClipRecorder {
    private(set) var isRecording = false
    private(set) var elapsed = 0.0
    /// 0...1, for the meter.
    private(set) var level = 0.0

    enum Failure: Error { case refused, unavailable }

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var url: URL?

    /// Record until `stop`, the time limit, or an interruption (a call,
    /// another app, the screen locking). Returns what was captured. Asks for
    /// the microphone the first time.
    func record() async throws -> ClipAudio {
        guard !isRecording else { throw Failure.unavailable }
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure.refused }
        // The sheet may have closed while iOS was asking.
        try Task.checkCancellation()
        defer { finish() }
        try begin()
        while let recorder, recorder.isRecording, !Task.isCancelled {
            recorder.updateMeters()
            elapsed = recorder.currentTime
            level = Self.meter(recorder.averagePower(forChannel: 0))
            try? await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        recorder?.stop()
        guard let url else { throw Failure.unavailable }
        return try ClipAudio(contentsOf: url)
    }

    /// End the take; `record` returns it.
    func stop() { recorder?.stop() }

    private func begin() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // Headphones keep playing, but the device's own microphone records:
        // a Bluetooth headset's is telephone quality.
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)
        #endif
        let url = ClipAudio.temporaryURL("wav")
        self.url = url
        // Uncompressed, so the clip is encoded once, after trimming.
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: ClipAudio.rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        self.recorder = recorder
        recorder.isMeteringEnabled = true
        guard recorder.record(forDuration: ClipAudio.maxSeconds) else { throw Failure.unavailable }
        elapsed = 0
        isRecording = true
    }

    /// Every way out: microphone off, file gone, and the session back to what
    /// speech needs, or the next tap on the board is quiet or silent.
    private func finish() {
        recorder?.stop()
        recorder = nil
        isRecording = false
        level = 0
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    /// −50 dB is an empty meter, −5 dB a full one.
    private static func meter(_ power: Float) -> Double {
        min(1, max(0, (Double(power) + 50) / 45))
    }
}
