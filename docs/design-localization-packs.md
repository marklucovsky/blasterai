# L3 — Language and look kits

Session 23, Track L. Builds the kit that L1 designed (`docs/design-on-device-artifacts.md`,
"The device as an overlay of packs" and "Decisions"), on L2's owners and `Footprint`. The first
kit is `kit:ny-MW`, Chichewa with Malawi pictures.

## Framing

Before L3, the Malawi content reached a device only as demo boards that carry everything on
their cells. `BlasterAI60-ny.blasterboard` is 9.9 MB of cell labels, MW pictures and clips. That
caused three problems:

- A second Chichewa board started in English.
- A label fixed on one board stayed wrong on every other.
- Nothing installed, updated or uninstalled as a unit.

A **kit** is that unit. A kit and its board belong together, owned the way the app owns
BlasterAI 60:

- the kit's board is read-only, and an edit makes a copy;
- an update rewrites the board in place;
- repo tooling builds the kit each release, so a kit can later ship in the bundle or be served
  from the web.

## Kit flavors

There is one object, `Kit`, with a `kind`. Every flavor shares the same file, owner stamp
(`kit:<id>`), install, update, uninstall, dependency warning and dedup. Only what a kit may
carry differs.

| Kind | Example | Must have | May have | Never has |
|---|---|---|---|---|
| `language` | `kit:ny-MW`, `kit:ja` | language, label table | looks, clips, words unique to the language (`ny-nsima`), page titles, boards | — |
| `look` | `kit:ja-modern` | one look (`JP-modern`), pictures for it in one or more sets | `extends` (`ja`) | labels, clips, boards |

- **Base language support always comes as a full language kit.**
- **A look kit is pictures only.**
  - Its look falls back by name (`BoardLanguage.lookChain`: `JP-modern` → `JP` → universal).
  - So a JP-modern board shows JP-modern pictures where they exist, the language kit's JP
    pictures next, then universal. No new code was needed for that.
  - A look kit installed without the kit it extends still works; the missing pictures fall back
    to universal.
- **A look kit is not an image set.**
  - An image set (P3D, Classic, HC) is a drawing style for every word.
  - A look is regional variants of words within those styles.
- **The installer refuses a kit that breaks its kind's rules,** saying why: a look kit carrying
  labels, sounds or boards, or a language kit missing its language or labels.
- A voice-only kit would be a third kind later.

## The model

`Kit` (`Models/Kit.swift`) is a **synced** record type. A kit is account-wide like the boards that
depend on it.

- **Its fields:** `kitID`, `kindRaw`, `version`, `name`, `language`, `look`, `extends`,
  `reviewed`, `authorName` and `installed`.
- **`labelsData`** holds the label table as JSON (`KitLabelTable`):
  - `words`: key → `{label, says}`;
  - `pages`: page key → title.
- **Everything else a kit brings** (words, pictures, clips) is an ordinary row stamped
  `kit:<kitID>`, so `Footprint` can find it and take it away again.
- **Dedup:** `CloudKitDedupReconciler.dedupeKits` collapses copies by `kitID`, keeping the
  highest version.

`BlasterScene.kitIDsRaw` holds the kits a board depends on, in order, comma-joined (`kitIDs`).
It is a string rather than an array for the same reason as `pagesData`. It travels in board
files as `kits`, and copies keep it.

**CloudKit:** `CD_Kit` and `CD_BlasterScene.CD_kitIDsRaw` were added after promotion. Deploy both
to Production before build 17 ships (`docs/cloudkit-schema-checklist.md`).

## The file

`.blasterkit` is JSON: `ExportableKit` in `SceneTransferModels.swift`, media type
`application/vnd.claudeblast.kit+json`, UTType `com.claudeblast.kit`.

```
{ "@type": "application/vnd.claudeblast.kit+json", "version": "1.0.0",
  "kit": { "id": "ny-MW", "kind": "language", "version": "2026.12.1", "name": "…",
           "language": "ny-MW", "look": "MW", "reviewed": false, "authorName": "BlasterAI" },
  "labels": { "dress": { "label": "diresi" }, … },
  "pageTitles": { "food": "Chakudya", … },
  "tiles": [ ExportableTile … ],     // pictures in the look, clips, words unique to the language
  "boards": [ ExportableScene … ] }  // the kit's own boards: no labels, no tiles
```

It is registered in all four places `BlasterFileFormat` names:

