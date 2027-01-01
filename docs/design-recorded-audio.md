# Design: recorded audio per tile

**Status:** stage 5 of the Malawi prep (session 22). The pipeline (§6) shipped in #218.
**Stage 6 built the playback slice** (§11, "As built"): the record type, the resolver,
clip playback and the strip queue, and `.blasterboard` transfer, with synthetic Chichewa
clips from Meta's MMS-TTS on the ny boards (`docs/research/tts-chichewa.md`). In-app
recording is still to come. `TileAudioVariant` and `BlasterScene.voiceKey` must be
deployed to Production before the build that writes them.
Background: `docs/localization-impact.md` §5.1, §11 and §11.1, and
`docs/design-localization-kit.md`.

## Framing

A recording is another way a word **says** itself. It is a second reader of Says, beside
TTS, made once by a person who speaks the language and carried with the board.

Three groups need it:

- **Malawi.** Chichewa has no iOS voice, so a Chichewa board is silent today
  (`BoardLanguage.swift:54`).
- **GLP phrases.** For a gestalt language processor the melody of a phrase is the meaning,
  and TTS flattens it. The SLP's 29 starter phrases ship as tiles today with TTS.
- **Phonics keys.** IPA through TTS came out too clipped (`docs/keyboard-design.md:309`).

**Most audio is made outside the app.** A team records the bulk of a large vocabulary in
sessions, the same way the image pipeline makes art, and Claude helps drive, collect and
process the recordings. The app is for light work: a GLP phrase, a new word, fixing one clip.

**Audio has variants with fallback, the same as art.** A variant is a **voice key**: a free
string that describes the voice, such as `ny:voice1`. The system enforces no convention. Our
own recordings follow a naming scheme (§4), but any key works.

## Assumptions

- **No Chichewa voice on the device.** Stage 6 found Chichewa TTS only as a service or a
  model run offline, so a synthetic voice arrives as pre-made clips under its own voice key
  (`ny:mms-1`), not as a resolver step. Nothing in the app knows a clip was synthesised.
- **A team records most words in bulk**, on whatever records sound (a phone, a laptop, a
  recorder), reading from a list. In-app recording is the exception.
- **Clips are short.** A word or phrase runs 1–4 s. AAC-LC mono at 32 kbps is about 4 KB a
  second, so roughly 10 KB a clip and 2–4 MB for a 200-word board, one voice.
- **Recordings are content.** They sync like art (CKAsset) and travel with boards. They are
  not device settings.
- **A no-voice board is a single-word board.** Generated sentences are English-side
  (§11 of the impact doc) and stay on TTS. A recording speaks a word, not a sentence.

## Non-goals

- Live TTS in the app beyond the system voices, audio for generated sentences, and voice
  cloning. (Synthetic clips made offline are just clips; see §11.)
- **Per-placement clips.** There is one clip per word per voice. A label that differs by
  page is rare, and that page can use a different word.
- **A waveform editor in the first build.** Trimming is automatic. Manual fine-tuning comes
  next: trim overrides in the tooling first (§6), start and end handles in the app later. The
  record type carries trim fields from day one, so fine-tuning never needs a schema change.
- **English-from-the-key on a non-English board.** The impact doc §11.1 settled this: a
  confident wrong word teaches a false association. Silence is the honest end of the chain.

## Goals

1. A tapped word plays its clip when there is one for the board's language. Otherwise it
   uses TTS, and on a board with no voice it stays silent, as today.
2. Strip and tray Play queue the clips in order. A word with no clip falls back on its own,
   to TTS or to silence.
3. A team can record a whole vocabulary in one sitting: press record, read the list, press
   process, review, done. Every clip is easy to tune and easy to redo.
4. In the app, a caregiver can record, play back, re-record or remove a word's clip.
5. A word can have several voices. A board names the voice it wants, and a missing voice
   falls back.
6. Clips travel in `.blasterboard` files, in a localization kit's `audio/` folder, and in
   OBF `sounds`.
7. Keyboard and phonics keys use the same store.

## 1. The record: `TileAudioVariant`

This is the audio twin of `TileArtVariant` (`Models/TileArtVariant.swift`).

