// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  KitsView.swift
//  claudeBlast
//
//  Settings → Boards and Vocabulary → Kits, an installed kit's page, and the
//  import sheet for a `.blasterkit` file or a kit link (docs/design-localization-packs.md).
//

import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Settings › Boards and Vocabulary › Kits: the installed kits and whether each
/// is current, the ones our directory offers, and a file someone sent.
struct KitsView: View {
    @Query(sort: \Kit.name) private var kits: [Kit]

    @State private var directory = KitDirectory()
    @State private var getting: [String: Task<Void, Never>] = [:]
    @State private var importing: ImportSheetURL?
    @State private var isChoosingFile = false
    @State private var error: String?

    /// Out-of-date kits first.
    private var installed: [Kit] {
        let (behind, rest) = kits.filter(\.isInstalled).reduce(into: ([Kit](), [Kit]())) { lists, kit in
            if case .updateAvailable = directory.status(of: kit) { lists.0.append(kit) } else { lists.1.append(kit) }
        }
        return behind + rest
    }

    private var available: [KitListing] {
        let have = Set(kits.filter(\.isInstalled).map(\.kitID))
        return directory.kits.filter { !have.contains($0.id) }
    }

    var body: some View {
        List {
            Section {
                if installed.isEmpty {
                    Text("No kits installed.").foregroundStyle(.secondary)
                }
                ForEach(installed) { kit in
                    NavigationLink {
                        KitPage(kit: kit, directory: directory)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kit.name.isEmpty ? kit.kitID : kit.name).font(.headline)
                            Text("Version \(kit.versionLine)").font(.footnote).foregroundStyle(.secondary)
                            KitStatusLine(status: directory.status(of: kit))
                        }
                    }
                }
            } header: {
                Text("Your Kits")
            }
            fromBlasterAI
            Section {
                Button("Install from a File\u{2026}") { isChoosingFile = true }
                Link("Browse Kits on the Web", destination: KitDirectory.base)
            } footer: {
                Text("A language kit brings a language\u{2019}s labels, pictures, sounds and boards. A look kit brings pictures for one look. Someone can also send you a kit\u{2019}s file.")
            }
        }
        .navigationTitle("Kits")
        .task { await directory.load() }
        .refreshable { await directory.load() }
        .onDisappear { if importing == nil { getting.values.forEach { $0.cancel() } } }
        .kitImport($importing, isChoosingFile: $isChoosingFile, error: $error)
    }

    /// Each kit is a card of its own; what the list itself has to say comes first.
    @ViewBuilder
    private var fromBlasterAI: some View {
        if directory.failure != nil || directory.snapshot == nil || available.isEmpty {
            Section {
                if let failure = directory.failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await directory.load() } }
                } else if directory.snapshot == nil {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Text(directory.kits.isEmpty ? "No kits are published yet." : "You have every kit.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("From BlasterAI")
            } footer: {
                if directory.failure != nil, let checked = directory.snapshot?.checked {
                    Text("This list is from \(checked.formatted(date: .abbreviated, time: .shortened)).")
                }
            }
        }
        ForEach(available) { listing in
            Section {
                card(listing)
                if let review = listing.review { KitReviewRows(review: review) }
            } header: {
                if directory.failure == nil, listing.id == available.first?.id { Text("From BlasterAI") }
            }
            .listSectionSpacing(16)
        }
    }

    private func card(_ listing: KitListing) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(listing.name).font(.headline)
                Text(listing.languageLine).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if !listing.opensHere {
                Text("Needs a newer BlasterAI").font(.footnote).foregroundStyle(.secondary)
            } else if let progress = directory.downloads[listing.id] {
                ProgressView(progress).labelsHidden().frame(width: 90)
                Button("Cancel") { getting[listing.id]?.cancel() }.buttonStyle(.borderless)
            } else {
                Button("Get") { get(listing) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Get \(listing.name)")
            }
        }
        .padding(.vertical, 4)
    }

    private func get(_ listing: KitListing) {
        getting[listing.id] = Task {
            do {
                importing = ImportSheetURL(url: try await directory.download(listing))
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                await directory.load()
            }
        }
    }
}

