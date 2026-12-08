<!-- SPDX-License-Identifier: Apache-2.0 -->
# Handoff: the end of session 22 and what comes next

Rewritten 2026-12-07 at the close of session 22. It replaces the session 21
handoff, which is in git history. **Next: session 23.** Read this first. The
plan is rough: revisit it at the start of each session.

## Where things stand

Session 22 was localization, pictures by place and recorded voice, ahead of the
Malawi kickoff. It ended with build 16. Worktree `malawi-prep-48ea58`. PR map
and comments: https://claude.ai/artifact/Ra7i8fJ9Hc31BsrvUPSnYd

| PR | What | Document |
|---|---|---|
| #212 | Localized tile art: derive, select, guide; BlasterAI Stories on the site; build bumped to 16 | `docs/design-localized-image-sets.md`, `docs/guides/localizing-tile-art.md` |
| #213 | Malawi probe: sample spec, two rounds of 16 tiles | `docs/imageset-malawi-log.md` |
| #214 | Name a word: Name vs Says, per-page labels, one naming path for every reader (#167) | `docs/localization-impact.md` §12 |
| #215 | A board in another language: board language, labels kit, Spanish and Chichewa demos | `docs/design-localization-kit.md` |
| #216 | Chichewa demo boards: Malawi pictures, local words, Brandi's board | |
| #217 | Board updates replace the pictures they brought; Japanese app strings and demo | `docs/design-board-picture-updates.md` |
| #218 | Recorded audio per word: design + take-splitting pipeline | `docs/design-recorded-audio.md` |
| #219 | Recorded audio per word + synthetic Chichewa clips (Meta MMS-TTS, CC-BY-NC) | `docs/research/tts-chichewa.md` |
| #220 | Pictures per look (`ny-MW` → `MW`): retire the `ny-<word>` forks; word pass 3 (mango, tea) | `docs/design-language-art.md` |
| #221 | Looks per page and per cell; topics bring theirs; Use Existing Art by look | `docs/design-language-art.md` § Stage 8 |
| #222 | Cleanup: board editor full screen from Settings, honest import sheet with a stale-file warning, ja strings | `docs/s22-cleanup.md` |
| #223 | Build 16 prep: DEBUG-only copy kept out of Release; tester notes | |

- **Build 16 (1.0.0)** was uploaded 2026-12-07, tagged `v1.0.0-16` at
  `c670c601`. Tester text and PDF are on the Desktop
  (`what-to-test-build16.txt`, `BlasterAI-TestFlight-build16.pdf`). Mark
  checks it on a device, then rolls it to external testers.
- **CloudKit:** the five session 22 changes were deployed to Production before
  the upload (`TileAudioVariant`; `BlasterScene.languageRaw`, `voiceKey`;
  `TileArtVariant.lookRaw`, `sourceID`). Ticked in
  `docs/cloudkit-schema-checklist.md`.
- **Preflight caught a translated DEBUG string.** #217 machine-translated every
  catalog entry, and a translation compiles into `ja.lproj` even when its code
  is `#if DEBUG`. A bulk translation must skip developer-only copy
  (`shouldTranslate: false`).
- **Demo boards** for sharing are in `~/Desktop/BlasterAI-demo-boards/` with a
  README, byte-identical to `tools/localization/`: Spanish, Japanese, Chichewa
  (Malawi pictures, MMS clips) and Brandi's board. They need build 16. A file
  from before #220 (about 180 `ny-<word>` new words on import) is stale; the
  import sheet now says so.
- **Sharing limits:** the MMS clips are CC-BY-NC (non-commercial, credited in
  `NOTICE`). Brandi's board needs her OK before it goes past testers.

## Carried forward

- **First PR: bump the build to 17.**
- **Malawi kickoff 2026-12-11:** demo the ny board (Malawi pictures, Chichewa
  clips) and the en-MW copy of BlasterAI 60. Ask for: real Chichewa labels,
  recorded voices to replace MMS clips, and which pictures read wrong.