| Field | Type | Meaning |
|---|---|---|
| `tileKey` | `String` | The word's concept key, the same key art uses. Keyboard keys use `kbd_<id>`. |
| `languageRaw` | `String` | The language the clip speaks. `""` means English. |
| `voiceKey` | `String` | A free string, for example `ny:voice1`. `""` is the default voice. |
| `audioData` | `Data`, `@Attribute(.externalStorage)` | AAC in an `.m4a` container, already trimmed and normalised. |
| `trimStartMs`, `trimEndMs` | `Int`, default `0` | Fine-tuning on top of the stored audio, so a clip never needs re-recording to fix its edges. |
| `gainDb` | `Double`, default `0` | Per-clip level fix. |
| `durationMs` | `Int` | The untrimmed length, kept for display and sanity checks. |
| `recordedBy` | `String`, default `""` | Free provenance, such as "Malawi team, Lilongwe 2026-12". |
| `modified` | `Date` | Re-stamped by `upsert`. |

There is one row per (`tileKey`, `languageRaw`, `voiceKey`), kept unique by `upsert` in the
same way as art; `.unique` is not used. The schema follows the usual rules
(`SchemaVersions.swift:22`): it is additive in V1, has no optionals, and gets a `step` and a
`purge` in `CloudKitSchemaExerciser.swift` (`:139` and `:249`, next to `TileArtVariant`). It is deployed to Production
before the build that writes it.

**The language is stored, not parsed from the voice key.** A voice key is a name, and
`ny:voice1` merely happens to start with a language. The language comes from the board the
clip was recorded for, or from the kit's manifest.

**A board picks a voice** with `BlasterScene.voiceKey: String = ""`, another additive field.
A profile-level override can come later if a family wants one voice everywhere.

## 2. The resolver: `TileAudioResolver`

This is the twin of `TileImageResolver.image(for:)`, a chain rather than branching in the
speech path. For a word on a board in language L, with a board voice V:

1. A clip for (word, L, V).
2. Any clip for (word, L): the most recently modified, so the team's latest take wins.
3. TTS, if the board's language has a voice (`BoardLanguage.voice`, already shipped).
4. Silence. Where the board has more than a few silent words, the caregiver sees a count,
   such as "38 words have no sound", with a way to record them.

On an English board (L = `""`) a GLP phrase's clip is found at step 1 or 2, so the
recording replaces TTS. A Chichewa board's `eat`, labelled "kudya", plays the ny clip, while
the English board's `eat` keeps TTS because no clip exists for (eat, `""`).

The resolver caches decoded `AVAudioPlayer`s by (key, L, V) and is invalidated the way the
image resolver is invalidated when art changes.

## 3. Playback

- Everything already goes through one choke point, `SentenceEngine.speak(_:key:)`
  (`SentenceEngine.swift:1339`). Single-tile callers (tile tap, mash, single-tile Play,
  TileScript) already pass `key`. When the resolver returns a clip, that call plays it
  instead of TTS.
- **Strip and tray Play** (`speakStrip`, `:1319`) join the words into one utterance today.
  This changes to a queue of segments, each either a clip or a TTS run. Neighbouring TTS words
  are merged into one utterance so English prosody isn't chopped up. Clips are played back to
  back with a short gap of about 120 ms.
- **Generated sentences** stay on TTS. They come from the English side and have no clips.
- A new tap cuts off whatever is playing, clip or TTS, the same as `SpeechSynthesizer` does
  today.
- The audio session stays `.playback` / `.spokenAudio`. Recording switches to
  `.playAndRecord` and switches back afterwards.
- `Engine/AudioPlayer.swift` is an empty placeholder. The clip player goes there.

## 4. Voice keys and our naming scheme

The system accepts any string as a voice key and compares keys exactly. Nothing parses them.

Our own recordings use `<lang>:<who>-<n>`, where:

- `<lang>` is the board language;
- `<who>` describes the voice, such as `f-adult`, `m-adult`, `f-child`, `m-child` or
  `slp`;
- `<n>` tells apart two people who share a description.

For example, `ny:f-adult-1`, `ny:m-child-1`, `en:slp-1`.

The scheme is documented here and in the kit spec. It is a convention for our tools and is
never enforced. A team that writes `ny:voice1` or `grace` gets the same behaviour.

## 5. In the app

> Superseded by §13 (A2): recordings are takes that sit on top of the sound that came with
> the word, several to a word, up to 20 s, with trimming kept in the clip.

