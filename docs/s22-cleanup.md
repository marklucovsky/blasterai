<!-- SPDX-License-Identifier: Apache-2.0 -->
# S22 cleanup

Small things found during session 22, held for one cleanup PR at the session's
end rather than a session each. Entries are kept after they land, with a status.

## FANG

**Framing.** Four small defects plus one guard found on Mark's device on
2026-12-07. A stale board file, built before pictures came by look (#220),
imported cleanly and quietly put the Malawi pictures on 177 `ny-<word>` fork
words rather than on the words the board shows. Nothing on the import sheet
said so.

**Assumptions.**
- The board editor needs the whole screen on iPad. Settings' list is not
  useful while editing a board.
- A board file's own `language` is the right thing to show on import. It
  decides the look (`BoardLanguage.look`) the pictures land in.
- A fork is a new word `<base>-<key>` where the device already has `<key>`
  and the board's language base is `<base>` (not English). Real new words
  such as `ndiwo`, or `ny-ndiwo` with no `ndiwo` beneath it, are not forks.

**Non-goals.**
- Blocking or rewriting a stale import. The sheet warns; the person asks for
  a newer file.
- Hosting the sample boards at blasterai.app/boards with an in-app picker.
  Mark: hold off.

**Goals.** Below, one entry each.

---

## 1. Board editor opens full screen from Settings

**Landed:** this PR.

On iPad, Settings › Boards and Vocabulary › a board pushed `SceneEditorView`
into the Settings split view's detail column. The Settings list stayed
pinned beside it and the 10-column grid lost the width.

Every route into the editor now opens it full screen, with its own
`NavigationStack` and Done (`SettingsBoardEditor`, `RailDestinations.swift`):
- choosing a board (`boardRow` sets `navigateToNewScene` instead of a
  `NavigationLink`);
- making one;
- copying BlasterAI 60;
- importing.

`AdminView+Root.swift` presents `.fullScreenCover(item: $navigateToNewScene)`
in place of the split view's `.navigationDestination`.

## 2. The import sheet says what it brings

**Landed:** this PR.

"Adds art for N words you have without an image" was false. `fillWords` are
words already on the device that the file carries art for, art or no art
there. The header now reads "Brings Malawi pictures for N words you have"
when the art is all one look, otherwise "Brings pictures for N words you
have".

The sheet's first section also shows the board's **Language** and the
**Pictures** that language means, e.g. "Chichewa (Malawi)" and "Malawi".

**Stale-file warning.** New words that fork a word the device already has are
counted by `SceneImporter.languageForks`. When there are any, the New words
section gets an orange footer: "N of these copy a word you already have under
another name … ask for a newer copy of this file." Test:
`TileArtLookTests.aStaleFilesLanguageForksAreCounted`.

## 3. Blank mom tile

**Closed, not reproducible** with current files. The bundle has `mom` in all
five sets. Brandi's board and the ny demo both carry Malawi art for `mom`
(P3D and Classic), which decode to valid 512 px HEIC. Mom draws on the ny
board and on an `en-MW` copy of BlasterAI 60. It was most likely seen with
the stale fork file from entry 2.

## 4. Strings missing from the catalog

**Landed:** this PR.

The two #217 import-sheet strings, the stage 8 look strings, and this PR's
import-sheet strings are in `Localizable.xcstrings` with Japanese. That's 20
strings, all machine translation, marked `needs_review`.

The catalog keeps Xcode's key order, `localizedStandardCompare`. A script
that rewrites the file must sort the same way, or the diff touches every
line.

## 5. Look filter in Use Existing Art

**Landed:** stage 8 (`LookArtChooser`).
