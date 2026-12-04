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
| **Total** | 32 drawn | **$1.72** | |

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
