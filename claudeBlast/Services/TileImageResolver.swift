// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileImageResolver.swift
//  claudeBlast
//
//  Centralized tile image resolution with support for multiple image sets.
//  Injected as an environment object; all tile image rendering flows through here.

import SwiftUI
import UIKit
import SwiftData
import Observation
// MARK: - Image Set Identifier
//
// `ImageSetID` and the set catalog now live in `ImageSetCatalog.swift`.
//
// It was an enum here, which worked while sets were a fixed list baked into the
// build. It stopped working the moment sets became *content*: a downloadable or
// caregiver-authored set cannot be an enum case, skin-tone variants multiply
// cases combinatorially, and `ImageSetID(rawValue:) ?? .playful3D` answered an
// unknown id by silently rendering a different set's art. Identity, metadata,
// and mutability now follow the same model scenes use — see
// `docs/scene-identity.md`.

// MARK: - Tile Image Resolver



@Observable
@MainActor
final class TileImageResolver {

    /// The currently active image set. Changing this causes all tiles to re-render.
    /// See `ImageSetID.defaultSet` for why this starts on Classic.
    var activeSet: ImageSetID = ImageSetID.defaultSet

    /// The active board's picture look (`BoardLanguage.look` of its locale:
    /// `ny-MW` → `MW`); `""` is universal. A stored picture drawn for this
    /// look comes before everything but a photo and a glyph — before bundled
    /// art, and in the backfill set too, so one Classic drawing serves every
    /// Classic tone. Only universal pictures (`lookRaw == ""`) are seen
    /// otherwise, so a US board never shows a Malawian dress. Set by
    /// ContentView. docs/design-language-art.md.
    private(set) var look: String = ""

    /// Switch the look; drops the variant caches, which hold answers for the
    /// old one.
    ///
    /// This is the board's look, the default for every call that names none.
    /// A cell that pins its own (`TileEntry.artLook`, a page's, a mounted
    /// topic's) passes it as `look:`; the caches are keyed by look, so the
    /// two never mix.
    func setLook(_ new: String) {
        guard new != look else { return }
        look = new
        revision &+= 1
    }

    /// The look a call asks for: its own, else the board's.
    private func wanted(_ look: String?) -> String { look ?? self.look }

    /// Every look a lookup has been made for, so `invalidateVariants` can drop
    /// all of a word's cached layers rather than the board's alone.
    @ObservationIgnored private var seenLooks: Set<String> = [""]

    /// Bumped whenever a per-key photo override is added or removed so SwiftUI
    /// views that read it (TileImageView) re-render. NSCache reads/writes are
    /// not observable on their own, so this is the explicit invalidation signal.
    private(set) var revision = 0

    // Every cache below is filled lazily from inside view bodies (a tile face
    // asks for its image while it renders), so none may be observed: a tracked
    // write during an update aborts — "AttributeGraph precondition failure:
    // setting value during update", tapping Settings on iPhone (2026-10-29).
    // `revision` is the one thing views watch.

    /// In-memory cache for non-asset-catalog images (keyed by "setID:tileKey").
    @ObservationIgnored private var cache = NSCache<NSString, UIImage>()

    /// SwiftData context used to fetch per-tile photo overrides
    /// (`TileModel.userImageData`). Wired via `configure` at launch, mirroring
    /// `ChildProfileResolver`. Nil before configuration → overrides are skipped.
    @ObservationIgnored private var context: ModelContext?

    /// Decoded photo overrides, keyed "override:<tileKey>".
    @ObservationIgnored private var overrideCache = NSCache<NSString, UIImage>()

    /// Keys known to have NO photo override. Without this negative cache every
    /// render of every photo-less tile (the vast majority) would issue a fetch.
    @ObservationIgnored private var overrideMisses = Set<String>()

    /// Decoded custom per-style art (TileArtVariant), keyed "variant:<set>:<key>"
    /// (and "variant:any:<look>|<key>" for the cross-style fallback), plus a negative
    /// cache of "<look>/<set>:<key>" / "any:<look>|<key>" with no variant — so bundled tiles
    /// never fetch.
    @ObservationIgnored private var variantCache = NSCache<NSString, UIImage>()
    @ObservationIgnored private var variantMisses = Set<String>()

    /// Word key → the key its ART lives under (`TileModel.bundleImage`).
    ///
    /// Only holds entries that actually differ, so the common case costs one
    /// dictionary miss. `aliasesLoaded` distinguishes "no aliases" from "not
    /// looked yet", which a bare empty dictionary cannot.
    @ObservationIgnored private var aliasMap: [String: String] = [:]
    @ObservationIgnored private var aliasesLoaded = false

    init() {
        cache.countLimit = 600 // ~500 tiles + headroom
        overrideCache.countLimit = 600
        variantCache.countLimit = 600
    }

