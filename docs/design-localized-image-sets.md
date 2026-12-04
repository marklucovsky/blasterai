<!-- SPDX-License-Identifier: Apache-2.0 -->
# Localized image sets: design

Agreed 2026-12-03, session 22, ahead of the Malawi kickoff (2026-12-11).

**What this is.** This is the design record. The how-to for the person doing the work is [`guides/localizing-tile-art.md`](guides/localizing-tile-art.md). Stage 4's localization kit builds on this.

**Decision in one line.** A localized image set is a base set plus a chosen subset of its tiles redrawn, with the rest of the base cloned in. It is built with our tools in the driver's own GitHub copy of this repo (a fork), and sent back as a pull request. It needs no app code.

---

## F — Framing the problem

A board should look like its user's world. Today only we can make tile art that does, and only from inside this repo.

- **The need is now.**
  - Brandi's Malawi team kicks off 2026-12-11. They need Malawian people, dress, food and homes on the tiles.
  - A family in Japan is on build 15 in English. Japan is the likely next case: food, home and school objects drawn as they look there.
- **What a localized image set is.** It is a base set plus a chosen subset of its tiles redrawn, with the rest of the base cloned in as backfill.
  - The base is any shipped set: Classic, Playful 3D or High Contrast.
  - The subset has two kinds of tile:
    - Tiles with people. A script finds these: the skin check marks 519 of Classic's tiles.
    - Cultural items the local team picks, such as breakfast, lunch, dinner, house, school, clothing, foods and places. Only people can find these.
- **The old guide didn't get anyone there.**
  - `commissioning-a-tile-style` was stale after session 21.
  - It covered a whole new style, not a base plus a redrawn subset.
  - It assumed the reader already knew the repo.
- **The code backfills from Classic, not from the base.**
  - When a set lacks a tile, the app falls back to `ImageSetID.universalBackfill`, which is Classic. This is hard-wired in `TileImageResolver`.
  - So a set built on P3D that redrew only its people would show Classic everywhere else, unless the full base is cloned into it.
- **Where the work happens was unsettled:** our repo through a pull request, or a separate app built from a copy of our code.

## A — Assumptions (taken as true without proof)

