# CloudKit schema checklist

**Run this on an iCloud-enabled device before any promotion**, and confirm the
Development schema is complete before opening
`docs/cloudkit-promotion-runbook.md`.

## Why

CloudKit's Development schema is built from what the app has actually
**written**, not from what it declares. `SchemaVersions.swift` states the cost:

> a field that never appeared in Development does not exist after promotion

Production is read-only after promotion, so **the first device to write an
unmaterialized record type or field fails to sync — permanently, for everyone.**

This is not hypothetical. A real device on iCloud showed **four of eight** record
types on 2026-09-05, because nothing on it had yet logged an utterance, cached a
sentence, recorded a script or received a pack. `retiredReason` is the same trap
one level down: a *field* absent from the dev schema purely because nothing had
been auto-hidden yet.

## The fast path

**Admin → Device → CloudKit Schema → "Populate CloudKit Schema"** (DEBUG builds).

It writes and then modifies one row of every synced model, then deletes the
rows. The schema survives the cleanup — CloudKit keeps a record type and its
fields once they have been written. `SchemaVersionTests.everySyncedModelIsExercised`
fails if a synced model is ever added without being exercised, so the button
cannot silently fall behind the schema.

Give sync a minute, then verify below.

## The manual path

Use this when you want the schema populated by *real* use rather than by a
probe — which is the more honest test, since it also exercises the code paths
that do the writing.

**Preconditions**

- [ ] A real device (or simulator) signed into iCloud
- [ ] **Admin → Device → Storage → iCloud Sync = ON**, then **relaunch**
      (DEBUG registers it OFF, and the container is rebuilt at launch)
- [ ] An OpenAI key set, or the Mock provider selected

**Actions, and the record type each one materializes**

| # | Action | Record type |
|---|---|---|
| 1 | Launch and let bootstrap run | `CD_TileModel`, `CD_BlasterScene`, `CD_ChildProfile` |
| 2 | Tap tiles and generate a sentence | `CD_SentenceCache` |
| 3 | Let that sentence be spoken / finalized | `CD_LoggedUtterance` |
| 4 | Add a word with AI art, **or** Tile Settings → Regenerate | `CD_TileArtVariant` |
| 5 | Admin → TileScript → record a script and save | `CD_RecordedScript` |
| 6 | Page editor → Share → **Blaster Pack**, save the `.blasterpack`, then open it to import | `CD_ReceivedPack` |

Notes on the two that are easy to get wrong:

- **Step 6 must be a *page* share.** A *scene* share produces `.blasterscene`,
  which goes through `SceneImporter` and never touches `ReceivedPack`. The
  bundled `pack_*.json` files don't count either — those load as vocabulary at
  bootstrap.
- **Step 3 is a separate write from step 2.** Generating caches the sentence;
  finalizing logs the utterance. A generation that is never spoken leaves
  `CD_LoggedUtterance` unmaterialized.

## Verify

CloudKit Console → the container → **Development** → Record Types. Expect
**eight** `CD_` types plus `Users`:

- [ ] `CD_BlasterScene`
- [ ] `CD_ChildProfile`
- [ ] `CD_LoggedUtterance`
- [ ] `CD_ReceivedPack`
- [ ] `CD_RecordedScript`
- [ ] `CD_SentenceCache`
- [ ] `CD_TileArtVariant`
- [ ] `CD_TileModel`

Then spot-check fields, which is where the subtler failure hides. Every stored
property of a synced model should appear as `CD_<name>`; the ones worth checking
by name are the ones nothing writes in ordinary use:

- [ ] `CD_TileModel.CD_partOfSpeechRaw` — schema insurance, ships empty
- [ ] `CD_TileModel.CD_retiredReason` — only set on an automatic hide
- [ ] `CD_ChildProfile.CD_brownsStageRaw`, `CD_languageRaw` — S3 3A insurance
- [x] `CD_BlasterScene.CD_designedFor` — added after promotion (session 8);
      empty on any scene without a declared grid. Deployed to Production
      2026-10-06.
- [x] `CD_BlasterScene.CD_revealLevelCount`, `CD_revealLevel` — graded
      reveal (session 11). 0 on any scene without levels; `revealLevel` is the
      board's current level and changes with ordinary use. Deployed to
      Production 2026-10-19, before build 8.
- [x] `CD_ChildProfile.CD_linkColorModeRaw` — added after promotion
      (2026-09-27). **Shipped in build 4 before it was deployed**, so child
      profile sync failed in Production until 2026-10-06, when it was deployed.