    /// Wire the SwiftData context so photo overrides can be resolved. Safe to
    /// call multiple times; clears any cached override state so a fresh store
    /// is re-read.
    func configure(modelContext: ModelContext) {
        self.context = modelContext
        overrideCache.removeAllObjects()
        overrideMisses.removeAll()
        variantCache.removeAllObjects()
        variantMisses.removeAll()
        aliasMap.removeAll()
        aliasesLoaded = false
    }

    /// Where a tile's art actually lives.
    ///
    /// ## Why this belongs to the resolver
    ///
    /// `TileModel.bundleImage` is usually the tile's own key and sometimes
    /// another word's: a page link for a bundled pack points at
    /// `packcover_<slug>`, and `him` borrows `he`'s picture. Following that was
    /// left to each call site, and `TileImageView` takes a bare key — so being
    /// correct meant every caller remembering to pass `bundleImage` instead.
    /// Sixteen did; the coverage grid and the activity log's tile strip did not,
    /// and both drew letter placeholders for words whose art exists.
    ///
    /// The failure is silent by construction — a placeholder reads as "art not
    /// generated yet", never as "alias dropped" — so it survives review. Making
    /// resolution the resolver's job means a bare key is correct by default and
    /// there is one place to be wrong.
    ///
    /// Idempotent, which is what lets the existing `bundleImage`-passing callers
    /// stay as they are: an alias is one level deep and terminates on a key that
    /// aliases itself, so resolving twice is resolving once. A key with no tile
    /// at all — `packcover_space` — simply misses and comes back unchanged.
    func artKey(for key: String) -> String {
        loadAliasesIfNeeded()
        return aliasMap[key] ?? key
    }

    /// One fetch for the whole table rather than one per tile.
    ///
    /// A board render asks for every visible key at once; per-key fetches would
    /// turn one query into sixty. The table is ~500 short strings and only holds
    /// the entries that differ, so in practice it is a handful.
    private func loadAliasesIfNeeded() {
        guard !aliasesLoaded, let context else { return }
        aliasesLoaded = true
        guard let tiles = try? context.fetch(FetchDescriptor<TileModel>()) else { return }
        for tile in tiles where !tile.bundleImage.isEmpty && tile.bundleImage != tile.key {
            aliasMap[tile.key] = tile.bundleImage
        }
    }

    /// Drop the alias table — call when a tile's `bundleImage` changes or new
    /// tiles arrive by import or sync.
    func invalidateAliases() {
        aliasMap.removeAll()
        aliasesLoaded = false
    }

    /// Resolve a UIImage for the given tile key, applying the full fallback
    /// chain. A caregiver-supplied photo override (`TileModel.userImageData`)
    /// wins over every image set, so it is consulted first.
    ///
    /// Fallback order:
    ///   1. caregiver photo override
    ///   2. the active set's real art
    ///   3. **Playful-3D backfill** — the master set is the most complete and
    ///      backs up any sparser active set (High Contrast, a future or
    ///      downloaded set). Skipped when the backfill set is already active.
    ///   4. the active set's own missing-art placeholder (currently only High
    ///      Contrast ships one). With full backfill coverage this is rarely
    ///      reached; kept defensively.
    ///   5. nil → TileImageView renders its letter-on-color placeholder.
    func image(for key: String, look: String? = nil) -> UIImage? {
        resolved(key, in: activeSet, look: look)
    }

    /// Whether the picture `image(for:)` returns has its ground cut away, so a
    /// cut-out tile can draw it straight on the tint (`TileLayout.cutOut`).
    ///
    /// Asked of the picture, not the set: in Classic a caregiver's photo, a
    /// variant made before art was cut, and a tile the review left uncut are
    /// all opaque, and each falls back to the white card rather than sitting
    /// on the tint as a white square.
    ///
    /// Cached per set and key, and dropped whenever `revision` moves — every
    /// change of art bumps it. Not observed: the views already re-render on
    /// `revision`, and an observed cache filled from inside `body` would
    /// re-render them again.
    func drawsCutOut(_ key: String, look: String? = nil) -> Bool {
        if cutOutRevision != revision {
            cutOutCache.removeAll()
            cutOutRevision = revision
        }
        let cacheKey = "\(activeSet.rawValue):\(wanted(look)):\(key)"
        if let known = cutOutCache[cacheKey] { return known }
        // Never decode to answer this. Bundled art still on its way is cut
        // exactly when its set cuts art — a cut set ships no opaque tile
        // (`tools/board_spec/cutout.json`) — and the answer is not kept, so
        // the next render after the picture lands asks the picture itself.
        let picture: UIImage?
        switch peekImage(for: key, look: look) {
        case .loading: return activeSet.cutsArt
        case .ready(let image): picture = image
        case .none: picture = nil
        }
        let cut = picture?.cgImage.map(TileCutout.hasTransparency) ?? false
        cutOutCache[cacheKey] = cut
        return cut
    }

