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
        // A bare language takes its likely region's pictures (`look`): `ny`
        // is Malawi's. `-001` (World) asks for universal pictures instead.
        Option(raw: "ny", name: "Chichewa (Chinyanja)"),
        Option(raw: "ny-001", name: "Chichewa, universal pictures"),
        Option(raw: "en-MW", name: "English, Malawi pictures"),
        Option(raw: "ja", name: "Japanese (日本語)"),
    ]

    /// The language part of a tag: `"es-MX"` → `"es"`. Empty stays empty.
    static func base(_ raw: String) -> String {
        raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() } ?? ""
    }

    /// The picture look a tag asks for: its region, uppercased (`"ny-MW"` →
    /// `"MW"`). The language part decides speech, clips and AI; the region
    /// decides pictures (`TileArtVariant.lookRaw`). docs/design-language-art.md.
    ///
    /// A tag with no region takes its language's likely one (CLDR likely
    /// subtags, `Locale.Language.maximalIdentifier`): a Chichewa board is
    /// nearly always a Malawian one, so `ny` means `MW`. Region `001` — the
    /// World, in UN M.49 — asks for universal pictures: `ny-001`. Empty is
    /// universal (the English default board).
    static func look(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let region = self.region(of: raw)
            ?? self.region(of: Locale.Language(identifier: raw).maximalIdentifier)
        guard let region, region != worldRegion else { return "" }
        return region
    }

    /// UN M.49 "World": the region that means universal pictures.
    static let worldRegion = "001"

    /// The region subtag a tag writes, uppercased; a script (`Hant`) is not
    /// one. Nil when it writes none.
    private static func region(of raw: String) -> String? {
        raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).dropFirst().first { part in
            (part.count == 2 && part.allSatisfy(\.isLetter)) || (part.count == 3 && part.allSatisfy(\.isNumber))
        }.map { String($0).uppercased() }
    }

    /// A tag's name for people: the list's, else the system's
    /// (`ny-MW` → "Chichewa (Malawi)"), else the tag.
    static func displayName(_ raw: String) -> String {
        options.first { $0.raw == raw }?.name
            ?? Locale.current.localizedString(forIdentifier: raw)
            ?? raw
    }

    /// The look a cell draws from: its own, else its page's, else its board's.
    /// Nil at a level means inherit; `""` is universal, chosen.
    static func effectiveLook(cell: String?, page: String?, board: String) -> String {
        cell ?? page ?? board
    }

    /// The look a mounted board brings to its pages on another board: its own
    /// region, or nil — inherit the host — when it names no language at all
    /// (a Me page, a board nobody set a language on). An `en` topic brings
    /// `""` and an `en-US` one `US` — universal pictures wherever there are no
    /// US ones — so a Malawi host never shows its pictures on either.
    static func mountedLook(_ raw: String) -> String? {
        raw.isEmpty ? nil : look(raw)
    }

    /// A page's cells with the page's look written into every cell that
    /// inherits, so each cell carries what it draws from. Nil changes nothing:
    /// the cells keep inheriting the board's.
    static func stamping(_ tiles: [TileEntry], pageLook: String?) -> [TileEntry] {
        guard let pageLook else { return tiles }
        return tiles.map { entry in
            guard entry.artLook == nil, !entry.isSpacer else { return entry }
            var stamped = entry
            stamped.artLook = pageLook
            return stamped
        }
    }

    /// Stamp who a mounted board's cells speak as (`SpeechSource`), the way
    /// `stamping` stamps their look. Nil leaves them to the active board.
    static func stampingSpeech(_ tiles: [TileEntry], source: SpeechSource?) -> [TileEntry] {
        guard let source else { return tiles }
        return tiles.map { entry in
            guard !entry.isSpacer else { return entry }
            var stamped = entry
            stamped.speechSource = source
            return stamped
        }
    }

    /// A language tag as a sheet writes it (`ny-MW`, `en`, `es-419`), tidied:
    /// language lowercased, region uppercased. Nil when it is not a tag.
    static func tag(_ raw: String) -> String? {
        let parts = raw.trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard let first = parts.first, (2...3).contains(first.count), first.allSatisfy(\.isLetter),
              parts.dropFirst().allSatisfy({ (2...8).contains($0.count) && $0.allSatisfy { $0.isLetter || $0.isNumber } })
        else { return nil }
        return ([first.lowercased()] + parts.dropFirst().map { part in
            part.count == 2 || part.allSatisfy(\.isNumber) ? part.uppercased() : part
        }).joined(separator: "-")
    }

    /// A look as a sheet or a caregiver writes it (`MW`, `jp-hkd`), tidied to
    /// uppercase. Nil unless it starts with a region (two letters or three
    /// digits) and every part after is 1–8 letters or digits.
    static func normalizedLook(_ raw: String) -> String? {
        let parts = raw.trimmingCharacters(in: .whitespaces).uppercased()
            .split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard let head = parts.first,
              (head.count == 2 && head.allSatisfy(\.isLetter)) || (head.count == 3 && head.allSatisfy(\.isNumber)),
              parts.dropFirst().allSatisfy({ (1...8).contains($0.count) && $0.allSatisfy { $0.isLetter || $0.isNumber } })
        else { return nil }
        // The World is universal.
        return head == worldRegion ? "" : parts.joined(separator: "-")
    }

    /// The looks a picture lookup tries, most specific first, universal not
    /// included: `"JP-HKD"` → `["JP-HKD", "JP"]`. A look smaller than a country
    /// falls back to the country, then to universal pictures.
    static func lookChain(_ look: String) -> [String] {
        var parts = look.split(separator: "-").map(String.init)
        var chain: [String] = []
        while !parts.isEmpty {
            chain.append(parts.joined(separator: "-"))
            parts.removeLast()
        }
        return chain
    }

    /// A look's name for people: the region's (`MW` → "Malawi"), else the raw
    /// string. `""` is "Universal".
    static func lookName(_ look: String, locale: Locale = .current) -> String {
        if look.isEmpty { return String(localized: "Universal") }
        let head = look.split(separator: "-").first.map(String.init) ?? look
        guard let region = locale.localizedString(forRegionCode: head) else { return look }
        return head == look ? region : "\(region) (\(look))"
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
