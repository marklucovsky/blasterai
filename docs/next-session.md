<!-- SPDX-License-Identifier: Apache-2.0 -->
# Handoff: the end of session 21 and what comes next

Rewritten 2026-12-02 at the close of session 21. It replaces the session 20
handoff, which is in git history. **Next: session 22.** Read this first. The
plan is rough: revisit it at the start of each session.

## Where things stand

Session 21 was the art model. It ended with build 15. Worktree
`art-model-2d1665`.

| PR | What |
|---|---|
| #207 | Tile art on `gpt-image-2.6-sunburst`, one model for every job; opaque background everywhere, TileCutout kept; build bumped to 14 |
| #208 | Folder tiles for the keyboard pages: ABC 123, 123, calculator |
| #209 | Offline art tools: the Luna skin check, a 90% fit for new Classic art |
| #210 | Word pass 2: Feelings and Social as rows of families, each row's folder in column 10; 21 words, 9 folders (Hello & Bye, Reactions, Manners, …), art in all five styles |

- **Build 15 (1.0.0)** was uploaded 2026-12-02, tagged `v1.0.0-15` at
  `556a78b2`. Mark checked it on iPad and iPhone and rolled it to external
  TestFlight. Tester text and PDF are on the Desktop
  (`what-to-test-build15.txt`, `BlasterAI-TestFlight-build15.pdf`).
- **Build 14 was expired.** It was cut from a local main that hadn't pulled
  #209 and #210. Its tag `v1.0.0-14` (`0922ebff`) stays, as the record of what
  was uploaded. **Before `release.py`:** `git -C ~/src/blasterai pull
  --ff-only`, then compare `git rev-parse HEAD` with `git rev-parse
  origin/main` hash by hash.
- **Pictures draw about twice as fast** on sunburst: about 15 s, against 26 s
  on gpt-image-2. gpt-image-2 stays allowed on the keys while build 13
  devices are out there.
- **App Store:** 1.0.0 (build 9) is approved and waiting for manual release.
  Build 13 was never submitted. **Build 9 draws on gpt-image-2**, so if it is
  ever released as it is, adding art breaks on 2027-02-10. The plan stands:
  reject the pending release, attach build 15 (or the next) once externals
  look good, resubmit, and stay on version 1.0.0 with only the build number
  moving.
- **Site:** the keyboard guide has "Keyboards on the board": `sys:keyboard`,
  `sys:keyboard_abc`, `sys:numbers` and `sys:calculator` in any cell
  (`blasterai-site` `0a434f9`).
- `tools/audit_art_coverage.py` is clean; it now skips the letters and numbers
  drawn in code.

## Carried forward

- ~~First PR: bump the build to 16.~~ Done in session 22's stage 2 PR.
- **App Review:** reject build 9's pending release and submit a sunburst build
  (above). Mark's call when.
- **Keyboard follow-ups, from use:**
  - Aubrey and Brandi on the keyboards, the `?` helper and the calculator.
  - The helper's pacing on a device (it waits for the voice, then 0.35 s).
  - Prediction learns new words only when a letter keyboard reopens.
  - Brandi's board import: confirm her Keyboard cell links `sys:keyboard`, so
    the rail shows Calculator.
- **The phone's iOS-keyboard path:** decide after phone feedback whether the
  portrait layouts in #204 made it unnecessary.
- **Still open:**
  - SDK 27 by April 2027 (below).
  - The App Store listing: fold the draft into `docs/app-store-listing.md`,
    with the 1.4.1 disclaimer and the 2.3.6 dispute.
  - The Beta App Description still says "for non-verbal children": Mark's call.
  - `nav-home.jpg` in the site guides shows the old board.
  - The phone's bottom navigation bar waits for tester feedback.
  - Ideas: add a folder while editing (Avaz-style); an edited page that still
    takes non-colliding updates.

## Session 22: localization, image styles, and voice — before the Malawi kickoff

**PR map (agreed 2026-12-03, worktree `malawi-prep-48ea58`).** Each stage opens
in plan mode with FANG (framing, assumptions, non-goals, goals) agreed before the
solution, and each PR ships a technical document. Live map and comments:
https://claude.ai/artifact/Ra7i8fJ9Hc31BsrvUPSnYd

| Stage | Document | State |
|---|---|---|
| 2. Localized tile art + BlasterAI Stories + build 16 | `docs/design-localized-image-sets.md`, `docs/guides/localizing-tile-art.md`, `/stories/` on the site | done (#212) |
| 3. Malawi probe sample (Mark's key) | `docs/imageset-malawi-log.md` | done |
| 4. Word naming (#167) + localization decision + localization kit | `docs/localization-impact.md` | next |
| 5. Recorded audio per tile: design | `docs/design-recorded-audio.md` | designed + pipeline (this PR); build with stage 6 |
| 6. TTS beyond the system voices: Chichewa TTS for bulk clips | `docs/research/tts-chichewa.md` | built 2026-12-05: MMS clips + playback (#219) |
| 7. Pictures per look (`ny-MW` → `MW`): retire the `ny-<word>` forks; word pass 3 (mango, tea) | `docs/design-language-art.md` | merged #220 |
| 8. Looks per page and per cell (cell → page → board, topics bring theirs, `JP-HKD` → `JP`), Use Existing Art by look | `docs/design-language-art.md` § Stage 8 | merged #221 |
| Cleanup: board editor full screen from Settings, import sheet shows language/pictures and warns on stale files, ja strings | `docs/s22-cleanup.md` | built 2026-12-07 (PR) |

The original list, kept for its detail:

**Malawi kickoff: 2026-12-11.** Nine days from the end of session 21, so in
this order, and stop where the kickoff needs us to:

1. **How to build and ship an image style.** A guide for a collaborator who
   isn't us — the style prompt, the reference pack, generation on sunburst,
   audit, optimize, sync, ship — with Malawi (a P3D derivative with a Malawian
   look) as the worked case. The kickoff needs this most.
2. **Localization impact.** App, vocabulary and shared boards across
   languages. `TileModel.key` stays language-neutral; settle word naming
   (#167) first. Outcome: an updated `docs/localization-impact.md` and a
   decision.
3. **Recorded audio per tile: the design.** For GLP phrases, Malawi,
   languages with no TTS, and the phonics keys IPA couldn't voice. Audio sits
   on the tile as a CloudKit asset: a schema change, deployed to Production
   first, so the build is its own PR after the kickoff.
4. **TTS beyond the system voices**, for languages and sounds they do badly.
   First candidate: **Say It** (Tibo Charroppin, github.com/callebtc), open
   speech models on Apple silicon through MLX Audio, MIT, no cloud; claims
   141× real time and 119 ms to first audio. Check: does it run on iPhone and
   iPad, the model size in the bundle, languages (Chichewa), and quality on
   single words and phonics sounds.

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
- **The Malawi image set** itself, driven by the session 22 guide (it may
  start earlier, with the kickoff).
- **Keyboard tier 2:** phonics pages (with recorded audio), enlarge keys on
  selection, next-word prediction, Brandi's review of the layouts.
- **PDF print styling** (Brandi's mock: title, framed grid, binder tab,
  footer).

## Deadlines

| Date | What |
|---|---|
| **2026-12-11** | Malawi kickoff |
| **2027-02-10** | gpt-image-2 shuts off. TestFlight is on sunburst (build 15); the App Store build (9) is not |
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