    @ObservationIgnored private var cutOutCache: [String: Bool] = [:]
    @ObservationIgnored private var cutOutRevision = 0

    // MARK: - Drawing without waiting

    /// What a tile can draw this instant.
    enum Peek {
        /// The picture, ready to draw.
        case ready(UIImage)
        /// Bundled art that exists but is not decoded yet; `loadImage` brings it.
        case loading(String)
        /// No picture anywhere in the ladder: draw the letter placeholder.
        case none
    }

    /// `image(for:)` without decoding bundled art on the main thread.
    ///
    /// The same ladder as `resolved(_:in:)` against the active set. Every step
    /// answers as before except bundled art that is not in `cache` yet: that
    /// stops the ladder at `.loading` — never falling on to the backfill or the
    /// placeholder, which would flash the wrong picture — and the view asks
    /// `loadImage` for it.
    ///
    /// Opening the page editor decoded every tile's 512 px HEIC here, serially,
    /// on the main thread: ~400 ms of frozen screen on an iPhone 16 Pro (2026-11).
    /// Photos and variants stay synchronous — they are few, and they come from
    /// the main context.
    func peekImage(for key: String, look: String? = nil) -> Peek {
        let look = wanted(look)
        if let photo = userPhoto(for: key) { return .ready(photo) }
        let art = artKey(for: key)
        if let glyph = GlyphTile.image(for: art, in: activeSet) { return .ready(glyph) }
        var sets = [activeSet]
        if activeSet != ImageSetID.universalBackfill { sets.append(ImageSetID.universalBackfill) }
        if let local = lookImage(for: art, in: sets, look: look) { return .ready(local) }
        for set in sets {
            let name = Self.resourceName(art, set)
            if let cached = cache.object(forKey: NSString(string: name)) { return .ready(cached) }
            if bundleURL(for: name) != nil { return .loading(name) }
            if let variant = variantImage(for: art, in: set) { return .ready(variant) }
        }
        if let variant = anyVariantImage(for: art, look: look) { return .ready(variant) }
        if let placeholder = placeholderImage(for: activeSet) { return .ready(placeholder) }
        return .none
    }

    /// The picture `peekImage` is waiting on, decoded off the main thread.
    /// Nil when there is no picture at all.
    func loadImage(for key: String, look: String? = nil) async -> UIImage? {
        switch peekImage(for: key, look: look) {
        case .ready(let image): return image
        case .none: return nil
        case .loading(let name): return await decode(name, lane: .visible)
        }
    }

    /// Decode the bundled art of `keys` while nothing visible is waiting, so a
    /// page reached by a link is drawn before the child gets there.
    ///
    /// Bundled art only, found without a fetch: a photo or variant would win
    /// over it, but asking costs a SwiftData fetch per word on the main thread,
    /// which is what prefetching is meant to save. Decoding art a photo then
    /// covers costs one background decode.
    func prefetch(_ keys: some Sequence<String>) {
        for key in keys {
            let art = artKey(for: key)
            if GlyphTile.isGlyphKey(art) { continue }
            var name = Self.resourceName(art, activeSet)
            if bundleURL(for: name) == nil {
                name = Self.resourceName(art, ImageSetID.universalBackfill)
                if bundleURL(for: name) == nil { continue }
            }
            if cache.object(forKey: NSString(string: name)) == nil { enqueue(name, lane: .prefetch) }
        }
    }

    // MARK: - The decoder

    /// **Exactly one decode in flight, off the main thread.**
    ///
    /// The one-at-a-time rule is what keeps HEIC from deadlocking (see
    /// `decodedImage`); the main thread was only ever the way it was enforced.
    /// Here a single worker queue enforces it instead, and the bookkeeping —
    /// the two lanes, who is waiting — stays on the main actor, so none of it
    /// needs a lock.
    ///
    /// Two lanes: what is on screen, and what is prefetched for later. The
    /// prefetch lane runs only when nothing visible is waiting, and a visible
    /// request for a prefetched picture moves it up.
    enum Lane { case visible, prefetch }

    @ObservationIgnored private var visibleQueue: [String] = []
    @ObservationIgnored private var prefetchQueue: [String] = []
    @ObservationIgnored private var decoding: String?
    @ObservationIgnored private var waiters: [String: [CheckedContinuation<UIImage?, Never>]] = [:]
    @ObservationIgnored private let decodeQueue = DispatchQueue(label: "tile-art-decode", qos: .userInitiated)
    /// Decodes finished, and the most ever running at once. Tests read these.
    @ObservationIgnored private(set) var decodeCount = 0
    @ObservationIgnored private(set) var peakDecodesInFlight = 0
    @ObservationIgnored private var decodesInFlight = 0

    private func decode(_ name: String, lane: Lane) async -> UIImage? {
        if let cached = cache.object(forKey: NSString(string: name)) { return cached }
        return await withCheckedContinuation { continuation in
            waiters[name, default: []].append(continuation)
            enqueue(name, lane: lane)
        }
    }

