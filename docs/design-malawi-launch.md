# L4 — The Malawi launch: principles and the kit review loop

Session 23, Track L. This doc follows the Malawi kickoff (2026-12-11) and builds on L3's kit
(`docs/design-localization-packs.md`).

## Framing

The kickoff changed who does the work, not what a kit carries.

- **The in-country team has no modern tech.** At best there may be an iPad. They do have web
  access and email.
- **Most access is on paper.** These are very low-tech schools. Picture the one small, underfunded
  school where a region's non-verbal autistic children are all placed. Paper is the answer,
  then possibly a web projection of a board.
- **We do the legwork for launch.** We create and deploy the kit: pictures, labels and sounds.
- **The local team approves everything,** through a simple web tool, from the first description
  of how the pictures should look to the last sound.
- **Then they become self-sufficient.**

## Three surfaces, one source

| Surface | What it is | Status |
|---|---|---|
| Paper | `BoardPDFRenderer`; kit labels print since L3 | Ships |
| Web player | `player.blasterai.app?board=<slug>`, which only plays: no stats, no editing, no AI | P1, next stage |
| iPad | Blaster | Ships |

The source is the look, the kit and its boards, in the private kit repo
(`marklucovsky/blasterai-kits`).

## Phases

| Phase | Who builds | The team's part | What schools get |
|---|---|---|---|
| Launch | Us, in Blaster and the kit repo | Review on the web, whenever they can | Paper and the web player |
| Hand-off, no iPad | — | Self-sufficient in Cboard or CoughDrop | The OBZ export, which carries kit labels since L3. **Our responsibility ends at the OBZ.** |
| Hand-off, with an iPad | The team, in Blaster | Blaster stays the source of truth | Paper, the player and Blaster |

In the short term **we act as the team with the resources**. At hand-off we cut them loose with an
OBZ, unless they have an iPad. An in-country iPad would be huge.

## The kit repo starts at inception

A kit is the end of a long chain: an outsider's first guess at how Malawi should look, trial
rounds that showed what the guess got wrong, a description dialed in round by round, tiles with
instructions of their own, then pictures, labels and sounds. The team should be able to judge
every link, and see how each one came to be. So the kit repo holds all of it:

```
looks/MW/look.json        the description, in the parts a reviewer judges: where, people and skin,
                          hair, clothes, homes, the ground outdoors, food, how people are shown,
                          plus Classic's own line; each base's style text; reference packs; history
looks/MW/subjects.json    the 85 tiles with instructions of their own
looks/MW/spec.md          the first spec, with the questions for the team
looks/MW/rounds/round-N/  each drawing round: notes, the description and subjects it used,
                          its words, run.json (model, reference pack, cost, commands), composites
kits/ny-MW/               the kit: kit.json, labels, Playful 3D and Classic pictures, clips
boards/                   the boards the review navigates by; boards/source/ is BlasterAI 60
changes/<slug>.json       one manifest per change
reviews/<kit>/<version>/  one file per reviewer send
```

The description's parts join back, in order and ahead of the base style's own text, into exactly
what a drawing round sends (`kit_review.style_text`). Splitting it costs nothing in fidelity and
lets a reviewer say "the clothes are wrong" without rewriting a paragraph.

**The history is backfilled** (`tools/backfill_malawi.py`) from session 22: every version of the
description, every subjects file, each round's words, models, reference packs and costs,
recovered from that session's transcripts, with the narrative from `docs/imageset-malawi-log.md`
and the pictures, labels and clips from the app repo at each commit. It replays as 11 dated
changes, from the first guess (2026-12-03) to the kit (2026-12-15) and the review site, through
the same path as any later change. The kit built from the replayed repo is byte-identical to the
one built from today's sources. What could not be recovered (the reference pack pictures, the
default subject lines of words without their own, round 1's single tiles) is listed in
`looks/MW/rounds/gaps.md` rather than reconstructed.

## Two kinds of pull request

```
            change PRs (us)                                 review PRs (the team)
tools/send_kit_change.py ──▶ change/<slug> ──┐   ┌── review/<kit>-<v> ◀── /api/submit ◀── reviewer
  (a description edit, a drawing round,      │   │    (one PR per round;       (review.blasterai.app)
   labels, sounds + changes/<slug>.json)     ▼   ▼     a commit per send)
                                     pr.yml: check, load reviews, build,
                                     publish a preview round, comment the link
                                                  │
                                       Mark reads the diff, merges
                                                  │
                                     main.yml: next version, build, publish the
                                     round on review.blasterai.app, release the kit
```