- Info.plist;
- `canOpen`;
- the board import picker;
- `ImportRouteSheet`'s `.kit` route, which opens `KitImportSheet` behind `AdminGate`.

## Install, update, uninstall

All three live in `Services/KitInstaller.swift`.

- **Install.** The installer:
  - upserts the `Kit` row;
  - adds words the device lacks, stamped `kit:<id>`;
  - fills pictures by the import rule: fill a gap, update the kit's own picture, adopt an
    identical unowned one, and never replace another owner's;
  - adds clips through `SceneImporter.applyAudio(deriveVoice: false)`. A kit is the deliberate
    route to universal clips, so a voiceless kit clip stays universal;
  - imports each board with `systemSceneKey = kit:<id>/<board>` and `kitIDs` starting with the
    kit.

  The board key makes the board system-owned: read-only, edits copy, collapsed across devices.
  `isFirstParty` excludes `kit:` keys, so the board is credited to the kit's author.
  `updateSystemScene` touches only the bundled key, so it never touches a kit board.
- **Update** applies to the same id at a higher version. A lower version is refused; the same
  version reinstalls and repairs.
  - Each board is rewritten in place.
  - A board the new version dropped is deleted.
  - Rows stamped `kit:<id>` that the new version no longer provides are removed, except a word
    a remaining board places.
  - A picture or sound made on the device has no stamp and is never touched.
- **Uninstall** (Settings → Boards and Vocabulary → Kits). The warning names:
  - what goes: the kit's boards, its pictures and sounds, and its words;
  - the boards that depend on the kit and "will not work correctly". Their labels go back to
    English, pictures to universal and sound to speech;
  - any look kits built on it.

  Then the kit's rows are deleted. A word another board still places stays, with its pictures
  and sounds. Dependent boards keep naming the kit, so reinstalling it restores them.

## The directory

`https://kits.blasterai.app/blaster-kits/` holds the latest release of every listed kit: a page to
browse (`#<id>` goes to one kit, and is the link people share), `index.json` for the app, and
`<id>.blasterkit`. The kit repo publishes it on every merge to main and every release
(`.github/scripts/kit-directory.py`). A kit is listed only when its `kit.json` says
`"access": {"app": "listed"}`, and a test build never is.

- **In the app** (`Services/KitDirectory.swift`, `KitsView`). Settings → Boards and Vocabulary → Kits
  shows the installed kits with their status and, below, the listed kits this device doesn't have,
  with how much of each has been approved. Get and Update download the file, check its size and
  SHA-256 against the index, and open the same `KitImportSheet` a file does. Nothing updates by itself.
- **When the app contacts the site:** when the Kits page opens, when a kit link opens, and when
  sharing a kit whose file isn't on the device. Never at launch or in Talk mode. No cookies, no
  identifiers.
- **Status:** up to date; an update is available; newer than the release; needs a newer app; or
  nothing, for a kit that isn't listed. When the site can't be reached, no kit claims to be up to date.
- **Identity.** A release stamps `released`, `channel` (`release` or `test`), `goal` and `notice` into
  the file, and `Kit` keeps them. The channel is how a release replaces a test build of the same
  number. A file made before the stamp has none; the page fills those in from the index when it lists
  that same version.
- **Sharing.** The device keeps the installed file's exact bytes (`KitFileStore`), so Share sends what
  was released. It can also send the kit's link.
- **Links.** `blasterai://kits/<id>` finds the kit in our directory, behind `AdminGate`. A link can
  only name a kit, so it can't point the app at another site's file.
- **The switch.** Settings → Advanced → Kits (`KitsFeature.isOn`, per device, on by default). Off, there
  is no Kits row in Settings or Board Setup, a board's language adopts no kit, kit files and links
  say kits are turned off, and the app doesn't contact the site. Installed kits stay, and their
  boards keep working.

A DEBUG build can use another directory: set `KIT_DIRECTORY_URL` in its environment.

## Label resolution

A word's label resolves in this order:

1. the cell's own label;
2. the first of the board's kits, in order, that is a language kit in the board's language
   (`BoardLanguage.base`) and has a label for the word;
3. the word's name.

A kit in another language gives a board only its pictures. An English board with the MW look
lists `kit:ny-MW` and stays English.

- **`KitLabels`** (`Services/KitLabels.swift`) is the resolver: a value built from the installed
  kits, with each table decoded once per version.
- **Stamping.** It writes `kitLabel` and `kitSays` onto `TileEntry` at display time. These are
  transient, like A1's `speechSource`: not in `CodingKeys`, never stored or shared.
