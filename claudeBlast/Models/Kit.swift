// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  Kit.swift
//  claudeBlast
//
//  An installed language or look kit (docs/design-localization-packs.md).
//

import Foundation
import SwiftData

/// What a kit may carry. One object, two kinds: they install, update,
/// uninstall and warn the same way, and differ only in what they may bring.
nonisolated enum KitKind: String, Codable, CaseIterable, Sendable {
    /// Base support for a language: a label table, and optionally looks,
    /// clips, words unique to the language and default boards. `kit:ny-MW`.
    case language
    /// Pictures for one look and nothing else, such as `JP-modern` over
    /// `kit:ja`. Its look falls back by name (`BoardLanguage.lookChain`).
    case look
}

/// One word's localization in a kit: what it shows, and what it says when
/// that differs (`labels.csv`'s `says` column).
nonisolated struct KitWordLabel: Codable, Equatable, Sendable {
    var label: String
    var says: String?
}

/// A kit's label table, stored as one JSON blob on `Kit`.
nonisolated struct KitLabelTable: Codable, Equatable, Sendable {
    /// Word key → label.
    var words: [String: KitWordLabel] = [:]
    /// Page key → title.
    var pages: [String: String] = [:]

    var isEmpty: Bool { words.isEmpty && pages.isEmpty }
}

/// A kit installed on this account.
///
/// **Synced**, because a kit is account-wide like the boards that depend on
/// it: installed on the iPad, it is there on the phone. Its words, pictures,
/// clips and boards are ordinary rows stamped `kit:<kitID>` (`sourceID`), so
/// `Footprint` can take them away again; this row holds only what has no
/// other home: the manifest and the label table. Bound by the additive-only
/// rules in `SchemaVersions.swift`; deduplicated by `kitID` in code.
@Model
final class Kit {
    var id: String = UUID().uuidString
    /// `ny-MW`, `ja-modern`. The dedup key; rows it brings are stamped `kit:<kitID>`.
    var kitID: String = ""
    /// `KitKind.rawValue`.
    var kindRaw: String = KitKind.language.rawValue
    /// The kit's own content version, such as `2026.12.1`. Compared by
    /// `Kit.isNewer`, segment by segment.
    var version: String = ""
    var name: String = ""
    /// BCP 47 language the labels are in. Empty for a look kit.
    var language: String = ""
    /// The look its pictures are drawn for (`MW`, `JP-modern`). May be empty.
    var look: String = ""
    /// The kit this one builds on (`ja` for `ja-modern`). Empty for none.
    var extends: String = ""
    /// The kit's own claim that a native speaker reviewed its labels.
    var reviewed: Bool = false
    var authorName: String = ""
    /// The recorded voice its sounds are in (`ny:mms-1`). A board that lists
    /// this kit and names no voice of its own speaks in it
    /// (`BlasterScene.speakingVoice`). Empty: universal clips, or none.
    var voice: String = ""
    /// The day it was released, `2026-12-30`. Empty for a test build, or a
    /// kit made before files said.
    var released: String = ""
    /// `release`, or `Kit.testChannel`. Empty in a kit made before files said.
    var channel: String = ""
    /// What the kit is for, in its makers' words.
    var goal: String = ""
    /// Credits and terms that travel with what it carries (its sounds' licence).
    var notice: String = ""
    var installed: Date = Date.now

    /// `KitLabelTable` as JSON. External storage: a full vocabulary's table
    /// is tens of kilobytes.
    @Attribute(.externalStorage) var labelsData: Data = Data()

    var kind: KitKind { KitKind(rawValue: kindRaw) ?? .language }

    /// False once it has been deleted, here or by another device. Reading any
    /// stored property after that is a crash, so a view that can outlive its
    /// kit asks this first.
    var isInstalled: Bool { !isDeleted && modelContext != nil }

    /// The owner stamp on everything this kit brings.
    var owner: String { Kit.owner(kitID) }

    var labels: KitLabelTable {
        get { (try? JSONDecoder().decode(KitLabelTable.self, from: labelsData)) ?? KitLabelTable() }
        set { labelsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    init(kitID: String, kind: KitKind, version: String, name: String,
         language: String = "", look: String = "", extends: String = "",
         reviewed: Bool = false, authorName: String = "", voice: String = "",
         released: String = "", channel: String = "", goal: String = "", notice: String = "",
         labels: KitLabelTable = KitLabelTable()) {
        self.kitID = kitID
        self.kindRaw = kind.rawValue
        self.version = version
        self.name = name
        self.language = language
        self.look = look
        self.extends = extends
        self.reviewed = reviewed
        self.authorName = authorName
        self.voice = voice
        self.released = released
        self.channel = channel
        self.goal = goal
        self.notice = notice
        self.installed = .now
        self.labels = labels
    }
}

extension Kit {
    static let ownerPrefix = "kit:"
    nonisolated static let testChannel = "test"

    /// `2026.12.1`, or `2026.12.1 (test build)`.
    var versionLine: String { Kit.versionLine(version, channel: channel) }
    static func versionLine(_ version: String, channel: String) -> String {
        channel == testChannel ? "\(version) (test build)" : version
    }

    /// `kit:<id>`, the `sourceID` of every row a kit brings.
    static func owner(_ kitID: String) -> String { ownerPrefix + kitID }

    /// The `systemSceneKey` of a kit's own board: `kit:<id>/<board key>`.
    /// Non-empty, so the board is system-owned (read-only, edits copy, and
    /// `CloudKitDedupReconciler` collapses the copies two devices install).
    static func boardKey(kitID: String, board: String) -> String {
        "\(owner(kitID))/\(board)"
    }

    /// The kit a system-owned board belongs to, or nil for any other board.
    static func kitID(ofBoardKey key: String) -> String? {
        guard key.hasPrefix(ownerPrefix) else { return nil }
        let rest = key.dropFirst(ownerPrefix.count)
        return rest.split(separator: "/", maxSplits: 1).first.map(String.init)
    }

    /// True when `a` is a later version than `b`, compared segment by segment
    /// as numbers where they are numbers (`2026.12.10` > `2026.12.9`).
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(whereSeparator: { ".-".contains($0) })
        let y = b.split(whereSeparator: { ".-".contains($0) })
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? String(x[i]) : "0"
            let q = i < y.count ? String(y[i]) : "0"
            if let m = Int(p), let n = Int(q) {
                if m != n { return m > n }
            } else if p != q {
                return p > q
            }
        }
        return false
    }

    static func find(_ kitID: String, context: ModelContext) -> Kit? {
        let descriptor = FetchDescriptor<Kit>(predicate: #Predicate { $0.kitID == kitID })
        return try? context.fetch(descriptor).first
    }

    /// Every installed kit, by name.
    static func all(in context: ModelContext) -> [Kit] {
        let descriptor = FetchDescriptor<Kit>(sortBy: [SortDescriptor(\.name)])
        return (try? context.fetch(descriptor)) ?? []
    }
}