**Change pull requests come from us**, sent by `tools/send_kit_change.py`. A change spec names
content (copied from the app repo as it was at a commit, or from a file, or written inline) and
what it is. The sender puts it on a branch `change/<slug>`, commits it with the date it
happened, and writes the manifest twice: as `changes/<slug>.json`, and as a fenced JSON block in
the pull request body, after a `<!-- kit-change -->` marker, so either side can read it. The
manifest carries:

- `kind`: look-spec, round, labels, sounds, kit or tooling;
- `summary`, `date`, `appCommit`, and the files it touched;
- for a drawing round, `model`, `tiles`, `cost` and `lessons`;
- `missing`: anything known to be lost;
- `affects`: which review parts it reopens.

Pushing and opening the pull request ask first. `--local-merge` replays a batch into a local
checkout with no remote, which is how the backfill was checked.

**Review pull requests come from the team**, through the review page, as before.

**The receiving side is automated** (`.github/workflows/` in the kit repo). The workflows run the
app repo's tools at a pinned commit (repo variable `APP_REF`), so the tools live in one place.

- **Every pull request** (`pr.yml`):
  - a review branch is first brought up to date with main;
  - the manifests are checked (`send_kit_change.py --check`) and the submit function's tests run;
  - on a review branch, the answers are loaded into the sources (`apply_review.py`) and committed
    to the same branch (`[skip ci]`), so the diff Mark reads is the change itself;
  - each kit is built and its round published to a Cloudflare Pages preview;
  - the pull request gets one status comment: the **work order** and the preview link.
- **The label `redraw`** (`redraw.yml`): see "Redraws" below.
- **A merge to main** (`main.yml`) republishes each kit's working round on
  `review.blasterai.app`. It makes no new version and no release.
- **A kit is built on demand** (`build-kit.yml`, run from the Actions tab):
  - `internal`: a GitHub pre-release, `<id>-<version>-test.<n>`, for trying on a device; the
    working version stays;
  - `release`: the release `<id>-<version>`, then kit.json moves to the next version, which opens
    the next round.

  Several pull requests, and several redraw rounds for one picture, can land before a kit is
  built.

## Redraws

A review pull request is a work order. When CI loads the answers it comments what they ask for
(`tools/redraw_kit.py --plan`):

- the pictures to redraw, by look, each with why (flagged, or drawn under a description that has
  since changed) and the reviewers' notes;
- the estimate: tiles, dollars (≈ $0.054 a tile, Sunburst at medium) and minutes;
- instructions or description parts that were flagged without a rewrite, which wait for one.

Mark approves by adding the label **`redraw`**. `redraw.yml` then:

1. draws the order on that kit's own OpenAI key (Actions secret `OPENAI_API_KEY_<KIT>`, e.g.
   `OPENAI_API_KEY_NY_MW`), refusing anything estimated above the kit's `maxUsd.redraw`
   (default $5);
2. commits the pictures, the round's record and a change manifest to the same branch;
3. refreshes the preview and comments what it actually cost;
4. takes the label off, so adding it again draws whatever is still flagged.

