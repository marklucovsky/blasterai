// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  KitDirectory.swift
//  claudeBlast
//
//  The kits anyone can get (docs/design-localization-packs.md, "The
//  directory"): kits.blasterai.app/blaster-kits/, the switch that turns kits
//  off, the link that opens one here, and the installed kit's own file.
//
//  Nothing identifying is sent: plain GETs for public files, no cookies. The
//  app asks only when Settings › Kits is open, a kit link is opened, or a kit
//  whose file isn't on this device is shared. Never at launch.
//

import CryptoKit
import Foundation

/// The one switch for kits (Settings › Advanced). Off hides them everywhere
/// and never contacts the directory; boards from installed kits keep working.
nonisolated enum KitsFeature {
    static var isOn: Bool {
        UserDefaults.standard.object(forKey: AppSettingsKey.kitsEnabled) as? Bool ?? true
    }
}

/// `blasterai://kits/<id>`: "Open in BlasterAI" on the directory's page. It
/// names a kit and nothing else; the file only ever comes from our directory.
nonisolated enum KitLink {
    static let scheme = "blasterai"

    static func kitID(in url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme, url.host()?.lowercased() == "kits",
              url.query() == nil, url.fragment() == nil else { return nil }
        let parts = url.path().split(separator: "/")
        guard parts.count == 1, isPlainID(String(parts[0])) else { return nil }
        return String(parts[0])
    }

    /// Letters, digits and hyphens: safe in an address and as a filename.
    static func isPlainID(_ id: String) -> Bool {
        id.wholeMatch(of: /[A-Za-z0-9-]{1,40}/) != nil
    }
}

/// One kit in the directory's `index.json` (kit-directory.py in the kit repo).
nonisolated struct KitListing: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let version: String
    /// The file's format, `ExportableKit.version`.
    let format: String
    let bytes: Int
    let sha256: String
    var language: String?
    var languageName: String?
    var nativeName: String?
    var released: String?
    var reviewed: Bool?
    var authorName: String?
    var goal: String?
    var notice: String?
    /// The kit's Talk and Print site, when anyone may open it.
    var player: String?
    var boards: [String]?
    var review: Review?

    /// How much of what the released file carries has been approved. It moves
    /// as reviews are merged, without a new release.
    nonisolated struct Review: Codable, Hashable, Sendable {
        nonisolated struct Part: Codable, Hashable, Sendable {
            let total: Int
            let approved: Int
            /// Labels still as the machine translated them.
            var machine: Int?
        }
        var labels: Part?
        var pictures: Part?
        var sounds: Part?
    }

    /// "Japanese (日本語)".
    var languageLine: String {
        let name = languageName ?? language ?? ""
        guard let nativeName, !nativeName.isEmpty, nativeName != name else { return name }
        return "\(name) (\(nativeName))"
    }
    var opensHere: Bool { format.hasPrefix("1.") }
    var fileURL: URL { KitDirectory.base.appending(path: "\(id).blasterkit") }
    /// The kit's place on the directory's page: the link to pass around.
    var pageURL: URL { URL(string: "#\(id)", relativeTo: KitDirectory.base)!.absoluteURL }
    var playerURL: URL? { player.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil } }
}

/// How an installed kit stands against the directory.
nonisolated enum KitStatus: Equatable, Sendable {
    case notListed
    case upToDate
    case updateAvailable(String)
    /// A test build of a version not released yet.
    case newerThanRelease
    case needsNewerApp(String)

    static func of(version: String, channel: String, listing: KitListing?) -> KitStatus {
        guard let listing else { return .notListed }
        if Kit.isNewer(version, than: listing.version) { return .newerThanRelease }
        // The release of a version replaces a test build of it.
        guard Kit.isNewer(listing.version, than: version) || channel == Kit.testChannel else { return .upToDate }
        return listing.opensHere ? .updateAvailable(listing.version) : .needsNewerApp(listing.version)
    }
}

enum KitDirectoryError: LocalizedError, Equatable {
    case unreachable
    case unreadable
    case changed
    case unknownKit(String)

    var errorDescription: String? {
        switch self {
        case .unreachable: "The kit directory can't be reached right now. Check the connection and try again."
        case .unreadable: "The kit directory's list could not be read. Try again later."
        case .changed: "The file that arrived is not the one the directory lists. It may have just been updated. Try again."
        case .unknownKit(let id): "There is no kit \u{201C}\(id)\u{201D} in the directory. It may have been withdrawn."
        }
    }
}

/// The directory's list, and the downloads from it.
@Observable
final class KitDirectory {
    static var base: URL {
        #if DEBUG
        // A local copy of the directory, for testing a change to it.
        if let raw = ProcessInfo.processInfo.environment["KIT_DIRECTORY_URL"], let url = URL(string: raw) { return url }
        #endif
        return URL(string: "https://kits.blasterai.app/blaster-kits/")!
    }

    /// What the last look found, kept so the list still shows offline.
    nonisolated struct Snapshot: Codable, Sendable {
        var checked: Date
        var kits: [KitListing]
    }

    private(set) var snapshot: Snapshot?
    /// Set when the latest look failed. A list shown with it is an older one,
    /// so nothing may be called up to date on its word.
    private(set) var failure: String?
    private(set) var isLoading = false
    /// Downloads under way, by kit id.
    private(set) var downloads: [String: Progress] = [:]

    var kits: [KitListing] { snapshot?.kits ?? [] }
    var isCurrent: Bool { snapshot != nil && failure == nil }

