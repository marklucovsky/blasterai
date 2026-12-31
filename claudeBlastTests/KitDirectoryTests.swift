// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  KitDirectoryTests.swift
//  claudeBlastTests
//
//  L7: the kit directory, kit links, the kept file, and the switch.
//  docs/design-localization-packs.md, "The directory".
//

import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import claudeBlast

/// Answers the directory's requests from memory.
private final class DirectoryStub: URLProtocol {
    nonisolated(unsafe) static var files: [String: Data] = [:]
    nonisolated(unsafe) static var asked: [URLRequest] = []

    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DirectoryStub.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.asked.append(request)
        guard let url = request.url, !Self.files.isEmpty else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let data = Self.files[url.lastPathComponent]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: data == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension SerialTests {
@MainActor
@Suite(.serialized)
struct KitDirectoryTests {

    private func temp() -> URL { FileManager.default.temporaryDirectory.appending(path: "kits-test-\(UUID().uuidString)") }

    private func kitData(id: String = "ja-JP", version: String = "2026.12.1", channel: String? = nil) throws -> Data {
        var kit: [String: Any] = ["id": id, "kind": "language", "version": version, "name": "Japanese", "language": "ja-JP",
                                  "authorName": "Team", "goal": "Talkers.", "notice": "Credit."]
        if let channel { kit["channel"] = channel }
        if channel == "release" { kit["released"] = "2026-12-30" }
        return try JSONSerialization.data(withJSONObject: ["@type": BlasterKitFormat.mediaType, "version": "1.0.0", "kit": kit,
                                                           "labels": ["eat": ["label": "たべる"]]])
    }

    private func entry(_ data: Data, id: String = "ja-JP", version: String = "2026.12.1", format: String = "1.0.0") -> [String: Any] {
        ["id": id, "name": "Japanese — Japan", "version": version, "format": format, "bytes": data.count,
         "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
         "languageName": "Japanese", "nativeName": "日本語",
         "review": ["labels": ["total": 1125, "approved": 3, "machine": 1100]], "somethingNew": [1, 2]]
    }

    private func index(_ kits: [Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["schema": 1, "kits": kits])
    }

    private func listing(version: String, format: String = "1.0.0") throws -> KitListing {
        try #require(try KitDirectory.decode(try index([entry(Data(), version: version, format: format)])).first)
    }

    // MARK: - Standing

    @Test func aKitsStatusFollowsVersionChannelAndFormat() throws {
        let released = try listing(version: "2026.12.10")
        #expect(KitStatus.of(version: "2026.12.9", channel: "", listing: released) == .updateAvailable("2026.12.10"))
        #expect(KitStatus.of(version: "2026.12.10", channel: "release", listing: released) == .upToDate)
        #expect(KitStatus.of(version: "2026.12.10", channel: "", listing: released) == .upToDate, "made before files said")
        #expect(KitStatus.of(version: "2026.12.10", channel: "test", listing: released) == .updateAvailable("2026.12.10"))
        #expect(KitStatus.of(version: "2026.12.11", channel: "test", listing: released) == .newerThanRelease)
        #expect(KitStatus.of(version: "1", channel: "", listing: nil) == .notListed)
        #expect(KitStatus.of(version: "1", channel: "", listing: try listing(version: "2", format: "2.0.0")) == .needsNewerApp("2"))
    }

    @Test func aReleaseReplacesATestBuildOfTheSameVersion() throws {
        let context = TestStore.freshContainer().mainContext
        let store = KitFileStore(folder: temp())
        try KitInstaller.install(try KitInstaller.decode(try kitData(channel: "test")), store: store, context: context)
        let release = try KitInstaller.decode(try kitData(channel: "release"))
        #expect(KitInstaller.standing(release, context: context) == .update(from: "2026.12.1 (test build)"))
        try KitInstaller.install(release, store: store, context: context)
        #expect(Kit.find("ja-JP", context: context)?.channel == "release")
        #expect(KitInstaller.standing(release, context: context) == .same)
    }

    // MARK: - The list

    @Test func theListSkipsWhatItCannotReadAndUnsafeIDs() throws {
        let good = entry(Data("x".utf8))
        let kits = try KitDirectory.decode(try index([["id": "broken"], good, entry(Data(), id: "../evil"), "nonsense"]))
        #expect(kits.map(\.id) == ["ja-JP"])
        #expect(kits[0].languageLine == "Japanese (日本語)")
        #expect(kits[0].review?.labels == .init(total: 1125, approved: 3, machine: 1100))
        #expect(kits[0].fileURL.absoluteString == "https://kits.blasterai.app/blaster-kits/ja-JP.blasterkit")
        #expect(kits[0].pageURL.absoluteString == "https://kits.blasterai.app/blaster-kits/#ja-JP")
        #expect(throws: KitDirectoryError.unreadable) { try KitDirectory.decode(Data("<html>".utf8)) }
    }

    @Test func aFailedLookNeverCallsAKitUpToDate() async throws {
        let cache = temp()
        let data = try kitData()
        DirectoryStub.files = ["index.json": try index([entry(data)])]
        let kit = Kit(kitID: "ja-JP", kind: .language, version: "2026.12.1", name: "J")
        let old = Kit(kitID: "ja-JP", kind: .language, version: "2026.11.1", name: "J")

        let first = KitDirectory(session: DirectoryStub.session, cacheURL: cache)
        #expect(first.status(of: kit) == nil, "nothing known before the first look")
        await first.load()
        #expect(first.isCurrent && first.status(of: kit) == .upToDate)

        DirectoryStub.files = [:]
        let offline = KitDirectory(session: DirectoryStub.session, cacheURL: cache)
        await offline.load()
        #expect(offline.failure != nil && offline.kits.count == 1, "the older list still shows")
        #expect(offline.status(of: kit) == nil)
        #expect(offline.status(of: old) == .updateAvailable("2026.12.1"), "an update it already knew of is still one")
    }

    @Test func aDownloadIsCheckedAgainstTheList() async throws {
        let data = try kitData()
        DirectoryStub.files = ["index.json": try index([entry(data)]), "ja-JP.blasterkit": data]
        let directory = KitDirectory(session: DirectoryStub.session, cacheURL: temp())
        await directory.load()
        let kit = try #require(directory.listing("ja-JP"))
        let file = try await directory.download(kit)
        #expect(try Data(contentsOf: file) == data && file.pathExtension == "blasterkit")
        KitDirectory.discard(file)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        DirectoryStub.files["ja-JP.blasterkit"] = data + Data([0])
        await #expect(throws: KitDirectoryError.changed) { try await directory.download(kit) }
        DirectoryStub.files["ja-JP.blasterkit"] = nil
        await #expect(throws: KitDirectoryError.unreachable) { try await directory.download(kit) }
        #expect(directory.downloads.isEmpty)
    }

    // MARK: - Links

    @Test func onlyAPlainKitLinkIsAccepted() throws {
        let id = { (s: String) in KitLink.kitID(in: URL(string: s)!) }
        #expect(id("blasterai://kits/ny-MW") == "ny-MW")
        #expect(id("BlasterAI://kits/ny-MW/") == "ny-MW")
        for bad in ["blasterai://kits", "blasterai://kits/", "blasterai://kits/a/b", "blasterai://boards/ny-MW", "https://kits/ny-MW",
                    "blasterai://kits/ny-MW?from=http://evil", "blasterai://kits/ny-MW#x", "blasterai://kits/..%2Fevil",
                    "blasterai://kits/x.blasterkit", "blasterai://kits/日本"] {
            guard let url = URL(string: bad) else { continue }
            #expect(KitLink.kitID(in: url) == nil, "\(bad)")
            #expect(!BlasterFileFormat.canOpen(url), "\(bad)")
        }
        let link = URL(string: "blasterai://kits/ny-MW")!
        #expect(BlasterFileFormat.canOpen(link) && ImportRouteSheet.route(for: link) == .kitLink("ny-MW"))
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        #expect(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] } == [KitLink.scheme])
    }

    // MARK: - Identity and the kept file

    @Test func aKitKeepsItsIdentityAndItsFileUnchanged() throws {
        let context = TestStore.freshContainer().mainContext
        let store = KitFileStore(folder: temp())
        let data = try kitData(channel: "release")
        for _ in 0..<2 {   // install, then reinstall from the shared copy
            let bytes = store.data(kitID: "ja-JP", version: "2026.12.1", channel: "release") ?? data
            let kit = try KitInstaller.install(try KitInstaller.decode(bytes), data: bytes, store: store, context: context).kit
            #expect(kit.released == "2026-12-30" && kit.channel == "release" && kit.authorName == "Team")
            #expect(kit.goal == "Talkers." && kit.notice == "Credit.")
            #expect(store.data(kitID: "ja-JP", version: "2026.12.1", channel: "release") == data, "byte for byte")
        }
        #expect(!store.has(kitID: "ja-JP", version: "2026.12.2", channel: "release"), "never another version's file")
        let newer = try kitData(version: "2026.12.2", channel: "release")
        try KitInstaller.install(try KitInstaller.decode(newer), data: newer, store: store, context: context)
        #expect(!store.has(kitID: "ja-JP", version: "2026.12.1", channel: "release"), "an update replaces it")
        try KitInstaller.uninstall("ja-JP", store: store, context: context)
        #expect(!store.has(kitID: "ja-JP", version: "2026.12.2", channel: "release"))
    }

    @Test func aHostileKitIDCannotLeaveTheFolder() throws {
        let store = KitFileStore(folder: temp())
        try store.save(Data("x".utf8), kitID: "../../evil", version: "../1", channel: "")
        #expect(store.has(kitID: "../../evil", version: "../1", channel: ""))
        let names = try FileManager.default.contentsOfDirectory(atPath: store.folder.path)
        #expect(names.count == 1 && !names[0].contains("/") && !names[0].contains("."))
    }

    // MARK: - The switch

    @Test func switchedOffKitsAreGoneButTheirBoardsStillWork() async throws {
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: AppSettingsKey.kitsEnabled)
        defer { defaults.set(before, forKey: AppSettingsKey.kitsEnabled) }
        defaults.removeObject(forKey: AppSettingsKey.kitsEnabled)
        #expect(KitsFeature.isOn, "on unless someone turned it off")

        let context = TestStore.freshContainer().mainContext
        try KitInstaller.install(try KitInstaller.decode(try kitData()), store: KitFileStore(folder: temp()), context: context)
        let onKit = BlasterScene(name: "On the kit"), plain = BlasterScene(name: "Plain")
        for scene in [onKit, plain] { scene.languageRaw = "ja-JP"; context.insert(scene) }
        onKit.kitIDs = ["ja-JP"]

        defaults.set(false, forKey: AppSettingsKey.kitsEnabled)
        #expect(!KitsFeature.isOn)
        KitInstaller.adoptLanguageKit(for: plain, context: context)
        #expect(plain.kitIDs.isEmpty)
        #expect(KitLabels.load(context: context).label(for: "eat", kitIDs: onKit.kitIDs, language: "ja-JP")?.label == "たべる")

        DirectoryStub.asked = []
        DirectoryStub.files = ["index.json": try index([entry(Data())])]
        let directory = KitDirectory(session: DirectoryStub.session, cacheURL: temp())
        await directory.load()
        #expect(DirectoryStub.asked.isEmpty && directory.kits.isEmpty, "nothing is asked for")
        let kit = try listing(version: "1")
        await #expect(throws: CancellationError.self) { try await directory.download(kit) }
        #expect(DirectoryStub.asked.isEmpty)

        defaults.set(true, forKey: AppSettingsKey.kitsEnabled)
        KitInstaller.adoptLanguageKit(for: plain, context: context)
        #expect(plain.kitIDs == ["ja-JP"])
    }
}
}
