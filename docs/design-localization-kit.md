# Design: the localization kit

**Status:** stage 4 of the Malawi prep (session 22). PR B ships the app pieces a kit needs, a
label tool and two demo boards. Installing a kit from outside the app is a later build PR.
Background: `docs/localization-impact.md` §11–§12.

## Framing

A team that speaks a language should be able to give BlasterAI a board in that language
without our help, and without forking the app. Malawi is the first case (Chichewa,
2026-12-11 kickoff), and Japan is the second.

The pieces a board in another language needs are already shipped or about to ship: a board
language, placement labels, system voices, recorded audio (stage 5) and image sets. The kit
is the package that carries them, plus the rules for who writes what.

## Assumptions

- **Native speakers write the words.** We supply structure and tools, never translations
  presented as reviewed. Anything we write is marked placeholder.
- **Concept ids stay English and neutral** (§2). A kit labels concepts; it never renames keys.
- **AI stays English-side** (§11). A non-English board is single-word: no sentence
  generation, prediction or moderation in the target language.
- **Paper comes first in Malawi.** A kit must print well before it needs to speak.
- **Some languages have no iOS voice.** Chichewa has none, and silence is the honest default
  until recorded audio arrives.

## Non-goals

- A reviewed translation of Setup and Settings. That is the separate handoff deadline (§9).
  Spanish and Chichewa cover the Talk Mode chrome and the first screen of Settings; Japanese
  is a machine-translated demo of every string, marked `needs_review`.
- A translation workflow, hosting or a registry. A kit is files.
- Per-language art. A kit may bring an image set, but the default is BlasterAI's own.
- Inflection, gender and plural forms. A tile has one label; grammar is a later problem.
- Machine translation of labels.

## Goals

1. A board can be any of a curated set of languages, and Talk Mode follows it.
2. A kit is a small set of reviewable text files plus optional media.
3. Labels apply to a board without touching the vocabulary, so English boards are unaffected.
4. The same kit can flavor BlasterAI 60 or label any other board.
5. What a kit does not cover stays visibly English, and the tool says how much that is.

---

## What PR B builds

| Piece | Where | What it does |
|---|---|---|
| Board language | `BlasterScene.languageRaw`, Board Setup › Language | English, Spanish, Chichewa, Japanese. Travels in `.blasterboard` as `language` |
| Talk Mode locale | `ContentView` | The board's language drives the rail, tray and chrome strings |
| Setup locale | Settings › Advanced › Settings Follow the Board's Language | Off by default: Settings and the caregiver menus (Tools, Home long-press) follow the device |
| String Catalog | `claudeBlast/Localizable.xcstrings` | Spanish and Chichewa: 46 strings (Talk Mode chrome, the Settings first screen, the Tools and Edit menus); Japanese: every string, machine-translated and `needs_review` |
| Speech | `SentenceEngine.speak` via `BoardLanguage.voice` | The profile voice if it speaks the language, else the best installed voice for it, else silence |
| AI off | `SentenceEngine.canGenerateSentences` | Single words on any non-English board |
| Locale-only words | `ConceptKey` | Type `ny:nsima`; stored `ny-nsima`, named "nsima" |
| Label tool | `tools/apply_labels.py` | Board + labels.csv → labelled board |
| Demo boards | `tools/localization/es-demo/`, `ny-demo/`, `ja-demo/`, `brandis-board/` | Spanish (295 words, 40 page titles), Chichewa (placeholder: 62 labels, ~175 Malawi-drawn pictures, 11 local words) and Japanese (machine-translated placeholder: row 1, home, the whole People page and the folders to renamed pages; 132 words, 39 page titles) |

## The kit format

> **Superseded by L3.** A kit is now built into one `.blasterkit` file by `tools/build_kit.py`
> and installed as a unit. See `docs/design-localization-packs.md`. The folder below is the
> kit's *source*; `labels.csv` keeps this format.

A kit is a folder, zipped for sharing:

```
chichewa-malawi/
  kit.json            manifest
  labels.csv          concept → label (required)
  board.blasterboard  optional: a board this kit is for
  images/             optional: an image set (design-installable-image-sets.md)
  audio/              optional: recorded audio, audio/<voice>/<key>.m4a (docs/design-recorded-audio.md)
```

### kit.json

```json
{
  "kit": 1,
  "language": "ny",
  "name": "Chichewa — Malawi",
  "version": "2026.12.1",
  "labelsBy": "Malawi team, reviewed by …",
  "reviewed": false,
  "appliesTo": "scenes.blasterai.app/core_first",
  "notes": "Placeholder until the team's review."
}
```

- `language` is a BCP 47 tag and must be one the app lists (`BoardLanguage.options`).
- `reviewed` is the kit's own claim about its labels. The app shows an unreviewed kit's board
  name with "(placeholder labels)", as the demo already does.
- `appliesTo` names the board the labels were written against. Labels for keys a board does
  not have are harmless; the tool lists them.

### labels.csv

```
key,label,says,english,art,as
page:food,Chakudya,,Food,,
eat,kudya,,eat,art/eat.heic,
he,,,he,art/he.heic,
pizza,nsima,,pizza,art/nsima.heic,ny:nsima
```

- `key`: a concept id, or `page:<key>` for a page title.
- `label`: the Name shown and, while Says follows it, spoken.
- `says`: reserved for stage 5. Must be empty today; the tool refuses it.
- `art` (optional): a picture file, relative to the CSV: the word's **local picture**. The
  word keeps its key; the board carries the picture tagged with its look, the region of
  `--language` (`ny-MW` → `MW`), and the app shows it on every board with that look
  (`ny-MW`, `en-MW`) and on no other (`docs/design-language-art.md`). Art rows need a
  region. If the label is blank, only the picture changes and the
  word keeps its English name.
