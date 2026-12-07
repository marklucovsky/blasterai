# Pictures per look

Status: built, session 22 (stage 7), 2026-12-07. Replaces the `ny-<word>`
forks the Chichewa demo boards used to carry their own pictures. Page and cell
looks are stage 8.

## Framing

A word's key is its concept, spelled in English: `dress` is a dress in every
language, and the board's label says what it is called. The Chichewa demo
boards needed Malawian pictures, and the only way to give one board its own
`dress` picture was to mint a new word, `ny-dress`, because a picture was stored
per (word, image set) and shared by every board on the device. By the time
Brandi's board and the ny demo were built, 177 of the demo's 184 carried words
were forks of words BlasterAI 60 already had.

That multiplies the vocabulary per language and splits one concept into
several: usage counts, the sentence cache, word search and editing all see
`dress` and `ny-dress` as different words.

What those boards need is a **look**, not a language. A Malawian school using
English boards (English is the classroom language from Standard 5) wants the
same pictures as a Chichewa board, and a Chichewa board elsewhere may not. So
a picture carries a look, and the board's locale says which look it wants —
its region, in BCP 47 terms:

| Board locale | Speech, clips, AI | Pictures |
|---|---|---|
| `ny-MW` | Chichewa (`ny`) | Malawi (`MW`) |
| `en-MW` | English | Malawi (`MW`) |
| `ny` | Chichewa | universal |
| `en-US`, `""` | English | universal |

## Assumptions

- `""` means universal. Every picture stored before this, and every board file
  written before it, is universal and behaves exactly as before.
- `TileArtVariant.lookRaw` is additive after promotion: deploy
  `CD_TileArtVariant.CD_lookRaw` to Production before the build ships.
- A look is a plain string. Today it is always a region taken from the locale;
  a look that is not a country (a community's own) can be added later without
  changing storage.
- Only test devices hold the old `ny-*` words. They are left in place
  (orphans, harmless); removing a board's footprint is its own follow-up.

## Non-goals

- **Page and cell looks** (stage 8). A US class's "Malawi" folder on an `en-US`
  board, or a topic mounted with its own look, needs the look resolved per
  cell (cell → page → board). This stage stores pictures by look and takes the
  look from the board, which is what the storage and file format must get
  right before the CloudKit field is deployed.
- Localization packs as a format: sparse image sets plus app strings plus a
  localized default board (a peer of BlasterAI 60) plus clips. This is the art
  layer such a pack will fill.
- Choosing a look's picture in "Use Existing Art" (stage 8, with cell looks).
- Language fallback (`en-GB` → `en`) for clips and speech.

## Goals

1. A picture drawn for a look shows on every board with that look and on no
   other board.
2. The key rule holds: `ny-` only for a word Chichewa has and English does not.
3. Boards carry their look's pictures both ways.
4. Language and look are separate: a `ny-MW` board speaks `ny` clips.

## The key rule

| A localized board needs… | Do this |
|---|---|
| a local look for a word we have (`dress`, `mom`) | keep the key; add the picture in the look's layer |
| a word BlasterAI 60 lacks, with an English name (`mango`, `tea`) | add it to the base vocabulary (`tools/apply_word_pass.py`, word pass 3) |
| a near match (mandasi ≈ `donut`, phala ≈ `oatmeal`) | use the base word, with the local picture and label |
| a word with no English concept (nsima, ndiwo, thobwa) | `ny:nsima`, stored `ny-nsima` (`ConceptKey`) |

`tools/apply_labels.py` warns when an `as ny:X` names a word the vocabulary
already has.

## As built

**Locale → language and look** (`BoardLanguage`). `base("ny-MW")` is `ny`;
`look("ny-MW")` is `MW` (the region subtag: two letters or three digits,
uppercased; a script such as `Hant` is not a region); `clipLanguage` is the
language part, `""` for English. The board language picker gains "Chichewa,
Malawi pictures" (`ny-MW`) and "English, Malawi pictures" (`en-MW`).

**Storage.** `TileArtVariant` is (word, set, look). `upsert(…look:…)` writes one
row per triple; `held(…)` reads it; `slot` is the key import and dedup use.
`CloudKitDedupReconciler` and the About duplicate count include the look, so a
Malawian `dress` and the universal one are never collapsed.

**Lookup** (`TileImageResolver`). `ContentView` pushes
`BoardLanguage.look(boardLanguage)` into `setLook(_:)`, beside
`SentenceEngine.boardLanguage`; a change clears the variant caches and bumps
`revision`. For a key, in order:

1. the caregiver's photo, then a glyph (unchanged);
2. **the look's picture**, in the active set, then in the backfill set
   (Classic) — so one Classic drawing serves all three Classic tones;
3. the existing chain: bundled art, the universal stored picture, backfill;
4. any stored picture of the word — universal or this look's, never
   another look's;
5. the set's placeholder.

On a board with no look step 2 is skipped and step 4 sees universal pictures
only, so nothing a Malawi board brought can show there.

**Clips** follow the language part only: `SentenceEngine` and the exporter use
`clipLanguage`, so a `ny-MW` board plays and exports `ny` clips.

**Editing.** A picture made in the tile editor lands in the board's look layer
(`TilePhotoCommit.applyVariant`): on a Malawi board a universal write would sit
hidden under the Malawi picture. A new word's first art (`AddWordSheet`) stays
universal — it is the only picture the word has.

**Transfer.** `ExportableTileArt.look` (absent = universal). Export carries a
custom word's universal pictures plus the board look's, and a **system**
word's board-look pictures only — the recipient has the universal ones bundled
— so a system word travels in `tiles` when it has one (as it already did for
clips). Import files each picture in its layer under the usual rule (fill /
update own / keep others), keyed `word|set|look`. Packs pass the field through.

**Kit tooling.** `apply_labels.py --language ny-MW`: an `art` row gives the word
its picture tagged `look: MW`, never a new key; art rows without a region are
refused. `as` names the word the cells hold — a plain base key, or
`<language>:<word>` for a word only that language has (its picture is
universal: it is the word's only one). When the word is already on a page that
receives it, the moved cell keeps its place and the other becomes a gap, so no
page shows a word twice. Labels follow the word to all of its cells.
`tts_clips.py` files clips under the language part.

## The boards, rebuilt

Both Chichewa boards are `ny-MW` and keep every picture, label and clip they
had, under plain keys. `ny-` remains for nsima, ndiwo and thobwa only. Mapped to
base words: nsomba → `fish`, nyemba → `beans`, nyanja → `lake`, mandasi →
`donut`, mtedza → `nuts`, phala → `oatmeal`, and the new `mango` and `tea`;
Brandi's `finished` → `all_done`.

## Next: stage 8

Resolve the look per cell: `TileEntry.look` → `PageSpec.look` →
`BlasterScene`'s locale region → universal. The resolver takes the look as an
argument instead of one global, so `TileImageView`, its cache keys and
`peekImage` carry it. A topic's pages bring their own look when mounted.
"Use Existing Art" shows each look's picture of a word as its own choice and
sets the cell's look.

## Deploy

`CD_TileArtVariant.CD_lookRaw` to Production before the next build, alongside
the four already pending (`docs/cloudkit-schema-checklist.md`).