- **Reading.** Callers read `shownLabel` (the cell's label, else the kit's) and `shownSays`.
- **Source board.** It follows A1's rule: a mounted topic's or Me page's cells are labelled by
  the kits of the board they came from, and inlined words carry their stamp.

| Where | What reads the kit |
|---|---|
| Board (`TileGridView`) | Cells, row 1, inlined Me words, page titles in the path line |
| Tray and speech | `addTile(label:says:)`, `speakTile`; `TileSelection(from:label:says:)` |
| Print (`BoardPDFRenderer`) | Cells, row 1, page titles |
| OBF export | Button labels and vocalizations, board names |
| Find Word | Matches the label the cell shows |

**Voice.** A kit names the recorded voice its sounds are in (`Kit.voice`, `ny:mms-1`). A board
that names no voice of its own speaks in the voice of the first language kit it lists in its
language (`BlasterScene.speakingVoice`). So a board that only depends on the kit sounds like the
kit, and Board Setup shows "From Kit (ny:mms-1)". Choosing a voice there still wins. A look kit
may not name a voice.

A `.blasterboard` export writes `kits` and does not bake labels in. A board whose kit is missing
on the receiving device opens in English with universal pictures.

**Board Setup → Kits** toggles the installed kits on a board. Choosing a language that an
installed language kit provides adds that kit (`KitInstaller.adoptLanguageKit`: the exact
region first, else the first kit in the base language). A spreadsheet's `Language: ny-MW` line
does the same, so a team can write a board in English and import it straight into Chichewa.

## Tooling

**`tools/build_kit.py`** builds a kit from `tools/localization/kits/<id>/kit.json`. Run its
self-tests with `--self-test`.

- **Language kits.**
  - The tool reads `labels.csv` (the `apply_labels.py` format, `says` column included) into the
    table.
  - It builds each board from BlasterAI 60 exported whole, through `apply_labels.apply`. That
    gives the same swaps (`pizza` → `ny-nsima`) and the board's own navigation bar.
  - It then strips from the board the labels and titles the kit now holds, and moves the
    board's pictures onto the kit.
  - Finally it attaches clips with `attach_clips.attach`.
- **Look kits:** `pictures` maps an image set to a folder of `<key>.heic`.
- **Build the ny-MW kit:**

```
TEST_RUNNER_BLASTER_EXPORT_DIR=/some/dir xcodebuild -project claudeBlast.xcodeproj \
  -scheme claudeBlast -destination "…" \
  -only-testing:claudeBlastTests/SerialTests/BoardLanguageTests test
python3 tools/build_kit.py tools/localization/kits/ny-MW/kit.json \
  --board /some/dir/BlasterAI60.blasterboard -o build/ny-MW.blasterkit
```

The ny-MW `kit.json` points at the demo's labels, art and audio in `tools/localization/ny-demo/`,
so nothing is duplicated. As built on 2026-12-15 the kit is 9.4 MB:

- 62 labels and 2 page titles;
- one 80-page board;
- 354 pictures (P3D and Classic, MW) and 61 `ny:mms-1` sounds;
- 3 words unique to Chichewa.

The built file lives under `build/`, which git ignores.

**Review (L4).** The kit's sources moved to the private kit repo, and the in-country team reviews
each version on the web. See `docs/design-malawi-launch.md`.

## Not in L3

- Image-set quick selections and coverage counts in the picker.
- The forced UI-language setting.
- Runtime app strings: a kit's strings reach the app through a release.
- Classifying received packs and samples (end of Track L).
- Rebuilding Brandi's board on the kit. Her cell labels win, so it works unchanged, and she can
  add the kit in Board Setup.
- Real Chichewa labels (L4).

## Tests

`KitTests` cover:

- install stamps and the system-owned board;
- universal kit clips;
- version standing and refusal;
- the flavor rules;
- a look kit layered on a language kit;
- an update that drops rows;
- uninstall with dependents and placed words, and the board in use giving way to BlasterAI's;
- the order cell → kit → name;
- language gating and first-kit-wins;
- a mounted topic labelled by its own kits;
- kit page titles;
- the kit file round trip;
- a board file carrying its kits through export, import and copy;
- dedup of two devices' installs;
- the kit board surviving `updateSystemScene`.

`KitDirectoryTests` (9) cover the directory: status, the index, a file that doesn't match it, kit
links, the kept file, and the switch.

`build_kit.py --self-test` covers the tool.
