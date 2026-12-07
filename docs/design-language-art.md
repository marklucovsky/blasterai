# Pictures per look

Status: built, session 22. Stage 7 (2026-12-07, #220) stored pictures by look
and retired the `ny-<word>` forks; stage 8 (same day) resolves the look per
page and per cell. Stage 8 is its own section below.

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
| `ny`, `ny-MW` | Chichewa (`ny`) | Malawi (`MW`) |
| `en-MW` | English | Malawi (`MW`) |
| `ny-001` | Chichewa | universal |
| `""` (English default) | English | universal |

A tag without a region takes its language's likely region (CLDR likely
subtags): `ny` is Malawi's, `ja` Japan's, `en` the US's, `es` Spain's. Where no
one has drawn that region's pictures, its cells show universal ones, so
English and Spanish boards look exactly as before. Region `001`, the World in
UN M.49, asks for universal pictures outright (Mark, 2026-12-07: "99% of the
ny tags there really mean ny-MW").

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

- **Page and cell looks** — stage 8, below.
- Localization packs as a format: sparse image sets plus app strings plus a
  localized default board (a peer of BlasterAI 60) plus clips. This is the art
  layer such a pack will fill.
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
uppercased; a script such as `Hant` is not a region). A tag with no region
takes its likely one (`Locale.Language.maximalIdentifier`), so `look("ny")` is
`MW` too; `001` gives universal. `clipLanguage` is the language part, `""` for
English. The board language picker offers "Chichewa" (`ny`, Malawi pictures),
"Chichewa, universal pictures" (`ny-001`) and "English, Malawi pictures"
(`en-MW`); a board tagged `ny-MW` shows the system's name for it.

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

## Stage 8: looks per page and per cell

### Framing

Stage 7 took the look from one place, the active board's locale, held globally
by the resolver. Mark's device test found the gaps: on a `ny-MW` board there was
no way to show the red dress in one cell; a US class could not build a Malawi
folder on an `en-US` board; a topic mounted on another board could not bring
its own look. Japan showed why the look has to nest: northern, southern and
rural pictures inside one country.

### Assumptions

- `TileEntry.artLook` and `PageSpec.artLook` are `String?`, written only when
  set (JSON key `look`), inside `pagesData`: no CloudKit field, and no stored
  page's bytes or content hash move. **Nil inherits; `""` is universal,
  chosen** — that is how one cell on a Malawi board shows the red dress.
- A look may be smaller than a country: `JP-HKD` falls back to `JP`, then to
  universal (`BoardLanguage.lookChain`). A board's locale still gives only a
  region; a smaller look is set on a page or a cell.
- Borrowing another word's picture ("Use Existing Art") stays word-level
  (`bundleImage`); the look it sets is the cell's.
- The Swift name is `artLook`: `TileLook` already means the tile style.

### Non-goals

- A board-wide look other than its locale region.
- Cell looks in a workbook: a cell's text has no room for one, so a
  spreadsheet export and re-import drops them. The board's language and each
  page's look do travel (below).
- Template pages carrying their template's locale: they follow the host board
  unless the page sets its own look.
- A look column in `apply_labels.py`; the kit still sets the board's.

### Goals

1. A cell or a page can pin a look, universal included; a mounted topic shows
   its own board's look.
2. "Use Existing Art" offers each look's picture, the cell's own word included,
   with a look filter; picking sets the cell's look.
3. The tile sheet shows the cell's look and where it comes from, lets it be
   changed, and draws, refines and saves art in that look.
4. Board files carry page and cell looks and the pictures each needs.

### As built

**Resolution.** A cell's look is its own, else its page's, else its board's
(`BoardLanguage.effectiveLook`). The board's is the active board's locale region
(`TileImageResolver.look`, set by ContentView as before) — except on a mounted
topic's page (`<scene:ID>:`), which takes the topic's board's
(`BoardLanguage.mountedLook`: its region — `US` for an `en-US` topic, which
shows universal pictures wherever there are no US ones — `""` for a topic with
no region, and nil — follow the host — for a board with no language, which is
every Me page).
`TileGridView.currentPage` writes the page's look into every inheriting cell
(`BoardLanguage.stamping`), and each cell hands its look to its tile through the
environment (`\.artLook`); nil follows the board. Me pages' inlined words are
stamped with their source page's and board's look first, so they keep their
pictures.

**Resolver.** Every lookup takes `look: String?` (nil is the board's):
`peekImage`, `loadImage`, `image(for:)`, `image(for:in:)`, `resolved`,
`drawsCutOut`, `hasArt`, `hasResolvedArt`. The look step walks the chain for
each set in [active, Classic backfill]; the cross-set fallback accepts
universal and the chain, most specific first. The `any:` and cut-out cache keys
and `TileImageView.loadID` carry the look, and `invalidateVariants` drops every
look it has cached for the word. `setLook` no longer empties the caches —
answers are keyed by look — it only bumps `revision`.

**Surfaces.** The child's board, the page editor's grid and cover, the scene
preview, the coverage grid and the Me previews draw each cell in its look. The
PDF stamps pages the same way and keys its image cache by look. Trays, the
prediction bar, word lists, profile pictures and onboarding have no cell and
follow the board.

**Editing.** Tile Settings has a **Pictures** row: the look in force and where
it comes from ("Malawi (from board)"), and a list — inherit, Universal, every
look the device holds pictures for, or a typed one (`JP-HKD`). Choosing what
the cell would inherit anyway clears it. The sheet draws in the cell's look, so
its preview, style strip, Generate, Refine and fill all show and write that
look (`TilePhotoCommit.applyVariant(look:)`). The page editor's settings bar has
the same choice for the page.

**Use Existing Art** for a cell (`LookArtChooser`) lists (word, look) pairs:
every word's universal picture plus one per look it has art in, in the sets the
board draws (`TileArtVariant.looksByKey`). The cell's own word is offered in
every look but the one it shows. A segmented filter narrows to one look.
Picking the same word sets only the cell's look; another word borrows it as
before and sets the look. The profile picture keeps the plain word chooser.

**Spreadsheet.** A `Language: ny` line over Home (or `ny-MW`, or `ny-001` for universal pictures) sets the board's language
(and so its look); a `Pictures: MW` line over a tab sets that page's look —
`Universal` for universal, `Board` to inherit. Export writes both (Pictures
only for a page that pins one). A line that is neither a language tag nor a
look is a problem in the preview, and a sheet without the lines leaves the
board as it is.

**OBZ.** Each cell's picture in its look: an image id is the art key when the
cell draws in the board's look, else `key@look` (`dress@universal`,
`dress@JP-HKD`), so one word drawn two ways travels as two pictures.

**Transfer.** `ExportablePage.look` and `ExportablePageTile.look`. The exporter
collects, per word, the looks it is drawn in on the board, and
`ExportArtResolver.storedArt(looksByKey:)` carries each look's pictures (and its
country's for a smaller look) — so a Malawi page on an `en-US` board travels
with its Malawi pictures, and a word drawn universal everywhere carries none.

## Deploy

`CD_TileArtVariant.CD_lookRaw` to Production before the next build, alongside
the four already pending (`docs/cloudkit-schema-checklist.md`). Stage 8 adds no
CloudKit field.