1. **One model, for now.** `gpt-image-2.6-sunburst` draws everything. It will have a shutoff date too ([model shutdown](#model-shutdown)).
2. **A reference pack of four tiles carries a style; the style prompt alone does not.** We learned this on gpt-image-2, and it held on sunburst.
3. **Cost has two parts.**
   - **The run** costs about $0.054 and 15 s per tile at medium (`docs/eval/image-model-switch.md`). Redrawing 519 tiles with people comes to about $28. The cost of a run is known once the prompt is settled.
   - **Startup** is the probe rounds before the driver trusts the prompt, and it has no fixed limit. Our estimate: $10–25 is typical, and spending past about $50 usually means the spec needs rethinking. The driver uses that as their own guard rail. Spending more on purpose, to iterate, is fine.
4. **A Mac.** HEIC is encoded with `sips`, and the app builds in Xcode.
5. **The driver brings their own OpenAI account and key.** Ours are not shared.
6. **The reader is technically competent but new to our tools.** They work with Claude Code: they decide and approve, and it does the mechanical steps.
7. **Local people judge fit.** Native speakers, clinicians and teachers decide whether a tile is right. Scripts catch only mechanical faults.
8. **Keys.**
   - Shared words keep their language-neutral key, so a localized tile has the same key as the base tile it replaces.
   - Words that exist only in one locale will come, with no English word to key them on. See [locale-only words](#locale-only-words).
9. **A cloned backfill is enough.** The skin-tone sets already work this way: each is a complete clone, not an overlay.
10. **Art that lands in this repo is Apache-2.0**, with the rest of the repo.

## N — Non-goals (of this design, not of the product)

- **Installing an image set from outside the app** (download, package, installer). The product may want it. A team that never sends a pull request might hand us a localization kit, and we might accept it. This design doesn't cover it because the kit isn't designed yet; stage 4 starts on that.
- App code that backfills from a base set instead of Classic.
- Shooting the Malawi set itself (stage 3).
- Translated labels, recorded audio, and speech in other languages (stages 4–6).
- Windows, Linux and Android.
- An App Store release of a separate app under someone else's name. Route B is named, not supported.

## G — Goals

1. **Start to finish for a novice, in under a week.** Someone serious who can make decisions for their team goes from nothing to a reviewed set running on their own device in under a week, once the prerequisites are in place. The guide gives times per step.
2. **Every prerequisite, and one check for all of them:** `tools/check_prereqs.py`.
3. **Works for any base and any subset.** The people subset comes from the skin check; the cultural subset is picked by people. Review is against the base.
4. **Both routes written down, with one recommended.**
5. **Approximate cost and time before any spend.**
6. **A worked example,** for a made-up place (Red Valley, on Mars) with a real probe round, so the public guide guesses at no real culture. Malawi's own record lives with stage 3.
7. **Stories at `/stories/` on the site,** with a first post.
8. **Build 16 ships in the same pull request.**
9. **A plan for model shutdown,** with who does what.
10. **A key convention for locale-only words.**
11. **The guide is written as a conversation:** for each step, what the driver says to Claude, then the commands Claude runs, with the whole build as one conversation in an appendix.

---

## Decisions

### A derived set is a full clone

`tools/derive_set.py --base <base> --set <name>` sets up a derived set:

- It copies the base's masters into `tools/tile_sets/<name>/`, as an APFS clone that takes no extra disk until a tile is redrawn.
- It copies the base's provenance file and reference pack.
- It seeds the style prompt from the base's.
- It adds the `.gitattributes` LFS line.
- It records the set in `tools/tile_sets/derived_sets.json`.

The pipeline tools read that registry through `tools/derived_sets.py`, so a derived set needs no hand edits to their tables:

| Tool | What it takes from the registry |
|---|---|
| `sync_to_app`, `check_tileset_drift` | Its bundle prefix |
| `generate_by_reference` | Its base's default quality, and whether to strip Playful 3D's clay words |
| `tile_fit`, `optimize_tiles` | Whether it is fitted and cut, as its base is |

Only one step is left by hand: the app's `ImageSetCatalog.system` entry. `derive_set.py` prints it, including `cutsArt` or `tileLayout` when the base is Classic or High Contrast.

*Rejected:* a `base` field on `ImageSetDescriptor` that the resolver falls back to. It is cleaner per byte. But it means changes at about eight call sites that hard-wire `universalBackfill`, plus a new kind of set whose completeness depends on another set. Cloning is what the tone sets already do. Revisit if derived sets multiply.

### Choosing the subset is a page, in passes

`tools/select_tiles.py --set <name>` opens every base tile in a grid. It has three ways to choose:

- **"Select all with people"**, from the skin check;
- **select or clear everything visible**, under the class filter and search;
- **a click on a tile**, to toggle it.

The person running the work can take as many passes as they like, typically people first, then culture with the local team, then a trim:

- **Export** downloads `<name>_redraw.json`. It records each key, why it was chosen (people or picked), and in which pass.
- **`--import`** writes that file next to the set, plus `<name>_redraw.txt` for the draw and review tools.
- **The page reopens from the last import.**

The skin check is per base: `build_tone_variants.py --classify --source <base>`, which costs about $0.45 of gpt-6-luna calls. Until a base has its own, the page uses Classic's. The keys are the same, so it is a fair first guess.

### Culture tiles get their own subjects

A cultural tile usually needs new words, not just a new look. "Breakfast" drawn from our subject is cereal; the local team says what breakfast is there. Those subjects live in `tools/tile_sets/<name>_subjects.json`, written with the local team. They are passed to `generate_by_reference.py --subjects-file`. `promote_candidates.py --subjects-file` records them in the set's provenance, so a later redraw uses the same words. The look of everything else (people, clothing) comes from the set's style prompt and reference pack.

### Route A: a pull request from a fork (recommended)

The driver makes their own copy of the repo on GitHub (a fork), clones it to their Mac, does the work there, and opens a pull request carrying:

- the masters (in LFS, on their account's quota);
- the shipped HEIC files;
- the style prompt, reference pack, subjects file, registry entry and catalog entry, with `isShippable: false`.

We review it, merge it, and the set ships in our next build. Art in this repo is Apache-2.0.

### Route B: a separate app

It needs its own bundle id, team, iCloud container, App Store record and review. It means merging our updates by hand and handling model shutdowns itself. **We go no further on route B until one of two things happens:** the localization kit is designed (stage 4), which may make a separate app unnecessary, or we take up building an alternate app from our code as its own topic.

### Running on the driver's own iPad

To run on a device, the driver sets their own team and bundle id in Xcode, and removes the iCloud capability or points it at their own container. All of this is local and never committed. The simulator needs none of it.

### Variants

A localized set has no variants. A variant is any per-user axis, not only skin tone. We've talked about High Contrast accent colours, for example. Variants stay a general mechanism (`variantIndex`, `TileStyle`) that any set may add later. *Open:* does a Malawi team want a range of skin tones, or one?

### Locale-only words

*Proposal, for stage 4 to settle:*

- A word that exists only in one locale is keyed with its BCP 47 language code, the way links use `sys:`. Chichewa *nsima* becomes `ny:nsima`, and a Japanese-only word gets `ja:…`.
- A colon can't be in an image file name (`{prefix}_{key}.heic`) or an asset name. So on disk the key is written with `_`: `ny_nsima`.
- Until the app knows these keys, a locale-only word is added to a board the way any caregiver's word is.

### Model shutdown

When OpenAI announces a shutoff date for the drawing model:

- **Upstream (us):**
  - `tools/audit_openai_models.py` and the deprecation notices raise it.
  - We run a bake-off of candidate models. `docs/eval/image-model-switch.md` is the template.
  - We switch the model id in the tools and in the app (`ModelID.image`).
  - We check that each reference pack still holds its style.
  - We ship a build before the shutoff.
- **The owner of a localized set:**
  - Art already drawn is just files and never breaks. Only new words depend on the model: in the tools, and in the app's "draw with AI".
  - They re-run their probe on the new model, approve or redo their reference pack, and send it upstream.
- **History:** gpt-image-1 (shut off 2026-10-23) forced a full re-shoot. gpt-image-2 (shuts off 2027-02-10) did not, because the reference packs carried the styles across.

## Deferred

- The localization kit: labels, image set, audio and scene as one package, and installing it (stage 4).
- A base-set fallback in the resolver.
- Route B in detail.
- Variants on a localized set.
- App support for `ny:`-style keys.
