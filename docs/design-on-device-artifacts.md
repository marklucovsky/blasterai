# L1 — Design review: on-device artifacts, packs and lifetimes

2026-12-10 · Mark Lucovsky · Session 23. Exported from the reviewed Claude Doc on 2026-12-14.

One inventory of everything that lives on a device — who makes it, where it is stored, what owns it, and when it goes — and, in those terms, what a localization pack is. Every lifecycle change after this (deleting a board, uninstalling a pack, Fallback Voice) follows the rules set here. Doc only; the PR also bumps the build to 17.

## Framing

Everything on a device has an owner and a lifetime, and both should be written down before any code removes or replaces things. Session 22 added pieces one at a time — pictures per look, clips per voice, `sourceID`, board language — each with its own local rule. A localization pack would bundle several of them, so its install, update and uninstall need one model underneath, not four. The model proposed here: what a device shows is the overlay of its installed packs.

## Assumptions

- The key is the concept, spelled in English; a language never forks a word (`ny-nsima` only for words unique to the language).
- Pictures belong to a look (`MW`), sounds to a language and voice, labels to a kit's language table (a board may override one, but that is the exception).
- iCloud sync is on for the synced store; a delete there reaches every device of that account.
- The Malawi kickoff (2026-12-11) does not change what a pack must carry. It changes how a pack is built: the tooling must be usable by the people who supply labels, recordings and picture reviews, not only by us with scripts.

## Non-goals

- Code. This PR is the document plus the build 17 bump.
- Pricing, distribution and signing of packs (a later question).
- Android or a web player.

## Goals