- `as` (optional): the word that takes this word's cells. A plain key names a base word
  (`strawberry` → `mango`); a word the vocabulary lacks is added to it (word pass), not
  minted for one language. `<language>:<word>` makes a word only that language has: the
  pizza row above makes `ny-nsima`, named "nsima", in every cell that held pizza. A page
  that already holds the word keeps the moved cell and gets a gap for the other.
- A word only one language has keeps its part of speech (`partOfSpeech` in the board file).
- Any other column (`english`, `note`) is for reviewers and is ignored.
- `#` lines are comments; the demo files use them for the placeholder warning.

A spreadsheet is the natural editor. One row per concept keeps the review honest: a reviewer
sees the English, the picture's key and the proposed label side by side.

## Applying a kit today

```
python3 tools/apply_labels.py \
  --board BlasterAI60.blasterboard \
  --labels chichewa-malawi/labels.csv \
  --language ny-MW --name "BlasterAI 60 — Chichewa" \
  -o BlasterAI60-ny.blasterboard
```

The tool:

- writes `label` onto every placement of each labelled key (a word on five pages gets five
  labels);
- gives the board its own navigation bar, built from `page_templates.json` and labelled. Row 1
  is otherwise inherited from BlasterAI 60 and never stored, so it could not carry a label, and
  its folders would open the English system pages instead of this board's;
- sets a fresh id under `localization-kit/`, so importing never updates BlasterAI 60 or another
  language's board, and re-importing the same kit updates its own board;
- reports placements labelled, words not on the board, and how many words stay English.

`BlasterAI60.blasterboard` is the shipping board exported whole. Regenerate it from the app's
bundle with:

```
TEST_RUNNER_BLASTER_EXPORT_DIR=/some/dir xcodebuild -project claudeBlast.xcodeproj \
  -scheme claudeBlast -destination "…" \
  -only-testing:claudeBlastTests/SerialTests/BoardLanguageTests test
```

The board is imported like any other (Settings › Boards and Vocabulary › + › Import).

## BlasterAI 60 locale flavors

A flavor is BlasterAI 60 plus one kit: the same pages, art, links and levels, with that
language's labels and, later, audio. en-US stays the default and the only flavor that ships
in the bundle.

- **Today:** a flavor is a separate imported board, made by the tool. It is a full copy, so it
  does not follow BlasterAI 60's updates.
- **Later:** the app applies a kit's labels to BlasterAI 60 at load, the way live chrome
  re-injects row 1, so a flavor follows updates. That needs label storage outside the scene
  (a per-language label table keyed by concept) and is the build PR after the kickoff.

The demos test whether the system board wants this: if the Malawi team edits the Chichewa
board's pages heavily, a flavor is the wrong model and a forked board is right.

## Worked cases

### Malawi (Chichewa)

- **Labels:** the team writes `labels.csv` against BlasterAI 60, starting with the home page
  and the core folders. The demo's placeholder rows show the shape.
- **Pictures:** the demo carries about 175 tiles drawn in the Malawi probe's style
  (`docs/imageset-malawi-log.md`, round 3) through the `art` column, as each word's Malawi (`MW`)
  picture, and 11 local foods and places through `as`: three words only Chichewa has (nsima,
  ndiwo, thobwa) and eight base words (fish, beans, lake, donut, nuts, oatmeal, mango, tea).
  The pictures live in the board file (4.5 MB); a localization pack's sparse image set is
  where they go next.
- **Two Chichewa demo boards.** `ny-demo/BlasterAI60-ny` is the whole system board with a
  small set localized (every tile fully populated, the people pages most of all).
  `brandis-board/` is Brandi's spreadsheet board and nothing else: her cells as she wrote
  them (`brandis-board-source.blasterboard`, exported from her sheet), with the same
  treatment and 21 more drawn tiles (sing, pray, wash, bathroom…), sharing `ny-demo/art/`.
- **Voice:** none on iOS, so taps are silent. Stage 5 (recorded audio) is the fix; the kit's
  `audio/` folder is where it lands.
- **Chrome:** the catalog's Chichewa entries are placeholders and marked `needs_review`. The
  team replaces 46 strings.
- **Paper:** board names carry onto every printed page header, so a placeholder board prints
  as one.
- **Words with no English concept:** typed `ny:nsima` in the editor. They need art: the AI
  art path works from the base name.

### Japan (Japanese)

- **Voice:** good system voices exist, so a labelled board speaks from day one.
- **Labels:** kana or kanji by age is a per-board choice, so two kits (`ja-kana`, `ja`) are
  simpler than one with a switch.
- **Layout:** long labels and a kana keyboard are the open problems; neither is a kit question.

## Known gaps, found in the demo

- **Word-glyph tiles have English in the art** ("and", "is", "the", "a"). Their labels change
  and their pictures don't. Fix: render glyph tiles from the label (they are drawn in code
  already, `render_word_glyphs.py`) or show text-only on non-English boards.
- **The import preview counts the navigation bar as a page** (80 for 79). Cosmetic.
- **Spanish and Chichewa translate only the first screen of Settings.** With "Settings Follow
  the Board's Language" on, the Settings list, Quick Settings and the Tools menu change; pages
  below them stay English until the Settings translation (§9). Japanese covers every string.
- **Short keys are shared.** "On" and "Off" are one catalog entry for every place they appear
  (the AI row and the Pictures segment), so a translation has to fit all of them. The Chichewa
  placeholder already truncates in the segment.
- **The voice picker is English-only.** A non-English board chooses its own voice; a per-board
  voice choice comes with stage 5.
- **Spanish labels are unreviewed.** Written by Claude for the demo; a Spanish-speaking SLP
  should read `tools/localization/es-demo/labels.csv` before anyone shows it as finished.
