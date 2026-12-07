// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  BoardLanguage.swift
//  claudeBlast
//

import AVFoundation
import Foundation
import SwiftUI

/// The languages a board can be set to, and what a board's language decides:
/// Talk Mode's locale and the voice (`docs/localization-impact.md` §12).
///
/// The list is curated rather than free-text BCP 47: each entry is one we have
/// thought through (labels, voice or silence, chrome strings).
enum BoardLanguage {
    struct Option: Identifiable, Hashable {
        /// Stored in `BlasterScene.languageRaw`; empty is English.
        let raw: String
        let name: String
        var id: String { raw }
    }

    static let options: [Option] = [
        Option(raw: "", name: "English"),
        Option(raw: "es", name: "Spanish (Español)"),
        Option(raw: "ny", name: "Chichewa (Chinyanja)"),
        Option(raw: "ny-MW", name: "Chichewa, Malawi pictures"),
        Option(raw: "en-MW", name: "English, Malawi pictures"),
        Option(raw: "ja", name: "Japanese (日本語)"),
    ]

    /// The language part of a tag: `"es-MX"` → `"es"`. Empty stays empty.
    static func base(_ raw: String) -> String {
        raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() } ?? ""
    }

    /// The picture look a tag asks for: its region, uppercased (`"ny-MW"` →
    /// `"MW"`). Empty when the tag has none, which means universal pictures.
    /// The language part decides speech, clips and AI; the region decides
    /// pictures (`TileArtVariant.lookRaw`). docs/design-language-art.md.
    static func look(_ raw: String) -> String {
        let parts = raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).dropFirst()
        let region = parts.first { part in
            (part.count == 2 && part.allSatisfy(\.isLetter)) || (part.count == 3 && part.allSatisfy(\.isNumber))
        }
        return region.map { String($0).uppercased() } ?? ""
    }

    /// The language a board's clips are filed under (`TileAudioVariant.languageRaw`):
    /// the language part only, `""` for English. `"ny-MW"` plays `ny` clips.
    static func clipLanguage(_ raw: String) -> String {
        isEnglish(raw) ? "" : base(raw)
    }

    static func isEnglish(_ raw: String) -> Bool {
        let b = base(raw)
        return b.isEmpty || b == "en"
    }

    /// The locale Talk Mode runs under on a board, or nil to keep the device's.
    static func locale(for raw: String) -> Locale? {
        isEnglish(raw) ? nil : Locale(identifier: raw)
    }

    /// What to speak a non-English board's words with.
    ///
    /// - The preferred voice (the profile's or the override), when it already
    ///   speaks the board's language.
    /// - Otherwise the best installed voice for the language: premium, then
    ///   enhanced, then default.
    /// - Otherwise nil: stay silent. Reading Chichewa with an English voice
    ///   says something nobody meant (§11.1); recorded audio is stage 5.
    ///
    /// `voices` is a parameter so the choice can be tested without the
    /// simulator's installed voices.
    static func voice(for raw: String, preferred: String?,
                      voices: [(identifier: String, language: String, quality: Int)]) -> String? {
        let want = base(raw)
        guard !want.isEmpty else { return preferred }
        if let preferred, let v = voices.first(where: { $0.identifier == preferred }),
           base(v.language) == want {
            return preferred
        }
        return voices
            .filter { base($0.language) == want }
            .max { $0.quality < $1.quality }?
            .identifier
    }

    /// The installed system voices, in the shape `voice(for:preferred:voices:)` takes.
    static var installedVoices: [(identifier: String, language: String, quality: Int)] {
        AVSpeechSynthesisVoice.speechVoices().map {
            ($0.identifier, $0.language, $0.quality.rawValue)
        }
    }
}

extension EnvironmentValues {
    /// The Setup domain's locale, carried into Talk Mode so caregiver menus
    /// opened from the board (Tools, the Home long-press) read like Settings
    /// rather than like the board. Nil outside Talk Mode.
    @Entry var setupLocale: Locale? = nil
}

extension View {
    /// Shows this view in the Setup domain's locale when one is set.
    func inSetupLocale() -> some View { modifier(SetupLocaleModifier()) }
}

extension String {
    /// `String(localized:)` in `locale`'s language rather than the app's: text
    /// built in code, which a `Text` cannot look up on its own, still follows
    /// the environment's locale (Setup's, when it follows the board).
    init(localized resource: LocalizedStringResource, in locale: Locale) {
        var resource = resource
        resource.locale = locale
        self.init(localized: resource)
    }
}

private struct SetupLocaleModifier: ViewModifier {
    @Environment(\.setupLocale) private var setupLocale
    @Environment(\.locale) private var locale
    func body(content: Content) -> some View {
        content.environment(\.locale, setupLocale ?? locale)
    }
}