    private func enqueue(_ name: String, lane: Lane) {
        guard decoding != name, !visibleQueue.contains(name) else { return }
        switch lane {
        case .visible:
            prefetchQueue.removeAll { $0 == name }
            visibleQueue.append(name)
        case .prefetch:
            guard !prefetchQueue.contains(name) else { return }
            prefetchQueue.append(name)
        }
        pump()
    }

    private func pump() {
        while decoding == nil {
            let next: String
            if !visibleQueue.isEmpty { next = visibleQueue.removeFirst() }
            else if !prefetchQueue.isEmpty { next = prefetchQueue.removeFirst() }
            else { return }
            // Already decoded since it was asked for (a synchronous caller, or
            // a twin request): hand it over without decoding again.
            if let cached = cache.object(forKey: NSString(string: next)) {
                finish(next, cached)
                continue
            }
            guard let url = bundleURL(for: next) else { finish(next, nil); continue }
            decoding = next
            decodesInFlight += 1
            peakDecodesInFlight = max(peakDecodesInFlight, decodesInFlight)
            decodeQueue.async {
                let image = PerfSignposts.interval("tileDecode") {
                    (try? Data(contentsOf: url)).flatMap(Self.decodedImage(from:))
                }
                Task { @MainActor in self.decoded(next, image) }
            }
        }
    }

    private func decoded(_ name: String, _ image: UIImage?) {
        decodesInFlight -= 1
        decodeCount += 1
        decoding = nil
        if let image { cache.setObject(image, forKey: NSString(string: name)) }
        finish(name, image)
        pump()
    }

    private func finish(_ name: String, _ image: UIImage?) {
        for waiter in waiters.removeValue(forKey: name) ?? [] { waiter.resume(returning: image) }
    }

    /// Where bundled art named `name` lives, if it ships. Remembered, so a
    /// peek on every render does not search the bundle every time.
    private func bundleURL(for name: String) -> URL? {
        if let known = bundleURLs[name] { return known }
        let url = Self.bundledExtensions.lazy
            .compactMap { Bundle.main.url(forResource: name, withExtension: $0) }.first
        bundleURLs[name] = .some(url)
        return url
    }

    @ObservationIgnored private var bundleURLs: [String: URL?] = [:]

    private static func resourceName(_ key: String, _ set: ImageSetID) -> String {
        "\(ImageSetCatalog.bundlePrefix(for: set))_\(key)"
    }

    /// Resolve a tile's real art in a specific image set — no placeholder, no
    /// master-set backfill. Returns nil when that set genuinely lacks the tile.
    ///
    /// **A glyph is never lacking.** Nil here means "this set has no art for
    /// this word", which the review strip draws as an empty slot inviting
    /// generation. For a letter or a number that is a lie: there is no file
    /// because there never needs to be one, and every set can draw it. The
    /// caregiver concealing the ZERO tile — because the class counts from one —
    /// should see the same 0 in the strip that the child sees on the board, not
    /// five placeholders suggesting the tile is unfinished.
    func image(for key: String, in imageSet: ImageSetID, look: String? = nil) -> UIImage? {
        let art = artKey(for: key)
        if let glyph = GlyphTile.image(for: art, in: imageSet) { return glyph }
        if let local = lookImage(for: art, in: Self.ladder(imageSet), look: wanted(look)) { return local }
        return rawImage(for: art, in: imageSet)
    }

    /// The full fallback chain against an explicit set — what `image(for:)` does,
    /// but for a set other than the active one.
    ///
    /// Export and print need this: rendering a board "in High Contrast" while the
    /// child's device sits on Playful-3D must follow the same photo → set →
    /// backfill → any-variant order, or a printed sheet disagrees with the screen
    /// for exactly the tiles where it matters (custom words, photo overrides).
    func resolved(_ key: String, in imageSet: ImageSetID, look: String? = nil) -> UIImage? {
        let look = wanted(look)
        // The photo override is looked up on the tile's OWN key, deliberately.
        // A caregiver photograph belongs to the word they attached it to: a photo
        // on `him` must win for `him` and must not leak onto `he`, which is
        // exactly what aliasing before this line would do.
        if let photo = userPhoto(for: key) { return photo }

        // Everything below is about where the ART lives, so it follows the alias.
        let art = artKey(for: key)

        // A letter or number is drawn, not stored. It sits below the photo
        // override — a caregiver who photographs a fridge magnet A means it —
        // and above everything else, because there is no file to find and no
        // point falling through to a placeholder for a glyph we can always draw.
        if let glyph = GlyphTile.image(for: art, in: imageSet) { return glyph }

        // The board look's own picture, in this set or the backfill.
        if let local = lookImage(for: art, in: Self.ladder(imageSet), look: look) { return local }

        if let img = rawImage(for: art, in: imageSet) { return img }
        if imageSet != ImageSetID.universalBackfill,
           let img = rawImage(for: art, in: ImageSetID.universalBackfill) { return img }
        // A custom word arted in only one style still shows (its variant) in others.
        if let img = anyVariantImage(for: art, look: look) { return img }
        return placeholderImage(for: imageSet)
    }