- **Record row.** A row in the tile editor sits beside `TilePhotoSection`
  (`PageEditorView.swift:1051`) and shows:
  - the board's voice key;
  - Record (tap to start, tap to stop, 10 s cap);
  - Play;
  - Re-record;
  - Remove.
  Silence is trimmed automatically when the clip is saved. Recording uses `AVAudioRecorder`
  with AAC-LC, mono, 22.05 kHz. The build adds an `NSMicrophoneUsageDescription`.
- **Add Word.** `AddWordSheet` gets the same row, so a new word can have a sound from the
  start.
- **Later and small: a recording session.** From a board, step through the words with no
  clip for the board's voice. For each one the app shows the picture and label, records,
  plays it back, then offers keep, redo or skip. For bulk work the external pipeline is the
  main route; this is for a caregiver filling a handful of gaps.
- **Later: trim handles.** Start and end handles on a clip, writing `trimStartMs` and
  `trimEndMs`.

## 6. The external pipeline: `tools/audio/`

This mirrors the image tooling, and Claude drives each step.

1. **Script.** `make_script.py --board X.blasterboard [--labels labels.csv]` writes the
   reading list in board page order, as numbered words with their labels. It produces two
   files:
   - a PDF to read from;
   - `script.json`, which the splitter uses.

   Short pages keep a session short, because a team can record one page at a time.
2. **Record.** Press record and read the list straight through, with a pause of about one
   second between words. Any device will do. A mistake is fixed by saying the word again: the
   splitter keeps the last take of a word that is read twice in a row (§6.1).
3. **Process.**
   `split_takes.py --script script.json --take session.m4a --voice ny:f-adult-1 --out clips/`:
   - It decodes the take, finds speech segments by energy against an adaptive noise floor,
     and aligns the segments to the script in order.
   - Each clip is trimmed with about 60 ms of padding, normalised to a common loudness (about
     −16 LUFS), and encoded as AAC `.m4a`.
   - It writes `clips/<voice>/<key>.m4a` plus `clips/report.json`.
4. **Check.** Alignment is the risky step, so the splitter checks itself and never silently
   shifts words onto the wrong keys:
   - The segment count is compared with the word count.
   - Each segment's length is compared with what its label predicts, from syllables or
     characters.
   - When counts disagree, it finds the likely insertion or omission and flags the words
     around it.
   - Flagged words are left out of the output, not guessed.
5. **Review.** `review.html` (generated, local, no network) shows one row per word, with
   these controls:
   - picture, label, play;
   - accept, redo, trim nudge and gain.

   Decisions are saved to `overrides.json`.
6. **Tune.** `overrides.json` holds per-word trim and gain and "use take N" choices. Running
   the process again applies them, so a fix is never lost. To re-record one word, record it
   alone, drop it in as `redo/<key>.m4a`, and process again.
7. **Ship.**
   - The clips go into the kit as `audio/<voice>/<key>.m4a`.
   - `apply_labels.py --audio audio/` puts them on a board: an `audio` entry per tile, with
     language and voice.

**Streaming** is the stretch goal: the same splitter running on a growing file, so clips
appear while the reader is still going. It is built on the same segmenter, so the batch
version is not wasted.

### 6.1 Repeated and missed words

A reader stumbles. The rules are:

- **Two segments where one word was expected**, with the second similar in length: keep the
  second, flag both.
- **A missing word**: the count is short by one and the lengths drift. Flag the region and
  don't assign anything in it.
- **Cough or noise**: a segment too short (under about 150 ms) or too long (over 3× the
  expected length) is dropped and flagged.

The review page shows every flag. Nothing flagged ships without a person accepting it.

## 7. Transfer

- **`.blasterboard`.**
  - `ExportableTile` gets `audio: [{language, voiceKey, audioData}]`, with base64 data and
    trim and gain already applied.
  - Export caps each clip at 200 KB (a word clip is about 10 KB) and drops anything larger,
    listing it.
  - Import is fill-only, like art and partOfSpeech.
  - The hand-written CodingKeys in `SceneTransferModels.swift` need the new key, or the field
    is silently dropped.
- **Kit.** The `audio/` folder that `docs/design-localization-kit.md` reserves becomes
  `audio/<voice>/<key>.m4a`. The `says` column stays text and is still refused; a clip is not
  a Says string.
- **OBF.** `sounds` (`OBFModels.swift:53`, empty today) gets one sound per button that has a
  clip, so CoughDrop and other apps play it.
- **xlsx.** No audio. A spreadsheet stays text.
- **PDF.** No audio. Paper is silent by nature.

