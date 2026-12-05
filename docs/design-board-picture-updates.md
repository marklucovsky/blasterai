# Board picture updates

Session 22, 2026-12-05. Fixes a bug found while redrawing the Malawi pictures:
an updated board could not change the pictures it had already installed.

## Framing

A picture a board brings belongs to that board until someone on the device
changes it. An update to the board replaces its own pictures. A picture the
caregiver made is never replaced without asking.

## Assumptions

- A board's `id` (its sceneID) is stable across versions; import already
  matches boards on it. A pack's `id` is stable the same way.
- One new field on a synced model is an additive V1 change. It must be
  deployed to Production before the build that writes it ships.
- Every picture already on a device has no recorded source.

## Non-goals

- Removing a board's words and pictures when the board is deleted. Delete
  still leaves them in Vocabulary as "Not on any board", and in iCloud. The
  field added here is what that cleanup needs; it is the next PR.
- Pictures per language (`cow` drawn differently for en-GB, ny). See
  *Next* below.
- The camera-photo override (`TileModel.userImageData`), which keeps its
  per-word consent rows on the import sheet.

## Goals

1. Re-importing a board, by file or link, replaces any picture that board
   supplied whose bytes changed. No prompt.
2. A picture that differs and came from anywhere else is kept unless the
   importer turns on **Use the board's pictures**.
3. An edit on the device makes the picture the caregiver's own.
4. Packs follow the same rule.
5. An edited board the caregiver keeps (Keep Mine, Keep Both, or not yet
   decided) keeps its pictures too.

## The rule

`TileArtVariant.sourceID` records where a picture came from:

| Value | Meaning |
|---|---|
| a board's `id` | brought by that board |
| `pack:<id>` | brought by that pack |
| `""` | made on this device, or stored before the field existed |

`upsert` stamps it, and every in-app writer (Generate, Refine, Add Word)
passes nothing, so an edit clears it.

For each incoming picture, `TileArtVariant.importAction` decides:

| Held here | Result |
|---|---|
| nothing | **fill** |
| same bytes | nothing to write. An unattributed copy is **adopted** by this board, so its next update flows |
| different, same source | **update**, without asking |
| different, any other source | **kept**, and listed on the import sheet; replaced only with *Use the board's pictures* |

Adoption is what fixes devices that already hold a board's pictures: the
first re-import of an unchanged board claims them, and every update after
that reaches them. A board whose pictures were redrawn before its first
re-import shows them under *a different picture here*, once.

## Where

- `claudeBlast/Models/TileArtVariant.swift`: `sourceID`, `upsert(source:)`,
  `importAction`.
- `claudeBlast/Services/SceneImporter.swift`: `ImportAnalysis.artChanges`,
  `importJSON(replaceArt:)`, `artMayReplace`.
- `claudeBlast/Services/PackTransfer.swift`: the same rule with
  `pack:<id>`. No consent UI; a pack never replaces what it did not bring.
- `claudeBlast/Views/SceneImportSheet.swift`: the *different picture here*
  section and toggle; clears the art cache when a picture was replaced.
- `claudeBlast/Services/CloudKitSchemaExerciser.swift`: writes `sourceID`.
- `claudeBlastTests/ArtUpdateImportTests.swift`.

## Deploy

`CD_TileArtVariant.CD_sourceID` goes to Production before the next build,
together with `CD_BlasterScene.CD_languageRaw` (#215). Both are in
`docs/cloudkit-schema-checklist.md`.

## Next

1. **Delete removes a board's footprint.** Words the board created and
   pictures whose `sourceID` is the board, when no other board uses them and
   nobody here edited them.
2. **Pictures per language.** Today a localized board forks words (`ny-cow`)
   to carry its own pictures, which splits one concept into several words.
   Instead, a picture would carry a language and lookup would fall back:
   `en-GB` → `en` → universal → bundled. The word stays `cow`.