- **Voice:** ElevenLabs approval for Chichewa (request text on Mark's Desktop).
  Gemini TTS is out (under-18 terms).
- **App Review:** reject build 9's pending release and submit a sunburst build.
  Build 9 draws on gpt-image-2, which shuts off 2027-02-10. Mark's call when.
- **Japanese strings** are machine translation, `needs_review`: a Japanese
  speaker's pass before any Japanese user.
- **Held by Mark:** sample boards at `blasterai.app/boards` with an in-app
  picker (about an hour of site work, half a day for the picker).
- **Session 22 follow-ups, each its own PR:**
  - Deleting a board removes the words and pictures it brought
    (`TileArtVariant.sourceID` makes it possible).
  - Localization packs: sparse locale tile sets + strings + a localized board +
    clips, installable as one thing.
  - The spreadsheet/workbook round-trip loses cell looks (page and board looks
    survive).
  - A cell can borrow another word's picture only word-wide today.
- **Keyboard follow-ups, from use:** Aubrey and Brandi on the keyboards, the
  `?` helper and the calculator; the helper's pacing; prediction learns new
  words only when a letter keyboard reopens.
- **Still open:**
  - SDK 27 by April 2027 (below).
  - The App Store listing: fold the draft into `docs/app-store-listing.md`,
    with the 1.4.1 disclaimer and the 2.3.6 dispute.
  - The Beta App Description still says "for non-verbal children": Mark's call.
  - `nav-home.jpg` in the site guides shows the old board.
  - The phone's bottom navigation bar and iOS-keyboard path wait for tester
    feedback.

## Session 23: words, and how many taps a phrase takes

- **The top phrases first.** List the phrases a child says most, then count
  the taps for each on BlasterAI 60 against TouchChat and Avaz, measured, so
  word placement is chosen by reach rather than by feel.
- **Fill the feelings folders, Avaz-style.** The folders from #210 are thin.
  From Mark's Avaz screenshots (Happy, Sad, Angry, Hard, Unwell):
  - the intensifiers — a little, kind of, very, too — on every folder page,
    where same-word-same-cell pins them to Feelings r5c6–9;
  - body-sensation phrases ("I feel hot", "my body feels tight", "feel like
    crying");
  - an "I am happy / sad / angry" phrase per family;
  - 6–10 kid words per family, curated (several of Avaz's are teen or adult).
- **More words** — the VF60 core gaps, Brandi round three, a school-age
  frequency list — sized by what the tap count says, not a fixed 400. Class
  every word (the #178 rubric), place them through
  `tools/board_spec/blasterai60.json`, art in all five styles on sunburst
  (spends Mark's key: ask first).

## Session 24 and later (unordered)

- **Revisit board and topic generation** now that templates, Me, My Topics and
  the spreadsheet exist.
- **One word search everywhere:** Find Word, Manage Vocabulary, Add Tiles, the
  typing suggestions and Use Existing Art onto one shared search-and-filter
  component (#197 did the choosers).
- **Sharing topics:** install a board from a URL, and a first
  `blasterai.app/boards`. Whether later edits to an SLP's base Me page flow on
  to each profile.
- **The Malawi image set** itself, beyond the demo's 198 words, driven by
  `docs/guides/localizing-tile-art.md` and what the kickoff says.
- **Keyboard tier 2:** phonics pages (with recorded audio), enlarge keys on
  selection, next-word prediction, Brandi's review of the layouts.
- **PDF print styling** (Brandi's mock: title, framed grid, binder tab,
  footer).

## Deadlines

| Date | What |
|---|---|
| **2026-12-11** | Malawi kickoff (demo boards ready, build 16) |
| **2027-02-10** | gpt-image-2 shuts off. TestFlight is on sunburst (build 16); the App Store build (9) is not |
| **April 2027** | Uploads must be built with the iOS 27 SDK (Xcode 27); ITMS-90725 warning on build 11 |
| next model deprecation | Tuning round: the sentence prompt and evals move from "child" to the new term |

## Later, not time-bound

- **Android or a web player** for Fire tablets. The player is far cheaper.
- **BlasterAI 40** by a transform from the 60, and **BlasterAI On the Go** for
  iPhone (20 cells).
- **A template picks the grid and the bar placement**, including left and right
  columns.
- **Grammar** (with clinical guidance): prefixes, word endings, the inflection
  bubble.
- **Level map with Brandi**, over the new board.
- **Voice selection guide** on the site.
- **OBZ import, maybe.**
- **Small PRs:** drop runtime tone chaining; scene word-sense hints ("shears" →
  scissors); remove promoted-tile leftovers; rebuild the header image.