1. A device is the overlay of its installed packs, each with its own lifetime: the system pack (sys:universal, today's bundle), language kits that extend it, boards that depend on a kit, and this device's own edits. Composition rules decide which pack wins for a label, picture or clip. A board, page or tile can depend on a named pack. Every content row on a device records which pack brought it, so a pack can be added or taken out cleanly.
2. A language kit is defined in terms of the stores that already exist, precisely enough for L3 to build it.
3. One removal rule serves board delete, pack uninstall and import undo. It leaves nothing orphaned and never removes what a caregiver edited.
4. A removal that reaches other devices happens only when someone chooses it.
5. A pack can be authored by the people who supply its labels, recordings and pictures, without our scripts.
6. L2, A1 and L3 can build on these decisions without reopening them.

## Questions this review answers

1. What kinds of thing live on a device, and where is each stored?
2. For each: who made it, what records that, and what removes it?
3. Where is ownership missing or inconsistent today?
4. What is a localization pack: which of these kinds does it carry, and who owns them once installed?
5. What happens to each kind when a board or pack is installed, updated, deleted, or the app updates?

## At a glance

Four stores, three ways in. The app bundle (read-only) seeds the **synced** store (SwiftData, mirrored to iCloud) at first launch and on each app update. Board files, packs and in-app edits all write to the synced store, so their removal is a synced delete that reaches every device. The **local** store (metrics, device profile) and device settings (UserDefaults, Keychain) never leave the device.

## Inventory

Seventeen kinds of thing live on a device; eleven are content a board or pack could bring, and only pictures and clips record who brought them. Schema: `BlasterSchemaV1` (`SchemaVersions.swift`), two stores (`AppSettings.swift:196-240`): **Synced** mirrors to iCloud, **Local** never leaves the device.

| Kind | Storage | Made by | Owner recorded | Removed by |
| --- | --- | --- | --- | --- |
| Word (`TileModel`) | Synced | Bootstrap and app update (`isSystem`); bundled pack install (`isSystem`, no pack id); received pack, board import, Add Word, AI build (`isSystem=false`) | Only built-in vs not; no source, no pack | Factory reset, import undo, dedup by key; otherwise retired, never deleted |
| Photo override (`TileModel.userImageData`) | Synced, on the word | Camera | Implicitly the caregiver | Clearing it; reset |
| Picture (`TileArtVariant`: word, set, look) | Synced, external storage | Board import, pack import, Generate / Refine / camera | `sourceID`: board id, `pack:<id>`, or `""` for made here | Reset, import undo, dedup. Not on board delete |
| Clip (`TileAudioVariant`: word, language, voice) | Synced | Board import only | `sourceID`, `provenance`, `license` | Reset only. Not on board delete, not on import undo |
| Bundled art (`TileImageSets/*.heic`) | Bundle | App build | The app | App update |
| Installed image set | — | Not built (`ImageSetCatalog.installed` is empty) | — | — |
| Board (`BlasterScene`) | Synced; pages inline as JSON | Bootstrap (BlasterAI 60, Empty), import, AI build, duplicate | `sceneID`, `isDefault`, `isImported`, `sourceURL`, `languageRaw`, `voiceKey` | `removeScene` (syncs everywhere), reset, import undo |
| Template / carried template | Synced (a board) | Import, `installCarried` | `isTemplate`, `templateID`, `isCarriedTemplate` | With the last board that uses it |
| Me / My Topics page | Synced (a board, `me-<profile>`) | `MeScene.ensure`, a board that includes one | Profile id in its `sceneID` | Not when its profile is deleted |
| Cell label, cell and page look | Inside the board's pages | Board editor, `apply_labels.py` | The board | With the board |
| System row (`page_templates.json`) | Bundle, applied live | App build | The app | App update |
| Vocabulary pack, bundled (`packs.json`, `pack_*.json`) | Bundle | App build | The app | App update |
| Vocabulary pack, received (`ReceivedPack`) | Synced | `PackImporter` | `packID` | Reset only; no uninstall |
| Profiles (`ChildProfile` synced, `DeviceProfile` local) | Synced / Local | Onboarding, migration | Profile id | `deleteProfile`, reset |
| Sentence cache, history | Synced | Sentence engine, logging | `childID` | Eviction, Activity deletes, reset; not on profile delete |
| Metrics, API usage | Local | Engine | — | Compactor, reset |
| App strings (`Localizable.xcstrings`) | Bundle | App build | The app | App update. ja all 1,144 keys; es, ny 46 |
| Settings (`UserDefaults`), API key (Keychain) | Device | App, caregiver | — | Reset wipes settings; the key survives |

## Ownership today

Ownership is recorded on pictures and clips, but nothing deletes by it; words, packs and profiles have no owner record that a removal could use.

1. **`sourceID` never drives a delete.** It is read only to decide whether an import may replace a picture or clip (`SceneImporter.swift:218, 442`). Board delete leaves the board's pictures, clips and new words behind.
2. **Words don't know where they came from.** `isSystem` lumps bundled words with bundled-pack words; received-pack words are `isSystem=false` like a caregiver's own. A one-language word (`ny-nsima`) carries its language only in its key.
3. **Received packs can't be uninstalled.** `ReceivedPack` has no remove path; neither do installed image sets (not built).
4. **Import undo skips clips.** It removes pictures and words but not `TileAudioVariant` (`SceneImporter.swift:739-745`).
5. **Dedup misses** clips, received packs, and imported boards sharing a `sceneID`.
6. **Profile delete orphans** its Me page, its cached sentences and its history.
7. **`wipeAllData` is stale:** 6 models against factory reset's 14 (`BootstrapLoader.swift:180-191`).
8. **Pictures and clips key the locale differently.** Pictures use a look (`MW`, `""` = universal); clips use a language (`""` = English). Labels exist only per cell, so every localized board is a full copy of BlasterAI 60 that never receives its updates.
9. **Only the bundle updates.** `updateSystemScene` knows nothing of packs or their versions; `BlasterScene.sourceURL` is never fetched.
10. **Deletes of synced things reach every device.** A single-record delete syncs; factory reset deliberately stays on one device. Board and pack removal must choose on purpose.

## Lifecycle events today

Install paths are complete; removal paths stop at the board itself. Every "—" in the remove rows is a thing left behind.

| Event | Words | Pictures | Clips | Boards |
| --- | --- | --- | --- | --- |
| Board import | New words created | Filled; stamped with the board id | Filled; stamped | Inserted |
| Board update (same id) | New words added | Own pictures replaced; others kept unless the caregiver agrees | Own clips replaced | Replaced or kept per Keep Mine / Keep Both |
| Board delete | — | — | — | Deleted everywhere; topics unlinked; carried template goes with its last user |
| Import undo | Its new words | Its pictures | — | Deleted |
| Received pack import | New words (`isSystem=false`) | Stamped `pack:<id>` | — | — |
| Received pack remove | Not possible | Not possible | — | — |
| App update | New built-ins added; dropped ones retired; labels and classes refreshed | Bundle replaced | — | BlasterAI 60 rewritten in place |
| Profile delete | — | — | — | Me page left behind |
| Factory reset | All, this device only | All, this device only | All, this device only | All, this device only; iCloud refills |

## The device as an overlay of packs (proposal)

A device shows the overlay of its installed packs. The base is `sys:universal`, which is what the app bundle ships today. A language kit such as `ny-MW` extends it and is the complete deal for that locale. Boards depend on a kit and shape it. The device's own edits sit on top.

| Layer | Example | What it holds | Lifetime |
| --- | --- | --- | --- |
| System pack | `sys:universal` | Bundled words and types, BlasterAI 60, the bundled image sets (P3D, Classic, HC) in the universal look, English app strings, the system row | App update; never uninstalled |
| Language kit | `kit:ny-MW` | Everything for the locale (below) | Install, update, uninstall |
| Board | `board:<sceneID>` (Brandi's board) | Pages, cell labels, cell and page looks; depends on one kit or on `sys:universal` | Import, update by the same id, delete |
| Local | `local` (`""` today) | Made or edited on this account: photos, generated art, recordings, renamed labels, Add Word | Never removed by a pack |

**A language kit** (`kit:ny-MW`) contains:

1. `extends: sys:universal`, which also means it depends on it.
2. New words and types unique to the language, in the `ny-*` form (`ny-nsima`).
3. Localizations (labels) for the words its boards use, and ideally for the whole vocabulary those boards build on.
4. App strings or overrides in the language. The app already takes its UI language from the board (Talk Mode) and the Setup locale, not from iOS (`BoardLanguage.swift`, `ContentView.swift:98`). So any language compiled into `Localizable.xcstrings` works today: ja has 1,144 keys; es and ny have 46. A kit's strings can reach the app in two ways:
   - **Through the next release.** Tooling folds the kit's strings into `Localizable.xcstrings`, and the kit declares a minimum app version. This needs no new code.
   - **At run time.** The app loads strings from the kit's folder through a bundle it builds itself, passed to every `Text`, or through one lookup wrapper. This needs a spike first, to see how many of the 31 `String(localized:)` calls and the `Text` call sites it touches.

   Until the kit's strings arrive, Setup shows English, and the board is unaffected. Missing strings are a gap, not a failure.
5. One or more looks for the locale (`MW`), across one or more image sets (P3D, Classic), each covering a subset of the vocabulary.
6. Voices: recorded clips for its words (`ny:mms-1`). Not in the original list; added here because the Malawi demo already carries them.
7. One or more default boards built on that vocabulary.

**Boards depend on a kit.** The Malawi kit's default board is one shape; Brandi's board depends on the same kit and shapes it differently. A board names its kit and takes the kit's language, look and voice by default, but it may set its own language. An English board with the MW look depends on `kit:ny-MW` and reads the kit's pictures, not its labels. There is no en-MW kit. A board whose kit is missing still opens: labels fall back to English, pictures to universal, sound to speech, and Settings offers to install the kit.

**The image set picker stays the user's choice.** Today it is one device setting (`AppSettingsKey.imageSet`, `AdminView.swift:76`), and boards have no say in it. Under kits:

- A board (or its kit) lists its quick selections, the sets the picker shows first: Classic and P3D for the Malawi board. System accessibility sets such as HC are always added to that list. A More control reaches every installed set.
- A set the kit's look doesn't cover still works: words with no `MW` picture show the universal one. HC on the Malawi board means universal HC pictures, and that is right for a user who needs contrast.
- The picker shows coverage for the active board's kit, for example "Malawi look: 174 words" against "universal pictures". The user then knows what they give up.
- A kit or board may *recommend* a set, applied once when it is installed. It never locks the choice, because a board must not take HC away from someone who needs it.

**Resolution on a tap.** The board's kit scopes what it reads, so two installed kits never compete on one board.

| Content | Resolution, first found wins |
| --- | --- |
| Picture | Photo override → board spec (cell look → page look → board look) → the look from the board's kit → the universal look |
| Label | Local rename → the cell's own label → the kit's localization → universal (English) |
| Clip | The voice of the board the word came from → the child's Recorded Voice → universal → speech; a local recording wins its slot (A1) |
| Word | Union of `sys:universal` and every installed kit; one key is one concept |

**Manifests and lifetime.** Each installed kit has a manifest: id, version, `extends`, source, and the rows it provides. Install writes the manifest and its rows, stamped `kit:<id>`. Update (same id, higher version) replaces rows the kit owns and keeps local ones. Uninstall warns with the boards that depend on the kit, then removes its rows that no remaining kit or board provides. Kits are account-wide like boards, so uninstall asks first.

**Today's demo boards** are boards that carry their own labels, pictures and clips, with no kit. Once `kit:ny-MW` exists, the demo becomes its default board and the carried content moves into the kit.

## Rules that follow (proposal)

One manifest per pack, one owner on every row, one removal routine.

1. **Every pack has a manifest; every content row has an owner.** The owner is a pack id or `local`. Pictures and clips already have it as `sourceID`. **Words need it too:** a `sourceID` on `TileModel`, a CloudKit field deployed to Production first. Labels get it in their new table. Manifests generalize `ReceivedPack`; `sys:universal` and boards register too.
2. **An edit here makes the row local.** Any in-app write clears the stamp, as `upsert` does today. No pack removes or replaces a local row.
3. **One removal routine** (`Footprint`), used by board delete, pack uninstall and import undo. A row goes when no remaining pack provides its slot and nothing depends on it:
   - a picture, when no remaining board shows that concept in that look;
   - a clip, when no remaining board uses that voice for the concept, and the voice is not the Fallback Voice;
   - a label, when no remaining board uses that language;
   - a word, when it is on no remaining board, is not built-in, and is not local.
4. **Removing something others depend on warns first.** Uninstalling a kit warns that N boards depend on it and will not work correctly. If the user goes ahead, the kit is deleted and those boards degrade.
5. **Ask before removing what other devices hold.** Board delete shows the count ("177 pictures, 180 sounds, 3 words") and offers to keep them; kit uninstall follows rule 4. Factory reset stays on one device.
6. **Housekeeping the review found**, folded into the same PRs: import undo also removes clips; dedup covers clips and packs; profile delete removes its Me page and cache; `wipeAllData` matches factory reset.

What this does to the PR map:

- **L2** builds rules 1–6: manifests, the word owner field, `Footprint`, board delete with its dialog, and the housekeeping.
- **A1** (Fallback Voice) names a voice from an installed kit or board as the device default.
- **L3** builds the language kit on top (`kit:ny-MW` first): the manifest, the label table, install, update, uninstall, board-to-kit dependency, and an authoring path a non-developer can run (labels spreadsheet in, clips and picture reviews in).
- **L5** (cell looks) lets a cell pick another look from its board's kit.

## Decisions

- **Scope:** a pack is account-wide (installed on every family device) and iCloud-scoped, like the boards that depend on it.
- **Labels:** a label table in the kit establishes the default localization for a word. A board may override one within the board, but that should not need to be the norm.
- **Localized default board:** built as rigorously as BlasterAI 60's English system board — source in the repo, the same tooling and checks, and a version. A kit update rewrites it in place, the way an app update rewrites BlasterAI 60. Not a frozen copy like the demos.
- **App strings:** for now a kit's strings reach the app through the next release (tooling folds them into `Localizable.xcstrings`). Runtime strings wait until a kit truly needs Settings in its language without an app update.
- **App (Setup) language:** works as in any app, with three sources: (1) the iOS system or per-app language; (2) follow the board, which exists today as `uiFollowsBoardLanguage` (`ContentView.swift:42`); (3) new: an in-app setting that forces the UI into one locale regardless of the system.
- **Pack uninstall:** warns that N boards depend on the pack and will not work correctly. If the user goes ahead, the pack is deleted.
- **Built (L3):** language and look kits, `.blasterkit`, install, update and uninstall, and label resolution are in `docs/design-localization-packs.md`.
- **Arrival:** a pack arrives as a file, the same way a board does. Working extension `.blasterkit`, because `.blasterpack` already names vocabulary packs (`PackTransfer`); a kind field inside `.blasterpack` is the alternative.
- **Image sets:** a board lists its quick selections, HC is always added, More reaches every set, and nothing locks the choice.
- **No en-MW kit:** an English Malawi school board is an en board that depends on `kit:ny-MW` for its look.
- **Board delete removes by default** (L2): Delete takes what only the board brought; a second button keeps it.
- **Profile delete takes its history** (L2): the Me page, cached sentences, and the activity log rows for that profile.
- **Received packs and samples are classified at the end of Track L** before any of them gets an uninstall. L2 only stamps their words.

## Open questions

For the kickoff learnings and tooling discussion (L4). These are tooling questions, not decided in L1:

- Who supplies and reviews labels, and in what form (the labels spreadsheet)?
- Recorded voices: how many speakers, and should a child pick one?
- Which strings must be in Chichewa for caregivers?

## L2: as built

L2 made rules 1–3, 5 and 6 real for boards and import undo. Rule 4 (kit uninstall) waits for L3. Received-pack uninstall waits for the pack and sample classification.

### Owners

| Row | Field | Values |
|---|---|---|
| Word | `TileModel.sourceID` (new) | a board's `sceneID`, `pack:<id>`, or `""` |
| Picture | `TileArtVariant.sourceID` | same |
| Clip | `TileAudioVariant.sourceID` | same |

- The encodings are the ones pictures and clips already used, so nothing migrates. `board:` and `kit:` are a way of talking; L3 stores `kit:<id>`.
- Words stored before L2 are `""`, so no delete ever takes them.
- Bundled words are `isSystem` and never stamped.
- Board import stamps the words it creates with the board's id. A received pack stamps its words `pack:<id>`.
- **An edit makes a word local** (`TileModel.markLocal()`): setting or removing its photo, borrowing or restoring a picture, or changing its word type. Same rule as art `upsert`.
- `CD_TileModel.CD_sourceID` is a CloudKit field. It is written by the schema exerciser and **must be deployed to Production before build 17 ships** (`docs/cloudkit-schema-checklist.md`).

### `Footprint`

`Footprint.plan(owner:removing:keepVoice:)` lists the rows an owner brought that the remaining boards do not use; `Footprint.apply` deletes them one object at a time, so the deletes sync. `BoardUsage` is the one walk over a board's pages, row and covers, at every reveal level; `SceneExporter` uses it too.

- **A picture** goes unless a remaining board shows that word (through its picture alias) in that look.
- **A clip** goes unless it would still play: a remaining board places that word in that language and names its voice (a universal clip only needs the language), or its voice is a profile's Recorded Voice. A1 narrowed this from "same language", because playback no longer falls back to any voice in the language.
- **A word** goes unless it is bundled, on a remaining board, the picture alias of a word that stays, or has a picture made on this device.
- Cached sentences that use a removed word go with it.
- A row with another owner, or `""`, is never touched.
- One difference from the plan: a word whose photo came **in the board file** goes with the board. A photo set here makes the word local first, so it stays.

### Callers

- **Board delete** (`AdminView+ScenesTab`): every delete is now confirmed; before L2 there was no confirmation. The alert reads:
  - Delete “Farm”?
  - Also removes 177 pictures, 180 sounds and 3 words that only this board used. This deletes it on all your devices.
  - Buttons: **Delete**, **Delete Board, Keep Its Pictures and Sounds** (only when there is something to keep), **Cancel**.

  The board and the carried templates only it used are judged together. A template with dependents keeps its own alert.
- **Import undo** (`SceneImporter.undo`) deletes the scene and applies its footprint. This removes clips too, and no longer deletes art filed under another word's alias. A file with no board id falls back to the old path: the new words and their unstamped art.

### Housekeeping

- **Dedup** (`CloudKitDedupReconciler`) collapses clips by word, language and voice (newest kept), and received packs by `packID` (newest kept). Imported boards that share a `sceneID` are not collapsed: Keep Both mints a new id, so a duplicate only arises from two devices importing the same board at once, and choosing a loser could drop someone's edits.
- **Profile delete** (`ProfileRemoval`) takes the Me page, the profile's cached sentences, and its utterance and navigation history, per object. The dialog now says so: “Its settings, Me page and history go with it, on all your devices.”
- **Resets:** `wipeAllData` and Settings' factory reset share `BootstrapLoader.everyModel`, all 14 models. `FactoryResetTests` checks that list against the schema.

### Tests

`FootprintTests` (13): board delete, use elsewhere, looks, local and foreign rows, local art, edits, aliases, the kept voice, row and covers, cache, import undo with clips, profile delete, and clip/pack dedup.