- [ ] `CD_ChildProfile.CD_aiModeRaw`, `CD_trayPicturesRaw` — added after
      promotion (2026-11-15, session 19): a profile's AI / sentences choice and
      its message-box pictures. **Deploy to Production before build 11 is
      uploaded**, or profile sync fails the way `linkColorModeRaw` did.
- [x] `CD_LoggedNavigation` — a whole **record type** added after promotion
      (2026-10-11): one row per link, Home or Back press, for coverage and the
      activity log. Written by any folder tap, and by the schema exerciser.
      Deployed to Production 2026-10-15, before build 6 shipped (one record
      type, 23 indexes, the three roles gaining entries for it).
- [x] `CD_BlasterScene.CD_languageRaw` — added after promotion (2026-12-04,
      session 22, #215): the board's language. Deployed to Production 2026-12-07,
      before build 16.
- [x] `CD_TileArtVariant.CD_sourceID` — added after promotion (2026-12-05,
      session 22): the board or pack a picture came from, so an update can
      replace its own pictures. Written by the schema exerciser. Deployed to
      Production 2026-12-07, before build 16.
- [x] `CD_TileAudioVariant` — a whole **record type** added after promotion
      (2026-12-05, session 22, stage 6): recorded or synthetic word clips
      (`tileKey`, `languageRaw`, `voiceKey`, `audioData` asset, `sourceID`,
      `provenance`, `license`, `modified`). Written by the schema exerciser
      and by importing a board with clips. Deployed to Production 2026-12-07,
      before build 16.
- [x] `CD_BlasterScene.CD_voiceKey` — added after promotion (2026-12-05,
      session 22, stage 6): the recorded voice a board plays. Written by the
      schema exerciser. Deployed to Production 2026-12-07,
      before build 16.
- [ ] `CD_TileModel.CD_sourceID` — added after promotion (2026-12-14,
      session 23, L2): the board (`sceneID`) or pack (`pack:<id>`) a word came
      from, so deleting a board takes the words only it brought (`Footprint`).
      Written by the schema exerciser and by importing a board with new words.
      **Deploy to Production before build 17 ships.**
- [ ] `CD_ChildProfile.CD_recordedVoiceKey` — added after promotion (2026-12-15,
      session 23, A1): the child's Recorded Voice, the recorded voice played
      where a word's board names none. Synced so every device the child uses
      sounds the same. Written by the schema exerciser.
      **Deploy to Production before build 17 ships.**
- [ ] `CD_TileAudioVariant.CD_chosen` — added after promotion (2026-12-31,
      session 23, A2): when a recording made in the app was picked to play.
      Written by the schema exerciser and by saving a recording.
      **Deploy to Production before build 17 ships.**
- [ ] `CD_Kit` — a whole **record type** added after promotion (2026-12-15,
      session 23, L3): an installed language or look kit (`kitID`, `kindRaw`,
      `version`, `name`, `language`, `look`, `extends`, `reviewed`,
      `authorName`, `installed`, `labelsData` asset; and, from 2026-12-30 (L7),
      `released`, `channel`, `goal`, `notice`). Written by the schema
      exerciser and by installing a `.blasterkit`.
      **Deploy to Production before build 17 ships.**
- [ ] `CD_BlasterScene.CD_kitIDsRaw` — added after promotion (2026-12-15,
      session 23, L3): the kits a board depends on, in order. Written by the
      schema exerciser and by installing a kit.
      **Deploy to Production before build 17 ships.**
- [x] `CD_TileArtVariant.CD_lookRaw` — added after promotion (2026-12-07,
      session 22, stage 7): the look a picture is drawn for, the region of a
      board's locale (`MW` from `ny-MW`; `""` is universal). Written by the
      schema exerciser and by importing a board with Malawi pictures. (An
      earlier build of the branch wrote `CD_languageRaw` to Development only;
      it is unused — never deploy it.) Deployed to Production 2026-12-07,
      before build 16.
- [ ] `CD_BlasterScene.CD_pagesData` — the pages blob (so no page or tile field
      should appear here; sparse boards and conceal live inside it)

`tools/expected_cloudkit_schema.py` prints the full expected list from the Swift
sources, for a line-by-line comparison.

## What this does not prove

That the schema is complete — nothing more. It says nothing about whether sync
converges, whether `CloudKitDedupReconciler` behaves, or whether two devices
merge sensibly. `docs/cloudkit-promotion-runbook.md` still governs the ceremony,
and Appendix A of `docs/plan-2026-08-06.md` still governs Production testing.