A picture is drawn the way the look's rounds were (`tools/generate_by_reference.py`): its prompt,
the tile's instruction (the look's `subjects.json`, else the base's default), the reviewers' notes
added as "A reviewer asked for this change: …", and the style text sent before (the look's
description for that base, then the base's own style). The model sees the base's reference pack,
`looks/<id>/packs/<base>/`. The packs were not kept from the original rounds, so they were rebuilt
from the kit's own pictures of the same anchor words. Each run leaves
`looks/<id>/rounds/round-N/run.json`, with every prompt, the tokens and the cost, and a manifest in
`changes/`. The new picture's hash differs from the flagged one, so it is open for review again.

Merging the pull request accepts the answers and the new pictures together.

## What a reviewer sees

A reviewer gets one link, once: `https://review.blasterai.app/#t=<token>`. The page keeps the token
in that browser and drops it from the address, so their bookmark is the bare site. It opens the
current round, fills in their name, and a banner leads to each open review pull request's preview.

The site is a workbench:

- **Start:**
  - the kit's hero (`hero.jpg`, else a mosaic of its pictures), its goal (`goal` in kit.json) and
    its version;
  - the scope: Look, Boards, Words, Sounds, Controls (the app's own screens in the language: not
    started for Chichewa);
  - progress bars for each, split into approved, to check, flagged and open;
  - the history, by week, each change linked to its pull request.
- **Look:**
  - the look's notes, collapsible;
  - the two base sets, Playful 3D and Classic, each with examples and counts (needed, drawn,
    approved, flagged, redrawn);
  - the description: whether it is locked (every part approved), then each part with its status
    colour and how many pictures were drawn under it.
- **Boards:** a page drawn as the child sees it, with "Open this page in Pictures".
- **Pictures:**
  - every word in one table: the word, BlasterAI's own picture (optional), Playful 3D, Classic,
    the Chichewa word and the sound;
  - each cell carries its status and takes OK, and Flag opens the card;
  - **Approve all** works per row, and **Approve all shown** approves everything the filters show;
  - filters: still to check, changed this week, fixed or redrawn and waiting, flagged, has the
    look, needs the look, has a sound, on no board, my answers, by board page, by base set, and a
    search.

A word's card has the English word, the Chichewa word and what it says, the instruction it was
drawn from, and **Approve all**, which approves every part as it stands. Below that is one row per
part, each with its own status and **OK** or **Flag**:

- **each look's picture**, Playful 3D and Classic, judged separately, since looks are developed
  separately. A picture's flag takes a note, and "The same in every look" puts that flag on every
  look's picture (a wrong expression, say);
- **the word**: a flag can carry the word as it should be written, and how it is said;
- **the sound**;
- for a word with no Malawi picture, **does it need one?**

A flag with a rewritten word or instruction is a correction. Any other flag is a request, carried
by its note.

A word with no Chichewa label yet shows "(no word yet)", and a flag with the word typed in is how
the team supplies it. The card ends with the word's history: each drawing, each reviewer's answer and each change,
newest first, linked to the pull request it came in by. The
filter (still to check, everything, my answers) works in every view. Answers stay in the browser
until **Send**. Sending again is safe, because a reviewer's newest send wins, part by part.

The page's text is in English. Chichewa is an open question below.

## How answers become the next kit

- **Approvals are bound to content.** `tools/kit_review.py` hashes each part: each look's picture,
  the label with its "says", the clip's bytes, a part of the description, a tile's instruction.
  An approval records the hash the reviewer saw. A part that changes afterwards is open again.
- **Where each part stands** is kept in `kits/<id>/review-state.json` and, for the look, in
  `looks/<id>/review-state.json`. The statuses are:
  - `approved`;
  - `rejected`, which means new work is needed;
  - `fixed`, which means the correction is in the source and waits for an approval;
  - `redraw`, a picture drawn under a description that has since been fixed.

  A flag is `rejected` with its note, unless it carries a changed word or text, which is `fixed`.
  A flagged picture that has been drawn again is open.
- **Several reviewers.** One rejection outweighs approvals. Two different fixes for the same part
  are a conflict: it is reported and not applied.
- **`tools/apply_review.py`**:
  - writes a word fix into the one labels.csv row that holds the word, found by the word its cells
    hold, so a swap like `pizza → ny:nsima` is found and only that line changes;
  - writes a description fix into its part of `look.json`, moving the description to its next
    version with a line in its history, and an instruction fix into `subjects.json`;
  - marks the pictures drawn under a fixed description in `looks/<id>/redraw.json`, bound to each
    picture's hash, so a picture reads `redraw` until it is drawn again and then is open for a
    fresh look. An instruction fix marks that tile's pictures; a description fix marks the
    pictures of its base (Classic's own line, only Classic), or every picture (narrowing that to
    the pictures a part touches is an open question);
  - lists the flagged pictures. Drawing them is `redraw_kit.py`'s job, on Mark's label.
- **Reviewed.** `build_kit.py` sets `reviewed: true` once every part of every word is approved as
  it stands. The app already shows that flag.

## Hosting and secrets

The page is static, with one Pages Function (`review/functions/api/submit.js`), on the Cloudflare
Pages project `blasterai-review` at `review.blasterai.app`.

- **Rounds are deployed, not committed.** A round is about 10 MB of JPEG and m4a. On a Mac,
  `publish_review.py` converts with `sips`; in CI, with Pillow and pillow-heif.
- **Secrets on the Pages project:**
  - `GITHUB_TOKEN`: fine-grained, scoped to the kit repo only, with Contents and Pull requests
    write.
  - `REVIEW_TOKENS`: one token per reviewer. Removing one closes that link.
- **Secrets in the kit repo's Actions:** `CLOUDFLARE_API_TOKEN` (Cloudflare Pages edit) and
  `CLOUDFLARE_ACCOUNT_ID`, for previews and deploys; one `OPENAI_API_KEY_<KIT>` per kit, for
  redraws and machine translation. There is no shared key: a kit without one draws nothing.
- **What the function keeps.** It keeps only what the loader reads: verdict, hash, note, label,
  says and a description's text, with length caps, for word keys and `look:` and `subject:` keys.
  It refuses anything without a valid token.
- **No child data** goes anywhere in this loop.

## Decisions

Mark, 2026-12-15:

- The tooling is a web front end for direct approval and feedback. It is asynchronous, and Mark
  runs the load from his account.
- Feedback lands as a pull request against the kit development branch.
- The kit sources and reviews live in a **private** repo, because reviewers' names and notes
  would otherwise be public in the app repo.
- For schools, the investment is a play-only web player (P1).

Mark, 2026-12-17, after the first real review:

- One approve on a card covers all of it; a flag is per part, and each look's picture is its own
  part, with a way to flag every look at once.
- A review pull request says what acting on it costs, and the approval is a label on it.
- Redraws run in GitHub Actions on a separate, capped OpenAI key, and land on the same pull
  request.
- Building a kit is a separate step, internal or release, so several pull requests can land first.

Mark, 2026-12-16:

- The review starts at inception: the look's dimensions, the first spec and the dialed-in
  description are reviewable, and the kit repo carries that history, backfilled.
- Boards first, then search, is how reviewers navigate.
- Our changes reach the kit repo as pull requests the other side can process automatically.
- The backfill needs every description, prompt and special subject, not exact replay.

## Not in L4

- **The web player** (P1).
- **Chichewa app strings.** Without an iPad there are no caregiver screens.
- **Replacing the MMS voice and in-app recording** (A2). New recordings can enter the loop as
  sounds to review.
- **Paper styling.**
- **Reading a board from a spreadsheet in the kit repo.** A spreadsheet board is imported in the
  app, exported, and sent as a change.

## Open questions

- Do any reviewers need the review page itself in Chichewa?
- Should a fix to a people part of the description mark only pictures with people for redraw,
  and homes, ground and food only the pictures that show them?
- **The demo copies.** `tools/localization/ny-demo` and `brandis-board` stay as the public demo
  snapshot. From now on the kit repo is the source of the ny-MW kit.

## Tools and tests

- **App repo, `tools/`, each with `--self-test`:**
  - `kit_review.py` (shared: hashes, statuses, look items, board outlines, style text);
  - `send_kit_change.py`: validation, dated commits, copies from a commit, merges, manifests,
    refusing an empty or dirty change, `--check`;
  - `backfill_malawi.py`: the description split, and that the parts join back to what was sent;
  - `publish_review.py`, `apply_review.py` (look fixes, conflicts, redraw marks, per-look parts,
    flags), `build_kit.py`;
  - `redraw_kit.py`: the work order, the exact prompt, the cap, the picture written to the right
    look, the round's record and manifest, against a fake API.
- **Kit repo:** `node --test "review-tests/*.test.mjs"` runs the submit function against a fake GitHub:
  two sends making two commits and one PR, a bad key refused, fields outside the format dropped,
  look items kept, per-look pictures and flags.
- **Checked by hand:**
  - the backfill replayed into an empty repo: 11 dated changes, every manifest valid, and a kit
    byte-identical to today's;
  - a round published from it and driven in a browser: a board page, a word card, the Look view;
  - a send with a word fix, a picture reject and a description fix, loaded on a clone: one
    labels.csv line, description version 5 with its history line, the pictures marked for redraw.
  - the redraw prompt built from the replayed look: its style text is identical to what round 5
    sent for Classic.