    private let session: URLSession
    private let cacheURL: URL

    init(session: URLSession? = nil, cacheURL: URL? = nil) {
        self.session = session ?? Self.plainSession()
        self.cacheURL = cacheURL ?? URL.cachesDirectory.appending(path: "KitDirectory.json")
        snapshot = (try? Data(contentsOf: self.cacheURL)).flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
    }

    /// No cookies, no cache on disk, nothing carried between launches.
    private static func plainSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }

    func listing(_ kitID: String) -> KitListing? { kits.first { $0.id == kitID } }

    /// The kit's standing, or nil when an older list can't say.
    func status(of kit: Kit) -> KitStatus? {
        guard snapshot != nil else { return nil }
        let status = KitStatus.of(version: kit.version, channel: kit.channel, listing: listing(kit.kitID))
        if !isCurrent, status == .upToDate || status == .notListed { return nil }
        return status
    }

    // MARK: - The list

    func load() async {
        guard KitsFeature.isOn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await session.data(from: Self.base.appending(path: "index.json"))
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                throw KitDirectoryError.unreachable
            }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw KitDirectoryError.unreachable }
            let found = Snapshot(checked: .now, kits: try Self.decode(data))
            snapshot = found
            failure = nil
            try? JSONEncoder().encode(found).write(to: cacheURL, options: .atomic)
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Reads each kit on its own, so one this build can't read leaves the rest.
    nonisolated static func decode(_ data: Data) throws -> [KitListing] {
        struct Index: Decodable {
            struct Entry: Decodable {
                let listing: KitListing?
                init(from decoder: Decoder) throws { listing = try? KitListing(from: decoder) }
            }
            let kits: [Entry]
        }
        guard let index = try? JSONDecoder().decode(Index.self, from: data) else { throw KitDirectoryError.unreadable }
        return index.kits.compactMap(\.listing).filter { KitLink.isPlainID($0.id) }
    }

    // MARK: - A file

    /// Downloads a kit to a temporary `.blasterkit`, checked against the list.
    func download(_ listing: KitListing) async throws -> URL {
        guard KitsFeature.isOn else { throw CancellationError() }
        defer { downloads[listing.id] = nil }
        let holder = TaskHolder()
        let session = session
        let file: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.downloadTask(with: listing.fileURL) { @Sendable url, response, error in
                    continuation.resume(with: Result {
                        if (error as? URLError)?.code == .cancelled { throw CancellationError() }
                        guard let url, (response as? HTTPURLResponse)?.statusCode == 200 else { throw KitDirectoryError.unreachable }
                        // The system deletes its file when this returns.
                        let folder = FileManager.default.temporaryDirectory.appending(path: "kit-\(UUID().uuidString)")
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let kept = folder.appending(path: "\(listing.id).blasterkit")
                        try FileManager.default.moveItem(at: url, to: kept)
                        return kept
                    })
                }
                downloads[listing.id] = task.progress
                holder.start(task)
            }
        } onCancel: { holder.cancel() }
        do {
            try await Self.verify(file, against: listing)
        } catch {
            Self.discard(file)
            throw error
        }
        return file
    }

    @concurrent nonisolated static func verify(_ file: URL, against listing: KitListing) async throws {
        let data = try Data(contentsOf: file)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == listing.bytes, hash == listing.sha256.lowercased() else { throw KitDirectoryError.changed }
    }

    /// Takes a downloaded file, and the folder made for it, away again.
    nonisolated static func discard(_ file: URL) {
        let folder = file.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix("kit-") else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Lets a cancelled Swift task cancel its download, whichever comes first.
    private nonisolated final class TaskHolder: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private var isCancelled = false

        func start(_ task: URLSessionDownloadTask) {
            lock.lock(); defer { lock.unlock() }
            self.task = task
            task.resume()
            if isCancelled { task.cancel() }
        }
        func cancel() {
            lock.lock(); defer { lock.unlock() }
            isCancelled = true
            task?.cancel()
        }
    }
}

/// The installed kits' own files, byte for byte as they arrived, so passing a
/// kit on passes on what was released. On this device only: a kit that came by
/// iCloud has none here until it is downloaded.
nonisolated struct KitFileStore: Sendable {
    static let shared = KitFileStore(folder: URL.applicationSupportDirectory.appending(path: "Kits"))
    let folder: URL

    func save(_ data: Data, kitID: String, version: String, channel: String) throws {
        remove(kitID)
        let url = path(kitID, version, channel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// The file of exactly this version: one another device has since updated is no use.
    func data(kitID: String, version: String, channel: String) -> Data? {
        try? Data(contentsOf: path(kitID, version, channel))
    }

    func has(kitID: String, version: String, channel: String) -> Bool {
        FileManager.default.fileExists(atPath: path(kitID, version, channel).path(percentEncoded: false))
    }

    func remove(_ kitID: String) {
        try? FileManager.default.removeItem(at: folder.appending(path: Self.safe(kitID)))
    }

    private func path(_ kitID: String, _ version: String, _ channel: String) -> URL {
        folder.appending(path: Self.safe(kitID)).appending(path: "\(Self.safe("\(version) \(channel)")).blasterkit")
    }

    /// A kit's id and version come from a file anyone can write, so nothing in
    /// them may act as a path.
    private static func safe(_ s: String) -> String {
        s.utf8.map { b in
            (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 45
                ? String(UnicodeScalar(b)) : String(format: "_%02x", b)
        }.joined()
    }
}