## 8. Privacy

- The recordings are of adults: the team, an SLP, a caregiver. The child is not recorded.
- Clips live on the device and in the family's iCloud only. They never go to OpenAI or
  anywhere else.
- The aggregates-only `StorageExport` and the usage report leave them out.
- The microphone is used only between Record and Stop. The app asks for it the first time
  someone taps Record, and never otherwise.

## 9. Size and sync

- 200 words with one voice comes to about 2–4 MB.
- Three voices for 1,200 words comes to about 36 MB. That is fine for CloudKit assets, but it
  is real, so Settings shows audio storage beside art in the storage summary.
- A board file grows by about 14 KB per clip after base64.

## 10. Order of work

1. **Now (no schema): the pipeline.** Built in this PR: `make_script.py` (board → reading list, `script.json` + a printable `script.html`) and `split_takes.py` (take → clips, `report.json`, `review.html`, `overrides.json`). `split_takes.py --self-test` synthesises takes with `say` (a clean read, a word said twice, a word said twice plus one skipped) and asserts the one property that matters: **no clip ships on the wrong word**. On the messy take it ships 7 of 12, all correct, and holds 5 around the skip for review.
   - `tools/audio/make_script.py` and `split_takes.py`, plus the review page.
   - Prove it on a recording Mark makes of the Chichewa demo's home page, read in English if
     need be.
   - This is what the Malawi team would use first.
2. **Build PR after the kickoff:**
   - `TileAudioVariant`, `BlasterScene.voiceKey`, the resolver, clip playback and the queue in
     `speakStrip`;
   - the record row;
   - `.blasterboard` audio;
   - deploy to Production first.
3. **Then:**
   - the in-app recording session;
   - trim handles;
   - OBF sounds;
   - the "N words have no sound" count;
   - phonics clips on the keyboard.

## Open questions for the kickoff

- **Voices.** Which voices does the team want? One adult reader, or a child's voice too?
  The naming in §4 covers whatever they choose.
- **Equipment.** Phone or laptop? A quiet room? The splitter's noise floor copes with a
  room, not a market.
- **Who signs off on a clip.** Does every clip need a native speaker's review before it
  ships, beyond the reader themselves?

## 11. As built (stage 6, 2026-12-05)

What shipped, and where it differs from §1–7:

- **`Models/TileAudioVariant.swift`**: `tileKey`, `languageRaw`, `voiceKey`, `audioData`
  (external storage), `sourceID`, `provenance`, `license`, `modified`. The trim, gain,
  duration and `recordedBy` fields of §1 are **not** built: clips arrive already processed,
  and `provenance` replaces `recordedBy`. Trim and gain can be added later as additive fields.
- **Provenance and licence travel with every clip.** `provenance` is free text (who or what
  made it, and when). `license` is an SPDX id, empty for the app's own Apache-2.0. Clips
  under other terms, like the CC-BY-NC MMS clips, can always be found and replaced.
- **Resolver**: `TileAudioVariant.clip(for:language:voice:context:)`, the §2 chain without
  a cache (one indexed fetch per tap, so there is nothing to invalidate after an import).
- **Playback**: `Engine/AudioPlayer.swift` (`ClipPlayer`, `SpokenSegment`).
  `SentenceEngine.speak` plays a word's clip instead of TTS. `speakStrip` builds segments,
  merging neighbouring TTS words, with clips about 120 ms apart. A strip with no clips keeps
  the one-utterance path. Every stop path (`stopPlayback`) cuts clip, strip and TTS.
- **Board voice**: `BlasterScene.voiceKey`, set from the board file's `voice`; there is no
  picker yet. `ContentView` hands it to the engine with the board language.
- **Transfer**: `ExportableTile.audio: [ExportableTileAudio]` (`language`, `voiceKey`,
  `audioData`, `provenance`, `license`). Export writes the clips in the board's language,
  and a system word travels in `tiles` just to carry them. Import follows the art rule with
  no consent toggle: fill a gap, update this board's own clip, never replace a clip made here
  or brought by another board. Packs, OBF and the kit importer don't carry audio yet.
- **Tools**: `tools/audio/tts_clips.py` (board → MMS clips + `manifest.json` +
  `listen.html`, cached and deterministic) and `tools/audio/attach_clips.py` (clips → board
  `audio` entries + `voice`). Only words with a label on the board are voiced; an English
  fallback name read by a Chichewa voice would be wrong. Clips live in
  `tools/localization/<kit>/audio/<voice dir>/`, where the voice dir is the key with `:`
  replaced by `-`.