    /// Does `key` have real art in `imageSet` — **without decoding it**.
    ///
    /// Answers the same question as `image(for:in:) != nil`, which is how the
    /// art-completion scan used to ask it. That scan runs over every tile in a
    /// scene × every variant of a style, from a computed property re-evaluated on
    /// every body render: on the bundled board it decoded ~600 tiles several
    /// times over into 512² bitmaps, which is gigabytes, and the OS killed the
    /// app for it. Counting art should never cost what drawing it costs.
    func hasArt(for key: String, in imageSet: ImageSetID, look: String? = nil) -> Bool {
        let art = artKey(for: key)
        // A glyph always has art, in every set, without a file existing — so it
        // must never be reported as a word needing generation.
        if GlyphTile.isGlyphKey(art) { return true }
        for layer in BoardLanguage.lookChain(wanted(look))
        where variantExists(for: art, in: imageSet, look: layer) { return true }
        if bundledArtExists(for: art, in: imageSet) { return true }
        return variantExists(for: art, in: imageSet)
    }

    /// Does `image(for:)` return a picture for `key` — **without decoding one**.
    ///
    /// The same ladder as `resolved(_:in:)` against the active set — photo,
    /// glyph, set art, backfill, any variant, the set's placeholder — asked as
    /// existence checks. `tilesNeedingArt` used to ask `image(for:) == nil`
    /// from the scene editor's body, which decoded every distinct tile in the
    /// scene on every render. With more tiles than `cache` holds, nothing stayed
    /// cached: ~600 ms per render on an iPad mini, hanging the editor while it
    /// scrolled. Same failure, and same fix, as `hasArt` above.
    func hasResolvedArt(for key: String, look: String? = nil) -> Bool {
        if hasUserPhoto(for: key) { return true }
        let art = artKey(for: key)
        if hasArt(for: art, in: activeSet, look: look) { return true }
        if activeSet != ImageSetID.universalBackfill,
           hasArt(for: art, in: ImageSetID.universalBackfill, look: look) { return true }
        if anyVariantExists(for: art, look: wanted(look)) { return true }
        return placeholderExists(for: activeSet)
    }

    /// `userPhoto(for:)` as a question. Shares its negative cache, so a
    /// photo-less tile — nearly all of them — costs at most one fetch ever.
    private func hasUserPhoto(for key: String) -> Bool {
        guard let context else { return false }
        if overrideMisses.contains(key) { return false }
        if overrideCache.object(forKey: NSString(string: "override:\(key)")) != nil { return true }
        var descriptor = FetchDescriptor<TileModel>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        if let tile = try? context.fetch(descriptor).first, tile.hasUserImage { return true }
        overrideMisses.insert(key)
        return false
    }

