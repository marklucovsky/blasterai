import Foundation

/// What a set of boards uses: the words on them, the looks each word is drawn
/// in, and the clip languages each word is spoken in.
///
/// One walk over every page, the board's own row and every page cover, at
/// every reveal level — a word hidden until a later level is still the
/// board's. Spacers name no word and are skipped. `SceneExporter` collects
/// the looks it ships from the same walk, and `Footprint` asks it what the
/// boards left behind still need. docs/design-on-device-artifacts.md.
struct BoardUsage {
    /// Every tile key the boards place (cells and page covers).
    var keys: Set<String> = []
    /// Per tile key, the looks it is drawn in: its cell's, else its page's,
    /// else its board's (`BoardLanguage.effectiveLook`).
    var looksByKey: [String: Set<String>] = [:]
    /// Per tile key, the clip languages it is spoken in
    /// (`BoardLanguage.clipLanguage` of each board that places it).
    var languagesByKey: [String: Set<String>] = [:]
    /// Per tile key, the (clip language, board voice) pairs it is spoken in:
    /// the clips that would actually play for it (`TileAudioVariant.clip`).
    var voicesByKey: [String: Set<SpokenVoice>] = [:]

    struct SpokenVoice: Hashable {
        let language: String
        let voice: String
    }

    init() {}

    init(scenes: [BlasterScene]) {
        for scene in scenes { add(scene) }
    }

    mutating func add(_ scene: BlasterScene) {
        let boardLook = BoardLanguage.look(scene.languageRaw)
        let language = BoardLanguage.clipLanguage(scene.languageRaw)
        let voice = scene.voiceKey
        for page in Self.allPages(of: scene) {
            let pageLook = page.artLook ?? boardLook
            for entry in page.tiles where !entry.isSpacer {
                note(entry.key, look: BoardLanguage.effectiveLook(cell: entry.artLook, page: page.artLook,
                                                                   board: boardLook),
                     language: language, voice: voice)
            }
            if !page.cover.isEmpty { note(page.cover, look: pageLook, language: language, voice: voice) }
        }
    }

    private mutating func note(_ key: String, look: String, language: String, voice: String) {
        keys.insert(key)
        looksByKey[key, default: []].insert(look)
        languagesByKey[key, default: []].insert(language)
        voicesByKey[key, default: []].insert(SpokenVoice(language: language, voice: voice))
    }

    /// The board's shared pages plus its own row 1, which travels and is used
    /// like any page.
    static func allPages(of scene: BlasterScene) -> [PageSpec] {
        scene.pages + (scene.ownRow.map { [$0] } ?? [])
    }
}