- **Regenerating a board with `apply_labels.py` drops its audio**: run `attach_clips.py`
  again afterwards.
- Tests: `claudeBlastTests/TileAudioImportTests.swift`.

## 12. A1: a word speaks as the board it came from (2026-12-15)

### The problem
Build 16 played a word's clip in the board's voice, else **the newest clip in the language in any voice**. An SLP who sings about 100 words on a gestalt board therefore heard her voice on BlasterAI 60 and on every English board.

There was a second problem. A topic mounted in My Topics or a Me page spoke as the board on screen, so it used the host's voice, the host's clip language and the host's TTS voice. A Chichewa topic on an English board was read by an English voice. Her topic's clips played on it only because of the leak.

### The rule
**A word speaks as the board it came from**, the same way it already draws in that board's look (`mountedLook`).

- **The stamp.** `TileGridView` stamps a mounted board's cells with a `SpeechSource` (that board's language and voice; nil fields inherit the host's). The stamp lives in `TileEntry.speechSource`. It is not in `CodingKeys`, so it never reaches a file or the store.
- **The tap.** The tap carries the stamp to `TileSelection.source`.
- **Who reads it.** The clip lookup, the TTS voice choice and the AI gate in `SentenceEngine` all read the tap's source, else the active board.
- **Mixed lines.** A line of words from several languages is said as segments, and a run breaks where the language changes (`SpokenSegment.speech`).
- **AI.** A line holding any word from a non-English board is said as is, like a typed line, and never sent for a sentence.

Mark's acceptance case:
- The host is an `en-MW` clone and the topic is "Women of Malawi", `ny-MW`.
- On the topic, `dress` has the MW picture, the Chichewa label and Chichewa sound (its clip, else a Chichewa TTS voice, else silence), mounted or not.
- The host's own `dress` stays English.

### The clip chain
`TileAudioVariant.clip(for:language:voice:fallbackVoice:)`, all within the source board's clip language:

1. the source board's voice;
2. the child's **Recorded Voice** (`ChildProfile.recordedVoiceKey`);
3. a universal clip (`voiceKey == ""`);
4. nil, so the word is spoken with TTS.

A clip in any other voice never plays.

### Recorded Voice
- A profile setting, on the Voice page under the TTS voice. **None (Speech)** is the default, so BlasterAI 60 stays speech for anyone who never sets it.
- Synced: the child's iPad and a parent's phone sound the same.
- The list shows the voices with recordings on this device (`TileAudioVariant.voices`) and their counts. A voice chosen elsewhere with no recordings here stays chosen, marked "No sounds on this device".
- CloudKit: `CD_ChildProfile.CD_recordedVoiceKey`. It must be deployed to Production before build 17 ships.

### Import
A board file whose clips name no voice gets `board:<id>` (`SceneImporter.derivedVoice`) for those clips and as the board's voice, so they stay that board's. Only a file with no id brings universal clips, which is the deliberate route for kits and tools.

### Removal
`Footprint` keeps a clip only where it would still play:
- a remaining board places the word in that language and names that voice;
- or the clip is universal and the word is placed in that language;
- or the voice is some profile's Recorded Voice.

### Follow-ups found by hand (same PR)
- **A board made here can pick its voice.** Board Setup → Recorded Voice (`BlasterScene.voiceKey`) lists the voices with recordings in the board's language. Before this, a board got a voice only from its file, so a new Chichewa board stayed silent unless the child's Recorded Voice was set.
- **Copied words keep their label and look.** A word's Chichewa lives in the cell (`TileEntry.label`), not on the word. Add Tiles → "From a page…" and copying a page now carry the cell's label and look when the source board speaks the same language (`TilePickerView.sharesLanguage`, compared by language, not region). Copying between languages carries neither. L3's kit label table is the real fix; this keeps copying from undoing it in the meantime. Other key-only builders (Add Pages and Core Words, AI pages) are unchanged.

