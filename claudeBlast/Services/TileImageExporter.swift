// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileImageExporter.swift
//  claudeBlast
//
//  Export tile art as ordinary image files, for a caregiver who wants the
//  pictures themselves.
//

import Foundation
import UIKit

/// Zip a directory using the system's own archiver.
///
/// `NSFileCoordinator` with `.forUploading` is the only zip writer in the SDK,
/// and it exists because AirDrop and the share sheet need one. Reaching for a
/// third-party library here would add a dependency to produce a file format the
/// OS already produces — and this same writer is what OBZ export will need,
/// since an `.obz` is a zip with a manifest.
nonisolated private extension Data {
    /// Little-endian, which is what every field in a zip container is.
    mutating func append(uint16 value: UInt16) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
    }
    mutating func append(uint32 value: UInt32) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
                            UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }
}

nonisolated enum ZipWriter {

    enum ZipError: LocalizedError {
        case coordinationFailed(String)

        var errorDescription: String? {
            switch self {
            case .coordinationFailed(let detail): return "Could not create archive: \(detail)"
            }
        }
    }

    /// Build an archive whose entries are **exactly** the given paths.
    ///
    /// `NSFileCoordinator` archives a *folder*, so every entry comes out nested
    /// under it — fine for a folder of pictures a person will open, fatal for an
    /// `.obz`, where a reader looks for `manifest.json` at the root and finds
    /// nothing. There is no API to archive a folder's contents flat, so this
    /// writes the container directly.
    ///
    /// Stored, not deflated: the payload is PNG and JSON, and the PNGs — which
    /// are almost all of the bytes — are already compressed. Deflate would spend
    /// time to save almost nothing.
    static func zip(entries: [(path: String, data: Data)], named filename: String) throws -> URL {
        let archive = archive(entries)
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("zip-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try archive.write(to: destination)
        return destination
    }

    /// The archive's bytes: `entries` at exactly their paths, stored.
    static func archive(_ entries: [(path: String, data: Data)]) -> Data {
        var archive = Data()
        var directory = Data()
        var offset = 0

        for entry in entries {
            let name = Array(entry.path.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)

            var local = Data()
            local.append(uint32: 0x0403_4b50)          // local file header
            local.append(uint16: 20)                   // version needed
            local.append(uint16: 0)                    // flags
            local.append(uint16: 0)                    // stored
            local.append(uint16: 0)                    // mod time
            local.append(uint16: 0)                    // mod date
            local.append(uint32: crc)
            local.append(uint32: size)                 // compressed
            local.append(uint32: size)                 // uncompressed
            local.append(uint16: UInt16(name.count))
            local.append(uint16: 0)                    // extra length
            local.append(contentsOf: name)
            local.append(entry.data)

            var central = Data()
            central.append(uint32: 0x0201_4b50)        // central directory header
            central.append(uint16: 20)                 // version made by
            central.append(uint16: 20)                 // version needed
            central.append(uint16: 0)
            central.append(uint16: 0)                  // stored
            central.append(uint16: 0)
            central.append(uint16: 0)
            central.append(uint32: crc)
            central.append(uint32: size)
            central.append(uint32: size)
            central.append(uint16: UInt16(name.count))
            central.append(uint16: 0)                  // extra
            central.append(uint16: 0)                  // comment
            central.append(uint16: 0)                  // disk number
            central.append(uint16: 0)                  // internal attrs
            central.append(uint32: 0)                  // external attrs
            central.append(uint32: UInt32(offset))
            central.append(contentsOf: name)

            offset += local.count
            archive.append(local)
            directory.append(central)
        }

        let directoryOffset = archive.count
        archive.append(directory)
        archive.append(uint32: 0x0605_4b50)            // end of central directory
        archive.append(uint16: 0)
        archive.append(uint16: 0)
        archive.append(uint16: UInt16(entries.count))
        archive.append(uint16: UInt16(entries.count))
        archive.append(uint32: UInt32(directory.count))
        archive.append(uint32: UInt32(directoryOffset))
        archive.append(uint16: 0)                      // comment length
        return archive
    }

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) == 1 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    /// Archive `directory` and return a URL to the resulting `.zip`.
    ///
    /// The coordinator hands its archive to the block and deletes it on return,
    /// so the bytes are copied somewhere durable before that happens — a URL
    /// captured out of the block points at nothing by the time the share sheet
    /// reads it.
    static func zip(_ directory: URL, named filename: String) throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("zip-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)

        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: directory,
                                       options: [.forUploading],
                                       error: &coordinatorError) { archive in
            do { try FileManager.default.copyItem(at: archive, to: destination) }
            catch { copyError = error }
        }
        if let coordinatorError { throw ZipError.coordinationFailed(coordinatorError.localizedDescription) }
        if let copyError { throw copyError }
        return destination
    }
}

