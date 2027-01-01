// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  ClipTrim.swift
//  claudeBlast
//
//  Which part of a take to keep, and how its two ends move. Centered, they
//  move together around the sound and can't cut into it; otherwise each is
//  on its own. No UI here (`RecordClipSheet`).
//  docs/design-recorded-audio.md §13.
//

import Foundation

nonisolated struct ClipTrim: Equatable, Sendable {
    enum End { case start, end }

    let duration: Double
    /// Where the voice is, first sound to last. Nil when it can't be told
    /// from the room.
    let sound: ClosedRange<Double>?
    private(set) var range: ClosedRange<Double>
    private(set) var isCentered: Bool
    /// The widest margin while centered, and so how far the waveform shows.
    private var reach = Self.close
    private static let close = 0.5

    /// A new take: trimmed to the sound with the usual air.
    init(recorded take: ClipAudio) {
        self.init(duration: take.duration, sound: take.sound, range: nil)
    }

    /// A saved clip: as it was left. One with uneven ends was made that way
    /// on purpose, so it opens with the ends apart.
    init(saved clip: ClipAudio) {
        self.init(duration: clip.duration, sound: clip.sound, range: 0...clip.duration)
    }

    init(duration: Double, sound: ClosedRange<Double>?, range: ClosedRange<Double>?) {
        self.duration = duration
        self.sound = sound
        self.range = range ?? 0...duration
        isCentered = false
        guard canCenter else { return }
        if range == nil {
            center()
        } else {
            isCentered = abs(before - after) < 0.05
            reach = max(Self.close, before, after)
        }
    }

    /// Nothing to center when the sound fills the take: a noisy room, or a
    /// clip already cut close.
    var canCenter: Bool {
        guard let sound else { return false }
        return sound.lowerBound > 0.02 || sound.upperBound < duration - 0.02
    }

    // MARK: - The three parts

    var total: Double { range.upperBound - range.lowerBound }
    /// The sound inside the kept part.
    private var kept: ClosedRange<Double> {
        guard let sound else { return range }
        return sound.clamped(to: range)
    }
    var before: Double { kept.lowerBound - range.lowerBound }
    var body: Double { kept.upperBound - kept.lowerBound }
    var after: Double { range.upperBound - kept.upperBound }

    /// What the waveform shows: close in while centered, so a small margin in
    /// a long take can be seen and dragged; otherwise all of it.
    var window: ClosedRange<Double> {
        guard isCentered, let sound else { return 0...duration }
        return max(0, sound.lowerBound - reach)...min(duration, sound.upperBound + reach)
    }

    // MARK: - Changes

    mutating func setCentered(_ on: Bool) {
        if on, canCenter { center() } else { isCentered = false }
    }

    private mutating func center() {
        isCentered = true
        reach = Self.close
        setMargin(ClipAudio.padding)
    }

    /// The same air on each side, as far as the recording has any.
    private mutating func setMargin(_ margin: Double) {
        guard let sound else { return }
        let margin = min(max(0, margin), reach)
        range = max(0, sound.lowerBound - margin)...min(duration, sound.upperBound + margin)
    }

    /// One end dragged by `seconds`, later being positive.
    func moving(_ end: End, by seconds: Double) -> ClipTrim {
        var moved = self
        if isCentered {
            moved.setMargin(max(before, after) + (end == .start ? -seconds : seconds))
        } else if end == .start {
            let latest = max(0, range.upperBound - ClipAudio.minSeconds)
            moved.range = min(max(0, range.lowerBound + seconds), latest)...range.upperBound
        } else {
            let earliest = min(duration, range.lowerBound + ClipAudio.minSeconds)
            moved.range = range.lowerBound...max(min(duration, range.upperBound + seconds), earliest)
        }
        return moved
    }
}