### Open
- **Tile style** (`image_set`) is still a per-device setting. It is a display preference, not board content (the board's look already travels), so A1 leaves it as an open question.
- **Kit label tables (L3)** must follow the same source-board rule.

Tests: `TileAudioImportTests` (the chain, Montana, voices, voiceless import, stamps, mixed segments) and `FootprintTests` (voice rule, Recorded Voice, universal).

## 13. A2: recording in the app (2026-12-31)

An adult records one word or phrase from Tile Settings › Sound, or while making a new word.

### Takes
A recording is a **take**: its own `TileAudioVariant` row, `voiceKey` = `mine/<id>/<voice>`, `sourceID` empty. A word can have several takes in a voice.

- **A take never overwrites the word's original sound** (a kit's, a board's). It plays in front of it. Going back to Original keeps every take; only Delete Take removes one.
- **`chosen`** says which take plays: the latest date wins, `.distantPast` is saved but not in use. Two devices that chose differently settle on the later choice and keep both takes.
- **The id is in the key** because build 16's sync cleanup deletes one of two rows with the same word, language and voice. A device still on build 16 lists takes as odd voice names in the Recorded Voice picker and does not play them.
- The id starts with the time of recording, so takes sort and show their date without another field.
- CloudKit: `CD_TileAudioVariant.CD_chosen`. Deploy it to Production before build 17 ships.

### Which sound plays
The chain in §12, with one addition: in each voice, the take in use comes before the clip under it. `TileAudioVariant.playing` is the one rule; the Sound section and the speaker both use it.

### Where a recording is filed (`RecordingVoice`)
1. The board's voice (its own, or its kit's).
2. Else the child's Recorded Voice, if it has sounds in the board's language. A Chichewa voice is not used for a word recorded on an English board.
3. Else no voice: every board in that language with nothing of its own for the word.

The recording sheet and the section's footer say which.

### The sound (`ClipAudio`)
- Recorded uncompressed to a temporary file, encoded once after trimming: AAC mono, 22.05 kHz, 32 kbps, as `tools/audio/` writes. 20 s is about 80 KB, so the 200 KB cap is unchanged.
- Trimming follows `split_takes.py` (20 ms frames against the room, 60 ms of air, sounds under 150 ms ignored, which drops the tap on Stop). Two differences, because this is one take and not a long session: the room's level is held between −60 and −35 dB (a sung take may have no pause to measure it from, and some microphones are silent between sounds), and a sound more than 18 dB under the voice is taken as the room. When speech can't be told from the room, the whole take is kept.
- The editor (`ClipTrim`) marks three parts, each with its length: the air before, the sound (first sound to last, pauses between words included) and the air after.
- **Keep Centered** is on for a new take. Both ends move together, the air stays even, and neither end can cut into the sound. The waveform shows only the half second around the sound, so a small margin in a long take can be seen and dragged. Off, each end moves on its own and can cut, and the whole take shows. Turning it on again is the automatic trim. Air is never added: a sound that starts as Record is tapped keeps what little it has.
- A saved take opens as it was left, centered if its two sides are within 0.05 s of each other. When the sound fills the take, or can't be told from the room, there is nothing to center and the switch isn't shown.
- Level goes toward −16 dB with peaks under −1.5 dB. Gain stops at 20 dB so a quiet room isn't brought up as hiss.
- Trim edits the saved clip, so it can only get shorter.

### The microphone (`ClipRecorder`)
On between Record and Stop, 20 s at most. A call or another app ends the take and keeps what was captured. The audio session goes back to playback on every way out. With Bluetooth headphones, the device's own microphone records; a headset's is telephone quality.

### Elsewhere
- **Sharing:** the take in use travels as its voice's clip, in place of the one under it. Other takes stay home.
- **Removal:** a kit update or uninstall leaves takes alone. A word that came with a deleted board stays if it has a recording, as it does for a picture made here. A word that is itself deleted takes its recordings along.

### Not yet
Sending a recording into a kit's review; clips in OBF files; a page of a child's own phrases; naming a new voice; using a take for another word.

Tests: `RecordingTests.swift` (`ClipAudioTests`, `TakeTests`).

## 14. A3: recording down a page (2026-12-31)

**Record This Page** goes through a page's words one after another. Its first user is the SLP who sings each phrase on Small words › Phrases.