/// Which image sets an export renders.
enum ExportSetScope: Hashable {
    /// Just what the child is looking at right now.
    case activeSet
    /// One named style, whatever the board is showing — pictures for a
    /// classroom that uses High Contrast, made from a board set to Classic.
    case set(ImageSetID)
    /// Every installed set, so the caregiver can pick a style later — or print
    /// one board in High Contrast and another in Playful-3D.
    case allSets

    var label: String {
        switch self {
        case .activeSet: return "Current style"
        case .set(let id): return ImageSetCatalog.displayName(for: id)
        case .allSets: return "All styles"
        }
    }

    /// The sets this scope renders, given the one the board is showing.
    func sets(active: ImageSetID) -> [ImageSetID] {
        switch self {
        case .activeSet: return [active]
        case .set(let id): return [id]
        case .allSets: return ExportArtResolver.allInstalledSets
        }
    }
}

@MainActor
enum TileImageExporter {

    /// Render tiles to PNG files and archive them.
    ///
    /// **This is the one export that produces PNG.** Everything Blaster→Blaster
    /// ships the stored bytes untouched, because both ends are Blaster and HEIC
    /// is smaller. Here the artifact *is* the images, headed for a printer, a
    /// laminator, or some other app's import — so it has to be a format anything
    /// can open.
    ///
    /// - Parameters:
    ///   - keys: tile keys, in the order the caller wants them. Duplicates are
    ///     collapsed; a key with no art anywhere is skipped.
    ///   - scope: one style, or every installed style.
    ///   - basename: names the archive and its root folder.
    ///   - progress: called on the main actor as each picture is written, with
    ///     (written, total). Encoding a few thousand PNGs is seconds of work, and
    ///     without this the caregiver watches a frozen screen and concludes the
    ///     app has hung — which is exactly what happened the first time this ran
    ///     over the whole vocabulary in every style.
    static func exportZip(keys: [String],
                          scope: ExportSetScope,
                          resolver: TileImageResolver,
                          basename: String,
                          progress: @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tiles-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(basename, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let sets = scope.sets(active: resolver.activeSet)

        var seen = Set<String>()
        let orderedKeys = keys.filter { seen.insert($0).inserted }

        let total = orderedKeys.count * sets.count
        var written = 0
        progress(0, total)

        for set in sets {
            // One style flattens to the archive root; several need a folder each,
            // or the same key would overwrite itself set after set.
            let directory: URL = sets.count == 1
                ? root
                : root.appendingPathComponent(set.rawValue, isDirectory: true)
            if directory != root {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            for key in orderedKeys {
                try Task.checkCancellation()
                if let png = ExportArtResolver.renderedPNG(key, in: set, resolver: resolver, onWhite: true) {
                    try png.write(to: directory.appendingPathComponent("\(key).png"))
                }
                written += 1
                progress(written, total)
                // Resolution has to happen on the main actor — that is where the
                // resolver and its caches live — so yield between pictures rather
                // than holding the actor for the whole run. Without this the
                // progress the caller is drawing never gets a chance to paint.
                await Task.yield()
            }
        }

        return try ZipWriter.zip(root, named: "\(basename)-tiles.zip")
    }
}
