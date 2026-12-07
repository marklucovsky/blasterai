// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  AudioPlayer.swift
//  claudeBlast
//
//  Plays a word's recorded clip (`TileAudioVariant`). TTS stays in
//  SpeechSynthesizer.swift; `SentenceEngine.speak` picks between them, and a
//  strip mixes both as a queue of segments. See docs/design-recorded-audio.md.
//

import AVFoundation

/// One piece of a spoken strip: a recorded clip, or a run of words for TTS.
enum SpokenSegment: Equatable {
    case clip(Data)
    case text(String)
}

@MainActor
final class ClipPlayer: NSObject {
    private var player: AVAudioPlayer?
    private var finished: CheckedContinuation<Void, Never>?

    /// Play `data` and return when it ends or `stop()` cuts it off. Bytes that
    /// do not decode return at once: a bad clip is silence, never a crash.
    func play(_ data: Data) async {
        stop()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(
            .playback, mode: .spokenAudio, options: .duckOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        guard let player = try? AVAudioPlayer(data: data) else { return }
        player.delegate = self
        self.player = player
        await withCheckedContinuation { continuation in
            finished = continuation
            if !player.play() { resume() }
        }
    }

    func stop() {
        player?.stop()
        player = nil
        resume()
    }

    private func resume() {
        let continuation = finished
        finished = nil
        continuation?.resume()
    }
}

extension ClipPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard player === self.player else { return }
            self.player = nil
            self.resume()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            guard player === self.player else { return }
            self.player = nil
            self.resume()
        }
    }
}

extension SpokenSegment {
    /// Build a strip's segments: a clip where a word has one, and neighbouring
    /// words without one merged into a single TTS run so their prosody is not
    /// chopped up. `words` are (key, already-normalised text).
    static func segments(_ words: [(key: String, text: String)],
                         clip: (String) -> Data?) -> [SpokenSegment] {
        var out: [SpokenSegment] = []
        var run: [String] = []
        func flush() {
            let text = run.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { out.append(.text(text)) }
            run = []
        }
        for word in words {
            if let data = clip(word.key) {
                flush()
                out.append(.clip(data))
            } else {
                run.append(word.text)
            }
        }
        flush()
        return out
    }
}