/// How far a kit's review has got: approved out of what it carries, a line each.
private struct KitReviewRows: View {
    let review: KitListing.Review
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                row("Labels", review.labels)
                row("Pictures", review.pictures)
                row("Sounds", review.sounds)
            }
            if let machine = review.labels?.machine, machine > 0 {
                Text("\(machine) labels are still as a machine translated them").foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func row(_ title: LocalizedStringKey, _ part: KitListing.Review.Part?) -> some View {
        if let part, part.total > 0 {
            GridRow {
                Text(title)
                // The largest text sizes need the room for the words.
                if !typeSize.isAccessibilitySize {
                    ProgressView(value: Double(min(part.approved, part.total)), total: Double(part.total))
                        .tint(.green)
                        .accessibilityHidden(true)
                }
                Group {
                    if part.approved == part.total {
                        Text("All \(part.total) approved")
                    } else {
                        Text("\(part.approved) of \(part.total) approved")
                    }
                }
                .monospacedDigit().foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// One line on how an installed kit stands; nothing when that isn't known.
private struct KitStatusLine: View {
    let status: KitStatus?

    var body: some View {
        switch status {
        case .updateAvailable(let version):
            line("Version \(version) is available", icon: "arrow.up.circle.fill")
                .fontWeight(.medium).foregroundStyle(.orange)
        case .upToDate:
            line("Up to date", icon: "checkmark.circle").foregroundStyle(.secondary)
        case .newerThanRelease:
            Text("Newer than the released version").font(.footnote).foregroundStyle(.secondary)
        case .needsNewerApp(let version):
            Text("Version \(version) needs a newer BlasterAI").font(.footnote).foregroundStyle(.secondary)
        case .notListed, nil:
            EmptyView()
        }
    }

    /// Not a `Label`: a list sets its icon in a column of its own.
    private func line(_ text: LocalizedStringKey, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(text)
        }
        .font(.footnote)
    }
}

private extension View {
    /// The confirm sheet every kit goes through, the picker that shows only
    /// `.blasterkit` files, and the alert for either.
    func kitImport(_ importing: Binding<ImportSheetURL?>, isChoosingFile: Binding<Bool> = .constant(false),
                   error: Binding<String?>) -> some View {
        self
            .fileImporter(isPresented: isChoosingFile, allowedContentTypes: [.blasterKit]) { result in
                switch result {
                case .success(let url): importing.wrappedValue = ImportSheetURL(url: url)
                case .failure(let failure): error.wrappedValue = failure.localizedDescription
                }
            }
            .sheet(item: importing) { item in
                KitImportSheet(url: item.url) { importing.wrappedValue = nil }
                    .onDisappear { KitDirectory.discard(item.url) }
            }
            .alert("Kits", isPresented: Binding(get: { error.wrappedValue != nil },
                                               set: { if !$0 { error.wrappedValue = nil } })) {
                Button("OK", role: .cancel) { error.wrappedValue = nil }
            } message: {
                Text(error.wrappedValue ?? "")
            }
    }
}

/// An installed kit: what it is, what it brings, what depends on it.
private struct KitPage: View {
    let kit: Kit
    let directory: KitDirectory

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(TileImageResolver.self) private var resolver
    @Query private var kits: [Kit]
    @Query private var pictures: [TileArtVariant]
    @Query private var sounds: [TileAudioVariant]

    @State private var isUninstalling = false
    @State private var uninstallSummary = ""
    @State private var importing: ImportSheetURL?
    @State private var sharing: ExportedFile?
    @State private var error: String?
    @State private var working: Task<Void, Never>?

    init(kit: Kit, directory: KitDirectory) {
        self.kit = kit
        self.directory = directory
        let owner = kit.owner
        _pictures = Query(filter: #Predicate { $0.sourceID == owner })
        _sounds = Query(filter: #Predicate { $0.sourceID == owner })
    }

    private var listing: KitListing? { directory.listing(kit.kitID) }
    /// The listing, when it describes the very release installed here. It fills
    /// in what a file made before the release stamped it doesn't say.
    private var sameRelease: KitListing? {
        listing.flatMap { $0.version == kit.version && kit.channel != Kit.testChannel ? $0 : nil }
    }
    private var released: String { kit.released.isEmpty ? sameRelease?.released ?? "" : kit.released }
    private var goal: String { kit.goal.isEmpty ? sameRelease?.goal ?? "" : kit.goal }
    private var notice: String { kit.notice.isEmpty ? sameRelease?.notice ?? "" : kit.notice }

    /// Nothing once the kit is gone: the page is still drawn while it slides
    /// away after an uninstall, and iCloud can remove the kit under it.
    var body: some View {
        if kit.isInstalled { page }
    }

    private var page: some View {
        List {
            Section {
                switch directory.status(of: kit) {
                case .updateAvailable(let version):
                    KitStatusLine(status: .updateAvailable(version))
                    if let listing { fetchRow("Update", listing) }
                case .upToDate:
                    KitStatusLine(status: .upToDate)
                    if let listing { fetchRow("Reinstall", listing) }
                case let status:
                    KitStatusLine(status: status)
                }
                shareRow
                if let player = listing?.playerURL { Link("Try It on the Web", destination: player) }
            }
            Section {
                LabeledContent("Kind", value: kit.kind == .language ? "Language" : "Look")
                LabeledContent("Version", value: kit.versionLine)
                if let day = KitDates.day(released) { LabeledContent("Released", value: day) }
                if !kit.authorName.isEmpty { LabeledContent("From", value: kit.authorName) }
                if !kit.language.isEmpty {
                    LabeledContent("Language", value: BoardLanguage.displayName(kit.language))
                }
                if !kit.look.isEmpty { LabeledContent("Look", value: BoardLanguage.lookName(kit.look)) }
                if !kit.extends.isEmpty { LabeledContent("Builds On", value: kitName(kit.extends)) }
                if kit.kind == .language {
                    LabeledContent("Reviewed", value: kit.reviewed ? "Yes" : "Not yet")
                }
            } header: {
                Text("About This Kit")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if !goal.isEmpty { Text(goal) }
                    if kit.kind == .language, !kit.reviewed {
                        Text("Its labels have not been reviewed in full by a native speaker.")
                    }
                    if !notice.isEmpty { Text(notice) }
                }
            }
            if let review = sameRelease?.review {
                Section("Review So Far") { KitReviewRows(review: review) }
            }
            Section("Brings") {
                if kit.kind == .language {
                    LabeledContent("Labels", value: "\(KitLabels.decoded(kit).words.count)")
                }
                if !pictures.isEmpty { LabeledContent("Pictures", value: "\(pictures.count)") }
                if !sounds.isEmpty { LabeledContent("Sounds", value: "\(sounds.count)") }
                ForEach(KitInstaller.kitBoards(kit.kitID, context: modelContext)) { board in
                    LabeledContent("Board", value: board.name)
                }
            }
            let dependents = KitInstaller.dependents(of: kit.kitID, context: modelContext)
            if !dependents.boards.isEmpty {
                Section("Your Boards Using It") {
                    ForEach(dependents.boards) { Text($0.name) }
                }
            }
            Section {
                Button("Uninstall", role: .destructive) { confirmUninstall() }
            }
        }
        .navigationTitle(kit.name.isEmpty ? kit.kitID : kit.name)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { if importing == nil, sharing == nil { working?.cancel() } }
        .kitImport($importing, error: $error)
        .sheet(item: $sharing) { ActivityView(items: [$0.url]) }
        .alert("Uninstall \u{201C}\(kit.name)\u{201D}?", isPresented: $isUninstalling) {
            Button("Uninstall", role: .destructive) { uninstall() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(uninstallSummary)
        }
    }

    // MARK: - Update and share

    @ViewBuilder
    private func fetchRow(_ title: LocalizedStringKey, _ listing: KitListing) -> some View {
        if let progress = directory.downloads[kit.kitID] {
            HStack {
                ProgressView(progress).labelsHidden()
                Button("Cancel") { working?.cancel() }.buttonStyle(.borderless)
            }
        } else {
            Button(title) {
                fetch(listing) { importing = ImportSheetURL(url: $0) }
            }
        }
    }

    /// The file as it was released, from this device or, for a kit that came by
    /// iCloud, from the directory; and the link, for a kit the directory has.
    @ViewBuilder
    private var shareRow: some View {
        let held = KitFileStore.shared.has(kitID: kit.kitID, version: kit.version, channel: kit.channel)
        if held || listing != nil {
            Menu {
                if held {
                    Button { shareHeld() } label: { Label("Send the Kit\u{2019}s File", systemImage: "doc") }
                } else if let sameRelease {
                    Button { fetch(sameRelease) { share($0) } } label: { Label("Send the Kit\u{2019}s File", systemImage: "doc") }
                }
                if let listing {
                    ShareLink(item: listing.pageURL) { Label("Send a Link", systemImage: "link") }
                }
            } label: {
                // The whole row opens it, as the rows around it do.
                Text("Share").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
        } else {
            Text("To share this kit, install it from its file on this device.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var fileName: String { "\(kit.kitID)-\(kit.version)".replacingOccurrences(of: "/", with: "-") + ".blasterkit" }

    private func shareHeld() {
        guard let data = KitFileStore.shared.data(kitID: kit.kitID, version: kit.version, channel: kit.channel) else { return }
        do { sharing = try ExportedFile.write(data, named: fileName) } catch { self.error = error.localizedDescription }
    }

    private func share(_ file: URL) {
        defer { KitDirectory.discard(file) }
        do {
            let data = try Data(contentsOf: file)
            try? KitFileStore.shared.save(data, kitID: kit.kitID, version: kit.version, channel: kit.channel)
            sharing = try ExportedFile.write(data, named: fileName)
        } catch { self.error = error.localizedDescription }
    }

    private func fetch(_ listing: KitListing, then use: @escaping (URL) -> Void) {
        working = Task {
            do {
                use(try await directory.download(listing))
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                await directory.load()
            }
        }
    }

    // MARK: - Uninstall

    private func kitName(_ kitID: String) -> String {
        kits.first { $0.isInstalled && $0.kitID == kitID }.map(\.name) ?? "\(kitID) (not installed)"
    }

    private func confirmUninstall() {
        let (boards, rows) = KitInstaller.uninstallPlan(kit.kitID, context: modelContext)
        let dependents = KitInstaller.dependents(of: kit.kitID, context: modelContext)
        var lines: [String] = []
        if !boards.isEmpty {
            lines.append("Removes its board\(boards.count == 1 ? "" : "s"): \(boards.map(\.name).joined(separator: ", ")).")
        }
        if !rows.isEmpty { lines.append("Removes \(rows.summary).") }
        if !dependents.boards.isEmpty {
            let n = dependents.boards.count
            lines.append("\(n) board\(n == 1 ? " depends" : "s depend") on it and will not work correctly: \(dependents.boards.map(\.name).joined(separator: ", ")). Their labels go back to English, pictures to universal, and sound to speech.")
        }
        if !dependents.kits.isEmpty {
            lines.append("Built on by: \(dependents.kits.map(\.name).joined(separator: ", ")).")
        }
        uninstallSummary = lines.joined(separator: "\n\n")
        isUninstalling = true
    }

    private func uninstall() {
        let kitID = kit.kitID
        dismiss()
        do {
            try KitInstaller.uninstall(kitID, context: modelContext)
            resolver.invalidateSyncedArt()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

enum KitDates {
    /// `2026-12-30` as this device writes a date; nil for anything else.
    static func day(_ raw: String) -> String? {
        (try? Date.ISO8601FormatStyle().year().month().day().parse(raw))
            .map { $0.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt)) }
    }
}

/// Settings › Advanced: the one switch for kits (`KitsFeature`).
struct KitsSwitchSection: View {
    @AppStorage(AppSettingsKey.kitsEnabled) private var isOn = true

    var body: some View {
        Section {
            Toggle("Kits", isOn: $isOn)
        } footer: {
            Text("Kits add languages and looks. Off hides them, and the app never contacts kits.blasterai.app. Boards from kits already installed keep working.")
        }
    }
}

/// A kit's file or link opened while kits are off: say so, rather than nothing.
struct KitsOffSheet: View {
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ContentUnavailableView("Kits Are Turned Off", systemImage: "shippingbox",
                                   description: Text("Turn them on in Settings \u{203A} Advanced, then open this again."))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done", action: onDismiss) } }
        }
    }
}

/// `blasterai://kits/<id>`: finds the kit in the directory, downloads it, and
/// hands it to the same confirm sheet a file gets.
struct KitLinkSheet: View {
    let kitID: String
    let onDismiss: () -> Void

    @State private var directory = KitDirectory()
    @State private var file: URL?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let file {
                KitImportSheet(url: file, onDismiss: onDismiss)
            } else {
                NavigationStack {
                    Group {
                        if let error {
                            ContentUnavailableView {
                                Label("Could Not Get the Kit", systemImage: "exclamationmark.triangle")
                            } description: {
                                Text(error)
                            } actions: {
                                Button("Try Again") { attempt += 1 }
                            }
                        } else if let progress = directory.downloads[kitID] {
                            ProgressView(progress).labelsHidden().padding(40)
                        } else {
                            ProgressView("Finding the kit\u{2026}")
                        }
                    }
                    .navigationTitle(directory.listing(kitID)?.name ?? "Install Kit")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDismiss) } }
                }
            }
        }
        .task(id: attempt) { await get() }
        .onDisappear { if let file { KitDirectory.discard(file) } }
    }

    private func get() async {
        guard file == nil else { return }
        error = nil
        await directory.load()
        if let failure = directory.failure { error = failure; return }
        do {
            guard let listing = directory.listing(kitID) else { throw KitDirectoryError.unknownKit(kitID) }
            guard listing.opensHere else { throw KitImportError.unsupportedVersion(listing.format) }
            file = try await directory.download(listing)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Confirm-before-install for a `.blasterkit` file.
struct KitImportSheet: View {
    let url: URL
    let onDismiss: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(TileImageResolver.self) private var resolver

    @State private var file: ExportableKit?
    /// The file as it arrived, kept so the kit can be passed on.
    @State private var data: Data?
    @State private var standing: KitInstaller.Standing = .new
    @State private var error: String?
    @State private var result: KitInstaller.Result?

    var body: some View {
        NavigationStack {
            Group {
                if let error {
                    ContentUnavailableView("Could Not Install", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else if let result {
                    resultView(result)
                } else if let file {
                    preview(file)
                } else {
                    ProgressView("Loading kit…")
                }
            }
            .navigationTitle("Install Kit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? "Cancel" : "Done") { onDismiss() }
                }
                if let file, result == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(actionTitle) { install(file) }
                            .disabled(isOlder)
                    }
                }
            }
        }
        .task { load() }
    }

    private var isOlder: Bool {
        if case .older = standing { return true }
        return false
    }

    private var actionTitle: String {
        switch standing {
        case .new: "Install"
        case .update: "Update"
        case .same: "Reinstall"
        case .older: "Install"
        }
    }

    @ViewBuilder
    private func preview(_ file: ExportableKit) -> some View {
        let manifest = file.kit
        let tiles = file.tiles ?? []
        let pictures = tiles.reduce(0) { $0 + ($1.art?.count ?? 0) }
        let sounds = tiles.reduce(0) { $0 + ($1.audio?.count ?? 0) }
        List {
            switch standing {
            case .update(let from):
                Section { Label("Updates version \(from) to \(manifest.version).", systemImage: "arrow.up.circle") }
            case .same:
                Section { Label("This version is already installed. Reinstalling repairs it.", systemImage: "info.circle") }
            case .older(let installed):
                Section { Label("Version \(installed) is already installed, newer than this file.", systemImage: "exclamationmark.triangle") }
            case .new:
                EmptyView()
            }
            Section {
                LabeledContent("Kit", value: manifest.name)
                LabeledContent("Kind", value: manifest.kind == KitKind.look.rawValue ? "Look" : "Language")
                LabeledContent("Version", value: Kit.versionLine(manifest.version, channel: manifest.channel ?? ""))
                if let day = KitDates.day(manifest.released ?? "") { LabeledContent("Released", value: day) }
                if let language = manifest.language, !language.isEmpty {
                    LabeledContent("Language", value: BoardLanguage.displayName(language))
                }
                if let look = manifest.look, !look.isEmpty {
                    LabeledContent("Look", value: BoardLanguage.lookName(look))
                }
                if let author = manifest.authorName, !author.isEmpty {
                    LabeledContent("From", value: author)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let goal = manifest.goal, !goal.isEmpty { Text(goal) }
                    if manifest.reviewed != true, manifest.kind == KitKind.language.rawValue {
                        Text("Its labels have not been reviewed in full by a native speaker.")
                    }
                    if let notice = manifest.notice, !notice.isEmpty { Text(notice) }
                }
            }
            Section("Brings") {
                if let labels = file.labels, !labels.isEmpty { LabeledContent("Labels", value: "\(labels.count)") }
                if pictures > 0 { LabeledContent("Pictures", value: "\(pictures)") }
                if sounds > 0 { LabeledContent("Sounds", value: "\(sounds)") }
                ForEach(file.boards ?? [], id: \.name) { board in
                    LabeledContent("Board", value: board.name)
                }
            }
        }
    }

    @ViewBuilder
    private func resultView(_ result: KitInstaller.Result) -> some View {
        List {
            Section {
                LabeledContent("Kit", value: result.kit.name)
                if result.newWords > 0 { LabeledContent("New words", value: "\(result.newWords)") }
                if result.pictures > 0 { LabeledContent("Pictures", value: "\(result.pictures)") }
                if result.sounds > 0 { LabeledContent("Sounds", value: "\(result.sounds)") }
                ForEach(result.boards, id: \.id) { board in
                    LabeledContent("Board", value: board.name)
                }
                if !result.removed.isEmpty {
                    LabeledContent("Removed", value: result.removed.summary)
                }
            } header: {
                Text(result.wasUpdate ? "Kit updated" : "Kit installed")
            } footer: {
                Text("Find it under Settings → Boards and Vocabulary → Kits. A board uses its labels when the board is in the kit's language and lists the kit.")
            }
        }
    }

    private func load() {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let bytes = try Data(contentsOf: url)
            let decoded = try KitInstaller.decode(bytes)
            data = bytes
            standing = KitInstaller.standing(decoded, context: modelContext)
            file = decoded
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func install(_ file: ExportableKit) {
        do {
            result = try KitInstaller.install(file, data: data, context: modelContext)
            resolver.invalidateSyncedArt()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
