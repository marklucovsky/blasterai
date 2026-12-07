<!-- SPDX-License-Identifier: Apache-2.0 -->
# Malawi tile art: sample spec and probe log

Session 22, stage 3, 3–4 December 2026, ahead of the Malawi kickoff on 2026-12-11.

**What this is.** It is a starting point for Brandi's Malawi team, not a finished set. It has two parts:

- **A sample spec**, written the way [the localizing guide](guides/localizing-tile-art.md) asks, for the team to correct rather than write from nothing.
- **A probe**: 16 real tiles drawn from that spec, shown beside the Playful 3D tiles they would replace.

**Everything about Malawi in here is a guess by outsiders.** We wrote it from general knowledge, not from anyone who lives there. The point of the probe is to put those guesses in pictures, so the people who know can say quickly what is wrong.

![Sixteen Playful 3D tiles above the same sixteen redrawn for Malawi: people with brown skin, natural hair, headwraps and chitenje wraps; brick houses with iron-sheet roofs; a market stall; phala, nsima and white maize](imageset-malawi/probe.jpg)

*Top of each pair: Playful 3D as it ships. Below: Malawi, round 2.*

---

## The sample spec

> **Set:** `malawi_p3d`, from Playful 3D.
>
> **Who it's for.** People in Malawi who use the app, of any age, at home, at school and in the clinic. Some boards will be printed and used on paper.
>
> **What looks wrong today.** Playful 3D's people are light-skinned with straight or wavy hair, in sweaters and T-shirts. Its house has a pitched red roof and a chimney, breakfast is cereal with orange juice and toast, dinner is a Western family table, and corn is yellow.
>
> **What right looks like.** This text goes ahead of Playful 3D's own style description:
>
> > Everyone lives in Malawi, in everyday modern life in towns and villages. All people are Black Malawians, with skin tones that vary from person to person, from medium brown to deep dark brown. Hair is natural: short cropped hair for men and boys; braids, cornrows, short natural hair or a patterned headwrap for women and girls. Women often wear a chitenje, a patterned cotton wrap cloth tied as a skirt over a blouse, sometimes with a matching headwrap. Chitenje come in countless prints and colours (geometric, leaf, wax-print, stripes; blue, green, purple, orange, black), and no two people wear the same one; men wear shirts and trousers; children wear simple school-style clothes. Homes are rectangular houses of red-brown brick with corrugated iron-sheet or thatched roofs. When the word is about a place outdoors, the ground is red-brown earth. Food is Malawian: nsima (smooth mounds of stiff white maize porridge), leafy green relish, beans, small fish, white maize. Show people as dignified, cheerful and well; never poverty, never safari animals, never costumes.
>
> **Cultural tiles and their subjects** (these become `tools/tile_sets/malawi_p3d_subjects.json`):
>
> | Tile | Drawn as |
> |---|---|
> | house | a rectangular house of red-brown brick with an iron-sheet roof, a small front veranda and a wooden door, on red-brown earth with a mango tree beside it |
> | school | a long single-storey primary school of red-brown brick with an iron-sheet roof and a row of classroom doors, on a yard of packed red earth |
> | church | a whitewashed brick church with an iron-sheet roof, a small bell tower and a simple cross |
> | store | an open-air market stall: a wooden table under a small shade roof, piled with tomatoes, onions, green leaves and small dried fish, a smiling woman vendor in a chitenje behind it |
> | breakfast | a bowl of phala (thin maize porridge) with a spoon, a cup of milky tea and two mandasi |
> | dinner | a smooth mound of nsima beside a bowl of green leafy relish and a small bowl of beans |
> | corn | a fresh ear of **white** maize with its green husks peeled back |
> | cook | a woman stirring a big pot of nsima with a long wooden stick, on a small round charcoal stove outdoors |
> | dress | a woman's dress sewn from chitenje fabric, empty |
> | baby | a baby carried on its mother's back, tied in a chitenje, looking over her shoulder |
>
> People tiles mostly need no subject of their own; the style prompt carries how people look. In the probe, `mom`, `grandma`, `girl` and `teacher` got short subjects to pin down a print or a skin tone, and `boy` and `doctor` got none.

### Questions for the Malawi team