    /// `anyVariantImage(for:)` as a question: a row count, no blob faulted in.
    private func anyVariantExists(for key: String, look: String) -> Bool {
        guard let context else { return false }
        if variantMisses.contains(Self.anyPair(key, look)) { return false }
        if variantCache.object(forKey: NSString(string: "variant:\(Self.anyPair(key, look))")) != nil { return true }
        let chain = [""] + BoardLanguage.lookChain(look)
        var descriptor = FetchDescriptor<TileArtVariant>(predicate: #Predicate {
            $0.tileKey == key && chain.contains($0.lookRaw)
        })
        descriptor.fetchLimit = 1
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0
    }

    /// `placeholderImage(for:)` as a question: file presence only.
    private func placeholderExists(for imageSet: ImageSetID) -> Bool {
        let prefix = ImageSetCatalog.bundlePrefix(for: imageSet)
        guard let name = Self.missingPlaceholderName(for: prefix) else { return false }
        return Self.bundledExtensions.contains {
            Bundle.main.url(forResource: name, withExtension: $0) != nil
        }
    }

    /// File presence only — no decode, no cache write.
    private func bundledArtExists(for key: String, in imageSet: ImageSetID) -> Bool {
        let name = "\(ImageSetCatalog.bundlePrefix(for: imageSet))_\(key)"
        return Self.bundledExtensions.contains {
            Bundle.main.url(forResource: name, withExtension: $0) != nil
        }
    }

    /// Row presence only. `fetchLimit = 1` and no property access means the
    /// external-storage blob is never faulted in.
    private func variantExists(for key: String, in imageSet: ImageSetID,
                               look want: String = "") -> Bool {
        guard let context else { return false }
        let raw = imageSet.rawValue
        var descriptor = FetchDescriptor<TileArtVariant>(
            predicate: #Predicate { $0.tileKey == key && $0.imageSetRaw == raw && $0.lookRaw == want }
        )
        descriptor.fetchLimit = 1
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0
    }

    /// Check whether a tile has bundled art. True when the active set OR the
    /// backfill set ships real art for the key — i.e. it's a known bundled tile,
    /// not a custom user-only one. Deliberately bypasses photo overrides and
    /// placeholders: callers (e.g. export's `defaultTileKeys`) use this to decide
    /// whether a tile relies on bundled art, and a caregiver photo must not make
    /// a custom tile look bundled.
    func hasImage(for key: String) -> Bool {
        if bundledImage(for: key, in: activeSet) != nil { return true }
        return bundledImage(for: key, in: ImageSetID.universalBackfill) != nil
    }

    /// Raw art for a key in a set, with no placeholder or backfill. This is the
    /// single switch over set → asset lookup used by the public resolvers.
    private func rawImage(for key: String, in imageSet: ImageSetID) -> UIImage? {
        if let bundled = bundledImage(for: key, in: imageSet) { return bundled }
        return variantImage(for: key, in: imageSet)
    }

    /// Bundled system art only ({prefix}_{key}.png in TileImageSets/). No custom
    /// variants, no placeholder — the single source of "is this a bundled tile".
    ///
    /// Every set now resolves from `TileImageSets/`. The asset catalog holds no
    /// tile art at all since ARASAAC was removed — only the app icon and accent
    /// color.
    private func bundledImage(for key: String, in imageSet: ImageSetID) -> UIImage? {
        // Catalog lookup rather than a switch: an installed set has no case to
        // match, and adding a set should not require editing this function.
        prefixedBundleImage(for: key,
                            prefix: ImageSetCatalog.bundlePrefix(for: imageSet))
    }

    // MARK: - Custom per-style art (TileArtVariant, synced)

    /// Decoded custom art for `key` in `imageSet`, or nil. Positive + negative
    /// caches keep bundled tiles from ever fetching.
    ///
    /// `look` picks the layer: `""` is the universal picture, a look its
    /// own. Never mixed — the layers are separate rows.
    private func variantImage(for key: String, in imageSet: ImageSetID,
                              look want: String = "") -> UIImage? {
        guard let context else { return nil }
        seenLooks.insert(want)
        let pair = "\(want)/\(imageSet.rawValue):\(key)"
        if variantMisses.contains(pair) { return nil }
        let cacheKey = NSString(string: "variant:\(pair)")
        if let cached = variantCache.object(forKey: cacheKey) { return cached }

        let raw = imageSet.rawValue
        var descriptor = FetchDescriptor<TileArtVariant>(
            predicate: #Predicate { $0.tileKey == key && $0.imageSetRaw == raw && $0.lookRaw == want }
        )
        descriptor.fetchLimit = 1
        if let variant = try? context.fetch(descriptor).first,
           let img = Self.decodedImage(from: variant.imageData) {
            variantCache.setObject(img, forKey: cacheKey)
            return img
        }
        variantMisses.insert(pair)
        return nil
    }

    /// Any variant for `key` (preferring the backfill set), for the cross-style
    /// fallback — a word arted in one style still shows in another.
    private func anyVariantImage(for key: String, look: String) -> UIImage? {
        guard let context else { return nil }
        seenLooks.insert(look)
        let missKey = Self.anyPair(key, look)
        if variantMisses.contains(missKey) { return nil }
        let cacheKey = NSString(string: "variant:\(missKey)")
        if let cached = variantCache.object(forKey: cacheKey) { return cached }

        // Universal pictures and the look's own (and its country's, for a
        // smaller look) — never another look's. The most specific come
        // first, then the backfill set.
        let layers = BoardLanguage.lookChain(look)
        let chain = [""] + layers
        let descriptor = FetchDescriptor<TileArtVariant>(predicate: #Predicate {
            $0.tileKey == key && chain.contains($0.lookRaw)
        })
        guard let variants = try? context.fetch(descriptor), !variants.isEmpty else {
            variantMisses.insert(missKey); return nil
        }
        let backfill = ImageSetID.universalBackfill.rawValue
        let chosen = variants.min { rank($0) < rank($1) } ?? variants[0]
        func rank(_ v: TileArtVariant) -> Int {
            (layers.firstIndex(of: v.lookRaw) ?? layers.count) * 2 + (v.imageSetRaw == backfill ? 0 : 1)
        }
        guard let img = Self.decodedImage(from: chosen.imageData) else {
            variantMisses.insert(missKey); return nil
        }
        variantCache.setObject(img, forKey: cacheKey)
        return img
    }

    /// The look's own picture for `key`: each look in its chain (`JP-HKD`,
    /// then `JP`), trying `sets` in order. Nil for universal, which sees
    /// universal pictures only.
    private func lookImage(for key: String, in sets: [ImageSetID], look: String) -> UIImage? {
        for layer in BoardLanguage.lookChain(look) {
            for set in sets {
                if let img = variantImage(for: key, in: set, look: layer) { return img }
            }
        }
        return nil
    }

    /// The cache and miss key for the cross-style fallback of `key` in `look`.
    private static func anyPair(_ key: String, _ look: String) -> String { "any:\(look)|\(key)" }

    /// A set, then the universal backfill if it is a different set.
    private static func ladder(_ set: ImageSetID) -> [ImageSetID] {
        set == ImageSetID.universalBackfill ? [set] : [set, ImageSetID.universalBackfill]
    }

    /// Invalidate cached variants for `key` after art is (re)generated, and bump
    /// `revision` so views re-render.
    func invalidateVariants(for key: String) {
        // Every known set, including installed ones — a variant cached under an
        // installed set's id must invalidate too, or regenerated art keeps
        // showing the old image until relaunch.
        for set in ImageSetCatalog.all.map(\.id) {
            for layer in seenLooks.union(["", look]) {
                let pair = "\(layer)/\(set.rawValue):\(key)"
                variantCache.removeObject(forKey: NSString(string: "variant:\(pair)"))
                variantMisses.remove(pair)
            }
        }
        for layer in seenLooks.union(["", look]) {
            let pair = Self.anyPair(key, layer)
            variantCache.removeObject(forKey: NSString(string: "variant:\(pair)"))
            variantMisses.remove(pair)
        }
        revision &+= 1
    }

    /// Drop every cached answer that CloudKit can change underneath us, and bump
    /// `revision` so views re-render.
    ///
    /// ## The negative caches are the reason this exists
    ///
    /// `variantMisses` and `overrideMisses` record "this key has no art", and
    /// they have to: without them every render of every bundled tile — the vast
    /// majority — issues a SwiftData fetch. But a miss is only true until another
    /// device says otherwise.
    ///
    /// The bug: a phone showing the letter placeholder for a word has cached a
    /// miss for it. Art made for that word on another device syncs down
    /// correctly, and the phone keeps rendering the placeholder until it is
    /// relaunched, because nothing ever retracts the miss. The data was there the
    /// whole time — opening the tile's style strip showed it, since that asks
    /// about sets the grid had never queried and so never poisoned.
    ///
    /// Everything is dropped rather than diffed against the import: the notice
    /// says only that *something* changed, coalescing a burst of records. Bundled
    /// art (`cache`) is deliberately kept — it ships in the binary and no sync can
    /// alter it. What is dropped refills lazily on the next render.
    func invalidateSyncedArt() {
        variantCache.removeAllObjects()
        variantMisses.removeAll()
        overrideCache.removeAllObjects()
        overrideMisses.removeAll()
        // Aliases too: a synced or imported TileModel can arrive with a
        // `bundleImage` pointing elsewhere, and the table is loaded once. Without
        // this the new word renders a placeholder until relaunch — the same
        // stale-negative shape this method exists to cure for variants.
        invalidateAliases()
        revision &+= 1
    }

    /// The active set's shared missing-art placeholder, if it ships one.
    /// Only High Contrast does today (`hc_missing.png`). This is now a defensive
    /// last resort: the Playful-3D backfill (step 3 of `image(for:)`) runs first
    /// and, with full master coverage, supplies art for every known tile — so a
    /// sparse High Contrast tile shows the master art, and this placeholder is
    /// only reached for a key even P3D lacks. Cached on first load.
    private func placeholderImage(for imageSet: ImageSetID) -> UIImage? {
        // Any set may ship a `{prefix}_missing` placeholder; only High Contrast
        // does today. Driven by what is actually in the bundle rather than a
        // hardcoded list, so an installed set can supply one too.
        let prefix = ImageSetCatalog.bundlePrefix(for: imageSet)
        guard let placeholderName = Self.missingPlaceholderName(for: prefix) else { return nil }
        let cacheKey = NSString(string: placeholderName)
        if let cached = cache.object(forKey: cacheKey) { return cached }
        // Same extension order as real art — the placeholder is re-encoded by the
        // same pipeline, so hardcoding .png here would break it silently.
        for ext in Self.bundledExtensions {
            if let url = Bundle.main.url(forResource: placeholderName, withExtension: ext),
               let data = try? Data(contentsOf: url),
               let img = Self.decodedImage(from: data) {
                cache.setObject(img, forKey: cacheKey)
                return img
            }
        }
        return nil
    }

    // MARK: - Photo overrides

    /// Resolve a caregiver-supplied photo override for `key`, or nil. Uses a
    /// positive cache + a negative (`overrideMisses`) cache so photo-less tiles
    /// — almost all of them — cost at most one fetch ever.
    private func userPhoto(for key: String) -> UIImage? {
        guard context != nil else { return nil }
        if overrideMisses.contains(key) { return nil }
        let cacheKey = NSString(string: "override:\(key)")
        if let cached = overrideCache.object(forKey: cacheKey) { return cached }

        var descriptor = FetchDescriptor<TileModel>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        if let tile = try? context?.fetch(descriptor).first,
           tile.hasUserImage,
           let img = Self.decodedImage(from: tile.userImageData) {
            overrideCache.setObject(img, forKey: cacheKey)
            return img
        }
        overrideMisses.insert(key)
        return nil
    }

    /// Invalidate the cached override for `key` after its photo is added or
    /// removed, and bump `revision` so views showing that tile re-render.
    func invalidatePhoto(for key: String) {
        overrideCache.removeObject(forKey: NSString(string: "override:\(key)"))
        overrideMisses.remove(key)
        revision &+= 1
    }

    // MARK: - Decoding

    /// Build a **fully decoded** image from encoded bytes.
    ///
    /// ## Why this exists: a 64-tile board deadlocked the app
    ///
    /// `UIImage(data:)` does not decode — it holds the encoded bytes and defers
    /// the work until something needs pixels, which is SwiftUI's rendering pass.
    /// SwiftUI does that on `com.apple.SwiftUI.prepare-image`, an **unbounded**
    /// concurrent pool: one thread per image it wants, right now.
    ///
    /// With HEIC art that is not survivable. Every decode needs a session from
    /// `CMPhotoCodecSessionPoolCreateDecompressionSession`, and that pool is
    /// small. Launching straight onto a full board asks for 64 at once: measured
    /// on an iPad (A16) simulator, 49 of 64 prepare-image threads sat in
    /// `dispatch_semaphore_wait` inside the session pool, the main thread blocked
    /// behind one of them in `CA::Render::copy_image`, and the app hung on a
    /// white screen with layout already done. Not a slow launch — a deadlock.
    ///
    /// The format is not really the bug; the missing concurrency limit is. We
    /// handed SwiftUI undecoded images and let it choose how many to decode at
    /// once, and it chose all of them. Decoding here, on the main actor, means
    /// **exactly one decode is ever in flight** and the pool cannot be
    /// exhausted. SwiftUI then receives a bitmap and its prepare pass is a copy.
    ///
    /// Serial main-actor decoding was affordable while a screen held a few
    /// dozen cached tiles. It stopped being so for the page editor, which
    /// decoded a whole page at once (~400 ms frozen). Tiles on screen now go
    /// through the decoder above (`peekImage` / `loadImage`), which keeps the
    /// one-in-flight rule on a background queue — the choke point is what
    /// matters, not which thread it runs on. Synchronous callers (print,
    /// export, the style strip) still decode here, on the main actor, which is
    /// also one at a time.
    ///
    /// PNG art does not deadlock (no codec session pool), but it goes through
    /// the same path deliberately: the concurrency decision should be ours for
    /// every format, not only the one where losing it is fatal.
    nonisolated private static func decodedImage(from data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        // Nil means "could not prepare" (unsupported/corrupt); the undecoded
        // image is still better than no tile at all.
        return image.preparingForDisplay() ?? image
    }

    // MARK: - Private

    /// Extensions tried, in order, for bundled tile art.
    ///
    /// **HEIC is what ships** — 512×512 at quality 65, which took the three sets
    /// from 273 MB to 22 MB with no visible loss on screen or in a 2-inch print
    /// proof (reviewed 2026-08-15). PNG stays in the list because a set built
    /// before the re-encode, or one an open-source user generates themselves,
    /// should still resolve rather than silently render a placeholder.
    private static let bundledExtensions = ["heic", "png"]

    /// Load a prefixed image's real art from the bundle root
    /// ({prefix}_{key}.heic). Non-asset-catalog images land at the bundle root
    /// with the synchronized group build system. Uses NSCache to avoid repeated
    /// disk reads. Returns nil on a miss — the backfill and placeholder fallback
    /// are handled by `image(for:)` / `placeholderImage(for:)`, not here.
    private func prefixedBundleImage(for key: String, prefix: String) -> UIImage? {
        let resourceName = "\(prefix)_\(key)"
        let cacheKey = NSString(string: resourceName)

        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        guard let url = bundleURL(for: resourceName),
              let data = try? Data(contentsOf: url),
              let img = Self.decodedImage(from: data) else { return nil }
        cache.setObject(img, forKey: cacheKey)
        return img
    }

    /// Per-prefix missing-image placeholder name (without `.png`).
    /// Currently only the high-contrast set has a shared placeholder; the
    /// other sets fall through to TileImageView's letter-on-color rendering.
    private static func missingPlaceholderName(for prefix: String) -> String? {
        // By convention any set may ship `{prefix}_missing`; the lookup below
        // returns nil when it doesn't, so this needs no per-set list.
        switch prefix {
        case "": return nil
        default: return "\(prefix)_missing"
        }
    }
}
