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
    /// Speech in the active board's language.
    case text(String)
    /// Speech in another board's language: a word from a mounted topic
    /// (`SpeechSource`), read by a voice for that language or not at all.
    case speech(String, language: String)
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
        segments(words.map { (key: $0.key, text: $0.text, language: String?.none) }) { key, _ in clip(key) }
    }

    /// The same, for words that may speak as another board: a run breaks
    /// where the language changes, and a run in another board's language
    /// (`language` non-nil) is a `.speech` segment.
    static func segments(_ words: [(key: String, text: String, language: String?)],
                         clip: (String, Int) -> Data?) -> [SpokenSegment] {
        var out: [SpokenSegment] = []
        var run: [String] = []
        var runLanguage: String?
        func flush() {
            let text = run.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !text.isEmpty {
                out.append(runLanguage.map { .speech(text, language: $0) } ?? .text(text))
            }
            run = []
        }
        for (index, word) in words.enumerated() {
            if let data = clip(word.key, index) {
                flush()
                out.append(.clip(data))
            } else {
                if !run.isEmpty, runLanguage != word.language { flush() }
                runLanguage = word.language
                run.append(word.text)
            }
        }
        flush()
        return out
    }
}