1. **People.** Do these people look like the people who will use the boards? What is off: faces, hair, clothes, skin?
2. **One skin tone or a range?** Classic ships Light, Medium and Dark variants that a caregiver picks. Malawi could have one set with a range across its people, or variants. Which does the team want?
3. **Chitenje.** Is a chitenje the right everyday dress for mom, grandma, teacher and cook? Is a teacher in a chitenje skirt right, or would a teacher dress differently?
4. **Food.** Is phala with tea and mandasi a fair breakfast? Nsima with greens and beans a fair dinner? Which other foods matter most on a board (fish such as chambo, rice, sweet potato, cassava, mangoes)?
5. **Homes and places.** Brick with an iron-sheet roof, or thatch, or both? Town or village, or both? What do school, church, the market and the clinic look like where the users live?
6. **What else looks wrong?** Which other tiles would the team change first? The [tile picker](guides/localizing-tile-art.md) lets them choose by clicking.
7. **Words with no English key** (for example *nsima*, *chitenje*): these get `ny:` keys under the proposal in the [design note](design-localized-image-sets.md#locale-only-words), decided in stage 4.

---

## The probe

Base Playful 3D, model `gpt-image-2.6-sunburst`, medium quality, Mark's key.

| Round | Tiles | Cost | What changed |
|---|---|---|---|
| 1 | 16 | $0.86 | Style prompt and subjects as first written; Playful 3D's reference pack (`cookie`, `hot`, `mom`, `play`) |
| 2 | 16 | $0.86 | Chitenje prints varied in the style prompt; skin tones and prints named for four people; reference pack frozen from round 1: `teacher`, `boy`, `house`, `dinner` |
| 3 | 170 | $9.15 | The Chichewa demo board's pictures: people, pronouns, feelings, social, 11 Malawian foods and places; 10 redrawn (see [Round 3](#round-3-the-chichewa-demo)) |
| 4 | 21 | $1.13 | Brandi's board (`tools/localization/brandis-board/`): the words her spreadsheet uses that round 3 hadn't drawn (verbs, object pronouns, places) |
| 5 | 209 | $11.52 | Every demo picture again with Classic as the base (`malawi_classic`): 8 anchor draws, 198 tiles, 3 redrawn (see [Round 5](#round-5-classic)) |
| **Total** | 432 drawn | **$23.52** | |

### Round 1

![Round 1: Playful 3D above, Malawi below](imageset-malawi/round1.jpg)

**What worked.**

- **Places and food read as Malawi at the first try.** These were the brick house with a mango tree, the school, the whitewashed church, the market stall with dried fish, phala with tea and mandasi, nsima with relish and beans, white maize, and the chitenje dress.
- **`boy` and `doctor` came out Malawian from the style prompt alone**, with no subject of their own. People tiles need little per-tile wording.
- **The baby on the mother's back, the cook at the charcoal stove and the teacher at the board** are specific and everyday, and none reads as a costume.
- **`mom` stayed on her own.** Red Valley's first round had given her a baby nobody asked for.

**Not yet.**

- **Every chitenje was the same print**, yellow flowers on red, on mom, grandma, baby, cook and the dress.
- **Skin tones were narrow**: mostly mid-brown, little deep dark brown.
- **Mom and grandma looked like the same woman**, told apart only by grey hair.

### Round 2

![Round 1 above, round 2 below](imageset-malawi/round1-vs-round2.jpg)

**Better.**

- **Grandma now reads as old.** She has a lined face, glasses, a purple headwrap and a green leaf-print chitenje.
- **Prints now differ where a subject names them.** The teacher has a blue geometric print and the cook orange stripes.
- **The frozen pack held the style steady.** Places and food are almost unchanged from round 1, which is what a reference pack is for.

**Still open.**

- **Unnamed prints drift back to big flowers.** The prints on `mom`, `baby` and `dress` are still flowers, now in blue. A full run would need a print named per tile, or a stronger line in the style prompt.
- **The skin range stays compressed.** The teacher is darker, but the girl and cook asked for light brown look much like everyone else. The model pulls skin tones towards the middle. If the team wants a range, it has to be asked for tile by tile, or met with variants (question 2).

### Round 3: the Chichewa demo

Round 3 drew art for the stage 4 Chichewa demo board (`tools/localization/ny-demo/`), not a set. The board itself carries the pictures, keyed `ny-<key>`, so BlasterAI 60 and every other board stay unchanged. It used round 2's spec and frozen pack with no team input, so it is still an outsider's guess.

- **What was drawn:**
  - every tile with a person on the home, people, family, feelings and social pages;
  - the pronouns drawn as people (`he`, `she`, `we`, `they`, `my`, `your`…);
  - 141 tiles in the first pass.
- **Local words:** 11 drawn as Malawian words in English words' cells, using the label tool's `as` column:
  - nsima for pizza, nsomba for hot dog, ndiwo for nuggets, nyemba for macaroni;
  - mandasi for pancakes, phala for cereal, mtedza for goldfish crackers;
  - mango for strawberry, tiyi for iced tea, thobwa for lemonade, nyanja (the lake) for beach.
- **Fixes:** 10 redrawn, then 8 more tiles to close gaps the demo walk found (`actions`, `for`, `too`, `yummy`, `yucky`, `folder_breakfast`, `stepmom`, `stepdad`).

**Lessons.**

- **Name the chitenje print on every tile.** The style prompt's line about varied prints was not enough: across 141 tiles, the prints drifted back to one yellow flower. Nine tiles were redrawn, each with a named print (indigo geometric, green leaf, orange wax-print…).
- **One shirt for everybody.** Unnamed boys and men default to a blue shirt, so a page of people reads as one person. Clothing colour belongs in the subject line, the same as the print.
- **Derived tiles need their own redraw.** `your_turn` is a `draw_series` edit of `my_turn` in the master set, so generation copied Playful 3D's picture. The demo uses Malawi's `my_turn`, mirrored.
- **A carried word needs its part of speech.** No word class says pronoun or negation, so the board's redrawn `he` or `no` lost its Fitzgerald colour on import. The board format now carries `partOfSpeech` (see the [kit spec](design-localization-kit.md)).

### Round 5: Classic

The demo boards carried only Playful 3D pictures, so a caregiver on Classic saw them anyway. Round 5 drew the same 198 pictures (every file in `ny-demo/art/`, same subjects) in Classic's style, into `ny-demo/art-classic/`.

- **Base: Classic, seeded from Classic Dark.** `derive_set.py` only knows Classic Light as a base, and the three tones share one style prompt, so the set is `--base classic`. The anchor round's reference pack was the Classic pack's four tiles (`big`, `car`, `me`, `speak`) taken from Classic Dark instead, so the model first saw Classic's line and flat fill on dark-skinned figures.
- **Style prompt:** Malawi's notes (people, chitenje, homes, food), then two Classic lines (skin is one flat brown fill; prints are a few bold flat shapes), then Classic's own description.
- **Hair needed a line of its own.** The first anchors copied the reference figures' wavy hair onto the boy. A sentence asking for short, close-cropped, tightly coiled natural hair, "never the wavy or straight hair of the reference figures", fixed it.
- **Frozen pack:** `boy` (second try), `dinner`, `house`, `teacher` (first try), drawn at medium. Classic's own default is low; medium was kept for the prints and faces.
- **Redrawn:** `uncle` (a third person cut off at the chest), `mtedza` (read as bread), `watch` (a blank computer monitor). No failures, no text, no skin inversions.
- **Not cut.** Classic's bundled art has its white cut away; these keep their white ground, so the app draws them on Classic's white card. Cutting would also eat nsima, phala and white maize.

**On the boards.** `apply_labels.py --more-art classic=DIR` carries a second drawing per art row. Each word now has two art entries, `playful_3d` and `classic`. (Until stage 7 these were `ny-` words; since 2026-12-07 the word keeps its key and the pictures carry `look: MW` and the boards are `ny-MW`, `docs/design-language-art.md`.) One Classic entry serves all three tones, because the app looks for a word's art in the active set and then in Classic (`ImageSetID.universalBackfill`). Rebuilt with:

```
python3 tools/apply_labels.py --board BlasterAI60.blasterboard \
  --labels tools/localization/ny-demo/labels.csv --language ny-MW \
  --name "BlasterAI 60 — Chichewa (placeholder labels)" \
  --description "BlasterAI 60 with placeholder Chichewa labels, not reviewed by a Chichewa speaker." \
  --more-art classic=art-classic -o tools/localization/ny-demo/BlasterAI60-ny.blasterboard
python3 tools/apply_labels.py --board tools/localization/brandis-board/brandis-board-source.blasterboard \
  --labels tools/localization/brandis-board/labels.csv --language ny-MW --name "brandis-board" \
  --description "prototype board for spreadsheet based development" --not-template \
  --more-art classic=../ny-demo/art-classic -o tools/localization/brandis-board/brandis-board.blasterboard
```

The Chichewa board grew from 4.8 MB to 9.0 MB, and Brandi's board from 1.8 MB to 3.5 MB.

**Still weak.** Unnamed boys wear a red shirt, copied from the anchor `boy`, much as round 3's wore blue. Classic Malawi's buildings carry more line detail (brick courses, roof ribs) than stock Classic's.

### What we'd do next

1. **Hear from the team** about the questions above, and correct the spec.
2. **Choose the tiles** with the team in the tile picker: every tile with people, plus the cultural list they write.
3. **Run a round 3 of about 16 tiles** on the corrected spec, then the full run. That's about 600 tiles and $32 at today's prices.

---

## Reproducing this

The set was built locally and is not committed: no masters, catalog entry or reference pack. Rebuilding it takes a minute and about $0.86 a round:

```
python3 tools/derive_set.py --base playful_3d --set malawi_p3d
# paste "What right looks like" over the LOCALIZE note in claudeBlast/Resources/image_styles.json
# write the subjects table above to tools/tile_sets/malawi_p3d_subjects.json
# write the 16 probe keys below, one per line, to probe.txt
python3 tools/generate_by_reference.py --set malawi_p3d --keys-file probe.txt \
  --subjects-file tools/tile_sets/malawi_p3d_subjects.json
```

The probe keys were `mom`, `grandma`, `baby`, `boy`, `girl`, `teacher`, `doctor`, `cook`, `house`, `school`, `church`, `store`, `breakfast`, `dinner`, `corn` and `dress`.

`market`, `porridge`, `mango` and `tea` are not words in our vocabulary yet. The spec draws a market as `store`, and porridge as `breakfast`.
