// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  ClipAudio.swift
//  claudeBlast
//
//  Turns a recorded take into a word's clip: find the speech, even the level,
//  encode. The in-app twin of `tools/audio/split_takes.py`, whose clips these
//  sit beside, so the rule for where speech starts and the output format are
//  the same. No UI and no microphone here (`ClipRecorder`).
//  docs/design-recorded-audio.md §13.
//

import AVFoundation

/// One take, decoded: mono samples at the rate clips are stored in.
nonisolated struct ClipAudio: Sendable, Equatable {
    static let rate = 22_050.0
    /// Long enough for a sung phrase; about 80 KB encoded, under
    /// `TileAudioVariant.maxClipSize`.
    static let maxSeconds = 20.0
    static let minSeconds = 0.1

    var samples: [Float]
    var duration: Double { Double(samples.count) / Self.rate }

    enum Failure: Error { case unreadable, encoding }

    // MARK: - Decode

    init(samples: [Float]) { self.samples = samples }

    /// Any file AVFoundation reads, as mono samples at `rate`.
    init(contentsOf url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard file.length > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate,
                                         channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(file.length)),
              let converter = AVAudioConverter(from: source, to: target)
        else { throw Failure.unreadable }
        try file.read(into: input)
        let capacity = AVAudioFrameCount(Double(input.frameLength) * Self.rate / source.sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { throw Failure.unreadable }
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            guard let buffer = pending else { status.pointee = .endOfStream; return nil }
            pending = nil
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = output.floatChannelData?[0] else { throw Failure.unreadable }
        samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    /// A stored clip, for trimming it again.
    init(clip: Data) throws {
        let url = Self.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try clip.write(to: url)
        try self.init(contentsOf: url)
    }

    static func temporaryURL(_ ext: String = "m4a") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("take-\(UUID().uuidString).\(ext)")
    }

    // MARK: - Trim

    private static let frame = Int(rate * 0.02)
    /// The air left on each side of the sound.
    static let padding = 0.06
    /// Shorter than this is a click: the finger on Record or Stop.
    private static let shortestSound = 0.15
    /// Gaps shorter than this stay inside one sound, so a word with a stop
    /// consonant is not read as two clicks.
    private static let bridge = 0.26
    /// This far under the voice, in dB, a sound is not part of it.
    private static let faint: Float = 18
    /// The loudest part is quieter than this: nobody spoke.
    private static let silence: Float = -50

    private enum Found { case silence, unclear, sound(ClosedRange<Double>) }

    /// The part with the voice in it, in seconds, with a little air on each
    /// side. Nil when there is nothing to hear. The whole take when speech
    /// cannot be told from the room: the handles are still there.
    var speechRange: ClosedRange<Double>? {
        switch find() {
        case .silence: nil
        case .unclear: 0...duration
        case .sound(let sound):
            max(0, sound.lowerBound - Self.padding)...min(duration, sound.upperBound + Self.padding)
        }
    }

    /// The voice itself, first sound to last, pauses between words included.
    /// Nil when there is none, or when it cannot be told from the room.
    var sound: ClosedRange<Double>? {
        if case .sound(let sound) = find() { sound } else { nil }
    }

    private func find() -> Found {
        guard duration >= Self.minSeconds else { return .silence }
        let levels = stride(from: 0, to: samples.count - Self.frame + 1, by: Self.frame).map {
            Self.decibels(samples[$0..<($0 + Self.frame)])
        }
        guard !levels.isEmpty else { return .silence }
        let sorted = levels.sorted()
        let peak = sorted[Int(Double(sorted.count - 1) * 0.98)]
        guard peak > Self.silence else { return .silence }
        // The splitter reads a long session full of pauses. One take may have
        // none, and then its quietest frames are the voice itself: cap the
        // floor so quiet singing at the edges is not cut as if it were room.
        // And some microphones give near-digital silence between sounds,
        // which would put every faint tick over the threshold: hold it up.
        let floor = max(-60, min(sorted[Int(Double(sorted.count - 1) * 0.05)], -35))
        let threshold = floor + max(10, 0.35 * (peak - floor))

        var runs: [Range<Int>] = []
        for (index, level) in levels.enumerated() where level > threshold {
            if let last = runs.last, Double(index - last.upperBound) * 0.02 <= Self.bridge {
                runs[runs.count - 1] = last.lowerBound..<(index + 1)
            } else {
                runs.append(index..<(index + 1))
            }
        }
        // A sound far under the voice is the room (a chair, a keyboard), and
        // does not get to set where the clip starts or ends.
        let sounds = runs.filter {
            Double($0.count) * 0.02 >= Self.shortestSound && (levels[$0].max() ?? -100) > peak - Self.faint
        }
        guard let first = sounds.first, let last = sounds.last else { return .unclear }
        let step = Double(Self.frame) / Self.rate
        // The last frames may fall short of the end by less than one.
        let end = last.upperBound == levels.count ? duration : Double(last.upperBound) * step
        return .sound(Double(first.lowerBound) * step...end)
    }

    func trimmed(to range: ClosedRange<Double>) -> ClipAudio {
        let from = max(0, min(samples.count, Int(range.lowerBound * Self.rate)))
        let to = max(from, min(samples.count, Int(range.upperBound * Self.rate)))
        return ClipAudio(samples: Array(samples[from..<to]))
    }

    // MARK: - Level

    /// Toward −16 dB while the voice sounds, peaks held under −1.5 dB. The
    /// gain is capped so a quiet room does not come up as hiss.
    func leveled() -> ClipAudio {
        guard !samples.isEmpty else { return self }
        let levels = stride(from: 0, to: samples.count, by: Self.frame).map {
            Self.decibels(samples[$0..<min($0 + Self.frame, samples.count)])
        }
        let loudest = levels.max() ?? -100
        guard loudest > Self.silence else { return self }
        // Only the frames that sound: silence between sung words is not quiet singing.
        let sounding = levels.filter { $0 > loudest - 20 }
        let power = sounding.reduce(Float(0)) { $0 + pow(10, $1 / 10) } / Float(sounding.count)
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        // Up to 6 dB into the limiter: consonant spikes would otherwise keep
        // the whole word quiet.
        let gain = min(-16 - 10 * log10(power), 20, -1.5 - 20 * log10(peak) + 6)
        let scale = pow(10, gain / 20)
        let ceiling: Float = 0.841   // −1.5 dB
        let knee: Float = 0.5
        let fade = min(Int(Self.rate * 0.005), samples.count / 2)
        var out = samples
        for index in out.indices {
            var value = out[index] * scale
            if abs(value) > knee {
                let over = (abs(value) - knee) / (ceiling - knee)
                value = (value < 0 ? -1 : 1) * (knee + (ceiling - knee) * tanh(over))
            }
            // A cut through a sound clicks without a moment's fade.
            let edge = min(index, out.count - 1 - index)
            if edge < fade { value *= Float(edge) / Float(fade) }
            out[index] = value
        }
        return ClipAudio(samples: out)
    }

    private static func decibels(_ frame: ArraySlice<Float>) -> Float {
        10 * log10(frame.reduce(Float(0)) { $0 + $1 * $1 } / Float(max(frame.count, 1)) + 1e-10)
    }

    // MARK: - Encode

    /// AAC in an `.m4a`: mono, 22.05 kHz, 32 kbps, as the tools write them.
    func encoded() throws -> Data {
        guard !samples.isEmpty else { throw Failure.encoding }
        let url = Self.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try write(to: url)
        let data = Self.withoutPadding(try Data(contentsOf: url))
        guard !data.isEmpty, data.count <= TileAudioVariant.maxClipSize else { throw Failure.encoding }
        return data
    }

    /// `AVAudioFile` leaves about 32 KB of blank space (a `free` box) before
    /// the sound, ten times the size of a word. Takes it out, and moves the
    /// table that says where the sound starts (`stco`) to match. Anything it
    /// doesn't recognize comes back as it was.
    static func withoutPadding(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        func number(_ at: Int) -> Int { bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        func boxes(_ range: Range<Int>) -> [(name: String, range: Range<Int>)]? {
            var found: [(String, Range<Int>)] = []
            var at = range.lowerBound
            while at < range.upperBound {
                guard at + 8 <= range.upperBound else { return nil }
                let size = number(at)
                guard size >= 8, at + size <= range.upperBound else { return nil }
                found.append((String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self), at..<(at + size)))
                at += size
            }
            return found
        }
        guard let top = boxes(0..<bytes.count), top.map(\.name) == ["ftyp", "moov", "free", "mdat"] else { return data }
        var table = top[1].range
        for name in ["trak", "mdia", "minf", "stbl", "stco"] {
            guard let inner = boxes((table.lowerBound + 8)..<table.upperBound)?.filter({ $0.name == name }),
                  inner.count == 1 else { return data }
            table = inner[0].range
        }
        let padding = top[2].range
        guard table.count >= 16, number(table.lowerBound + 12) == (table.count - 16) / 4 else { return data }
        for at in stride(from: table.lowerBound + 16, to: table.upperBound, by: 4) {
            let offset = number(at) - padding.count
            guard offset >= padding.lowerBound else { return data }
            for byte in 0..<4 { bytes[at + byte] = UInt8(truncatingIfNeeded: offset >> (24 - 8 * byte)) }
        }
        bytes.removeSubrange(padding)
        return Data(bytes)
    }

    /// The file is complete only once `AVAudioFile` is closed.
    private func write(to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Self.rate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw Failure.encoding }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        try file.write(from: buffer)
        file.close()
    }

    /// The clip a word keeps: this part, evened out and encoded.
    static func clip(from take: ClipAudio, range: ClosedRange<Double>) throws -> Data {
        try take.trimmed(to: range).leveled().encoded()
    }

    // MARK: - Waveform

    /// The loudest sample in each of `count` slices, scaled so the tallest is 1.
    func peaks(_ count: Int) -> [Float] {
        guard count > 0, !samples.isEmpty else { return [] }
        let raw = (0..<count).map { slot -> Float in
            let from = slot * samples.count / count
            let to = max(from + 1, (slot + 1) * samples.count / count)
            return samples[from..<min(to, samples.count)].reduce(0) { max($0, abs($1)) }
        }
        let top = raw.max() ?? 0
        return top > 0 ? raw.map { $0 / top } : raw
    }
}