- **Where:** the board's Tools menu (beside Edit This Page, behind the lock), and the microphone in the page editor (beside Share; with the page's settings on a phone), a menu: the selected words when any are, this page, or another page of the board. Also **Record…** on a page in the board editor and on a board in the board list (swipe, or touch and hold). A board's opens its pages to choose from, BlasterAI 60's included.
- **No copy of the board.** A recording belongs to the word, so BlasterAI 60's pages are recorded as they are. A page of a mounted topic files its recordings where that topic's board speaks from (`RecordingVoice`).
- **The list** is in board order, with a count ("12 of 29 recorded") and Start / Continue Recording, which opens the first word with no recording. Tap any word to start there instead. "Recorded" means a take is in use; a take saved without using leaves the word at Original.
- **The sheet** is the one from §13 with Save and Next, Skip and Back. Next and Skip pass over recorded words; Back does not. After the last word with nothing recorded, Save closes the sheet. Moving on with an unsaved take asks first, as closing does.
- **Recording always starts with a tap on Record.** Try Again goes back to that screen with the microphone off.
- **Selected words:** select several words in the page editor and **Record…** in the option bar (or a selected cell's menu) opens the same list with only those, in board order. Picking a word is asking for it: folders and hidden words count, and Next doesn't pass over recorded ones. When all are recorded the button is Record Again.
- **The whole set at once:** Use Original Sound for All puts every word in the list (a selection or a page) back to its original; Use Recordings for All brings back the newest take of each word at its original. Every take is kept either way. Deleting is one take at a time.
- **Counted:** the words the board shows now. Folders, concealed words, words above the board's level and words hidden in the vocabulary are listed below, and can be recorded one at a time. A word in two cells is one row.
- **Takes of a word** open from its ⋯ button: the Sound section of Tile Settings. It is the only way to them on a BlasterAI 60 page, which has no Tile Settings without a copy.
- A keyboard page can't be recorded.

Code: `PageRecording` (order and count), `RecordPageView`, `RecordSteps` in `RecordClipSheet`. Tests: `RecordPageTests.swift`.

## 15. A4: Save Recordings (2027-01-01)

Recordings on their own, in a file: for an SLP to keep somewhere safe, to hand to another family, and later to send to a kit. Sharing doesn't do this. A shared page carries words and pictures; a shared board carries only the take in use, filed under that board.

**Saving.** The file holds every take (not just the one in use) with its id, date, author and voice. Only takes: a kit's or a board's own sounds have their own files and licences.

| From | What goes in |
|---|---|
| Record This Page, or a selection | those words |
| The same menu, or Record… on a board | everything recorded for the board |
| Settings › Boards and Vocabulary | every take on the device |

**A board's recordings** (`BoardPages`) are those on its own pages, on the BlasterAI 60 pages it opens (row 1, the folders, and what those open), and on boards mounted on it. A copied board stores little more than Home, so its own pages are not the board. Each word is looked for in the voices `TileAudioVariant.playing` would try: the board's (a mounted board's for its own pages), the child's Recorded Voice, then universal. Hidden words and words above the level are included. Record… on a board lists the same pages, with how many words on each are recorded.

**Opening** is behind the lock. Takes return to their words under their original ids, so a take already here is recognised and left alone, a deleted one returns, and iCloud never doubles one. No board is changed. A word with no take in use plays the file's pick; one already playing another take, or put back to its original, keeps that unless **Use the recordings in this file** is on. Words the device lacks are named and left out; they stay in the file.

**The file**, `.blastersounds`, is a zip, so the clips can be played without BlasterAI. Its type is declared as both `public.data`, or Files never offers the app, and `public.archive`, or Messages has no preview and ignores a tap:

- `manifest.json`: `@type` (`application/vnd.claudeblast.sounds+zip`), `version`, `title`, `saved`, and `words`, one entry per take: `key`, `label`, `page`, `language` (`en`, `ny`), `voice`, `take`, `recorded`, `recordedBy`, `inUse`, `ms`, `file`, `provenance`, `license`. `key`, `label`, `page`, `ms`, `language` and `voice` mean what they do in a kit's `audio/*/manifest.json`.
- `audio/<key>-<n>.m4a`.

A newer major version is refused. Clips that are missing, over 200 KB or not playable are skipped and counted. Take ids and paths are checked, since the id becomes part of a stored key.

**Next, in the kit repo:** the review tool takes this file the way it takes a spreadsheet. A person's recordings become a new voice with their name and licence; `ny:mms-1` is the synthetic one. The app runs on iPhone and iPad only, so a team with Android phones needs recording in the review site itself, writing this same file.

Code: `RecordingsFile`, `RecordingsImport`, `BoardPages`, `RecordingsSaver`, `RecordingsImportSheet`. Tests: `RecordingsFileTests.swift`.
