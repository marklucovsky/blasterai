// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  ConceptKey.swift
//  claudeBlast
//

import Foundation

/// A word that exists only in one language: `ny:nsima` (`docs/localization-impact.md` §2).
///
/// Most words are language-neutral concepts (`cow`) that a board labels in its
/// own language. A few have no English concept to hang a label on, so a
/// caregiver types them with a language tag. The tag is written `ny:` and
/// stored `ny-`, because `:` already means something in a cell (`sys:` after
/// `>`) and keys are also asset file names.
///
/// A prefix is a tag only when it is a board language we know
/// (`BoardLanguage.options`), so `ok-sign` or `t-shirt` stay ordinary keys.
enum ConceptKey {
    private static let typedSeparator: Character = ":"
    private static let storedSeparator: Character = "-"

    /// Board language codes that can tag a word. English needs no tag.
    static var tags: Set<String> {
        Set(BoardLanguage.options.map(\.raw).filter { !$0.isEmpty })
    }

    /// The stored key for an already-normalized key: `ny:cow` → `ny-cow`.
    /// Anything without a known tag comes back unchanged.
    static func stored(_ key: String) -> String {
        guard let (tag, base) = split(key, on: typedSeparator) else { return key }
        return "\(tag)\(storedSeparator)\(base)"
    }

    /// The typed form of a stored key: `ny-cow` → `ny:cow`.
    static func display(_ key: String) -> String {
        guard let (tag, base) = split(key, on: storedSeparator) else { return key }
        return "\(tag)\(typedSeparator)\(base)"
    }

    /// The language a key is tagged with, or nil for an ordinary key.
    /// Accepts either form.
    static func language(of key: String) -> String? {
        (split(key, on: storedSeparator) ?? split(key, on: typedSeparator))?.tag
    }

    /// A key without its tag: `ny-cow` and `ny:cow` → `cow`.
    static func base(of key: String) -> String {
        (split(key, on: storedSeparator) ?? split(key, on: typedSeparator))?.base ?? key
    }

    /// The name a new word typed as `text` should get: the text without its
    /// tag, so `ny:nsima` is called "nsima" rather than "ny:nsima".
    static func name(fromTyped text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: typedSeparator) else { return trimmed }
        let tag = trimmed[..<colon].lowercased()
        let rest = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard tags.contains(tag), !rest.isEmpty else { return trimmed }
        return rest
    }

    private static func split(_ key: String, on separator: Character) -> (tag: String, base: String)? {
        guard let i = key.firstIndex(of: separator) else { return nil }
        let tag = String(key[..<i])
        let base = String(key[key.index(after: i)...])
        guard tags.contains(tag), !base.isEmpty else { return nil }
        return (tag, base)
    }
}
