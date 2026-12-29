// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  LabelBreaks.swift
//  claudeBlast
//
//  Where a tile label may break onto another line.
//

import Foundation

/// The pieces of a label a line may break between, and what joins them again.
///
/// Most languages break at spaces. Japanese and Chinese write none, so
/// 「ありがとうございます」 was one unbreakable word that shrank instead of
/// wrapping. There, a line may break between any two characters, except where
/// that would start a line with a character that belongs to the one before it
/// (small kana, the long-vowel mark, closing punctuation) or end a line with
/// an opening bracket.
///
/// The board (`TileFace`), the PDF (`BoardPDFRenderer`) and the kit site's
/// `review/talk/model.js` in the kit repo all follow these rules.
enum LabelBreaks {
    struct Units: Equatable {
        let units: [String]
        let joiner: String
        /// No spaces to break at: the caller draws the lines it was given,
        /// rather than leaving the text system to find its own.
        var isUnspaced: Bool { joiner.isEmpty }
    }

    static func units(_ label: String) -> Units {
        let words = label.split(separator: " ").map(String.init)
        guard words.count == 1, isUnspaced(words[0]) else { return Units(units: words, joiner: " ") }
        var units: [String] = []
        for character in words[0] {
            if let last = units.last?.last, neverStarts.contains(character) || neverEnds.contains(last) {
                units[units.count - 1].append(character)
            } else {
                units.append(String(character))
            }
        }
        return Units(units: units, joiner: "")
    }

    private static let neverStarts = Set("ぁぃぅぇぉっゃゅょゎゕゖァィゥェォッャュョヮヵヶーゝゞヽヾ々、。，．・：；！？」』）】〕〉》,.!?)")
    private static let neverEnds = Set("「『（【〔〈《(")

    /// Kana and Han throughout, whatever punctuation is mixed in. A label with
    /// any other letter ("Tシャツ", "iPad") keeps its one line.
    private static func isUnspaced(_ word: String) -> Bool {
        let letters = word.unicodeScalars.filter { $0.properties.isAlphabetic }
        return !letters.isEmpty && letters.allSatisfy { scalar in
            switch scalar.value {
            case 0x3005, 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF,
                 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: true
            default: false
            }
        }
    }
}
