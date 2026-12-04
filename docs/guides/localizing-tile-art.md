# Localizing tile art

Make BlasterAI's pictures look like your world: the faces, clothes, food and homes. You keep one of our tile styles, redraw the tiles that need it, and send the result back to us to ship.

A board works best when the person using it recognizes what's on it. Our tiles were drawn with an American eye: the family at the dinner table, the breakfast bowl, the house, the school bus. This guide is for a team that wants those pictures to look like home, somewhere else.

**What you end up with.** A *localized image set*. It is one of our shipped styles (the base) with the tiles you chose redrawn, and every other tile copied from the base unchanged. It runs in the app on your own iPad, and once we merge your pull request it ships in BlasterAI for everyone.

**Who this is for.** Someone comfortable with a terminal who has never seen our repository, working with [Claude Code](https://claude.com/claude-code), ideally in the Code tab of the Claude desktop app.

**How you work: you direct, Claude does.** Every step below shows two things:

- **What you say to Claude.** This is the real work. You decide what should look different, which tiles to redraw, when to spend money, and which tiles are good enough to rely on. You say it in plain words.
- **What Claude runs.** The commands that carry it out, so you can see what happens and check it. You *can* type them yourself, and some people will. But the point of this guide is that you don't have to: you orchestrate, and Claude handles the commands, the file edits, the errors and the bookkeeping. Claude asks before anything that spends money.

The [appendix](#appendix-the-whole-conversation) shows the whole build as one conversation.

**How long it takes.** Under a week, once the prerequisites are in place, for someone who can make decisions for their team:

| Step | Time |
|---|---|
| 1. Prerequisites | ½–1 day, once |
| 2. Write the spec with your local team | ½ day |
| 3. Make the set | 1 hour |
| 4. Choose the tiles | ½ day |
| 5. Probe rounds | 1–2 days |
| 6. The full run | 1 hour, mostly waiting |
| 7. Review | 1 day |
| 8. Run it, then send it to us | ½ day |

**What it costs.** You pay OpenAI for the drawing, on your own account.

- **The run** is about $0.054 per tile. Redrawing the 519 tiles that show people, plus about 80 cultural tiles, comes to about $32. You can work it out exactly before you spend it.
- **Getting there** means a few rounds of a dozen test tiles, until you trust the result. That is typically $10–25.
    - Use that as your guard rail. Spending past about $50 usually means the spec needs more thought, not more drawing.
    - If you'd rather iterate freely, that's your call.

---

## 1. Prerequisites

You need a **Mac**: the tools encode images with a macOS command, and the app builds in Xcode. Then:

| What | Why | How |
|---|---|---|
| **Xcode** and an iOS simulator | To build and run the app | Install Xcode from the App Store and open it once. In Xcode → Settings → Components, install an iOS simulator |
| **Homebrew** | Installs the command-line tools below | Paste the install command from [brew.sh](https://brew.sh) into Terminal, then run the two lines it prints to add `brew` to your path |
| **git** | To get the code and send your changes back | `xcode-select --install` (Apple's command-line tools, which include git). Check with `git --version` |
| **git-lfs** | The master art is several GB, stored in Git LFS | `brew install git-lfs && git lfs install` |
| **GitHub account** and **gh** | You work in your own copy of the repository on GitHub (GitHub calls it a *fork*), and send your changes back to us from it as a pull request | `brew install gh && gh auth login` |
| **Python 3.11+** and our packages | The art tools are Python | The installer from [python.org](https://www.python.org/downloads/macos/), then the install command below. See *About Python on a Mac* |
| **Claude Code** | Runs the steps with you | **We recommend the Claude desktop app** ([claude.com/download](https://claude.com/download)) and its Code tab: you see each change, the browser pages the tools open, and the app running in the simulator beside the conversation. The `claude` command-line tool works too ([claude.com/claude-code](https://claude.com/claude-code)) |
| **An OpenAI API key** with billing | The drawing model | At [platform.openai.com](https://platform.openai.com), add billing, then create a key under API keys. New accounts may need to verify their organization before image models work |

**About Python on a Mac.** Your Mac already has a `python3`, and it is the wrong one:
- **macOS's own** (`/usr/bin/python3`) is Python 3.9. That is too old for our tools, and it is meant for Apple's use, not yours.
- **Homebrew's** (`brew install python`) is new enough, but it refuses `pip install` with an *externally-managed-environment* error. That is deliberate on Homebrew's part.
- **python.org's installer** is what we use. It puts its `python3` ahead of the others on your path, and `pip install` just works. Open a new terminal after installing, then check that `python3 --version` says 3.11 or later and `which python3` doesn't say `/usr/bin`.

If you already manage Python another way (pyenv, a virtual environment, uv), that's fine: what matters is that the `python3` your terminal finds is 3.11+ and has the packages. `check_prereqs.py` tells you which `python3` it ran under.

**Two things only you can do,** in Terminal, before Claude takes over:

1. **Sign in to GitHub:** `gh auth login`. It asks questions and opens a browser.
2. **Put your OpenAI key in your shell.** Add this line to `~/.zshrc`, then quit and reopen Terminal and the Claude app so they see it:

    ```bash
    export OPENAI_API_KEY=sk-...
    ```

    **Never paste your key into the conversation.** Claude doesn't need to see it; the tools read it from your shell.

Then open the Claude app's Code tab on the folder where you keep projects (for example `~/src`).

**You say:**

> Fork marklucovsky/blasterai to my GitHub account and clone it here. Pull the LFS art, install the Python packages the tools need, and run the prerequisite check. Tell me what fails and fix what you can.

**Claude runs:**

```bash
gh repo fork marklucovsky/blasterai --clone && cd blasterai
git lfs pull                                    # the master art; several GB
python3 -m pip install -r tools/requirements.txt
python3 tools/check_prereqs.py
```

The check tests each item above, then makes one free call to OpenAI, which shows your key works and can reach the drawing model. Each failure prints its fix. Claude works through them with you until every line says PASS. From here on, open the Code tab on the `blasterai` folder.

## 2. Write the spec with your local team

Do this before you draw anything, with the people who will judge the result: native speakers, teachers, therapists, families. Write down:

- **Who it's for.** Who will use it, and where.
- **What looks wrong today.** Open the app, go through the boards together, and note every tile that looks foreign. People are the obvious ones. Food, meals, houses, school, clothing, transport, money and places usually follow.
- **What right looks like,** in words a drawing model can use. Say how people look, including skin tone, hair and dress. Say what a home, a school and a market look like.
- **What must not change.** Keep the base style's drawing conventions, so someone who switches styles still recognizes the words.

The thinking is your team's. Claude is good at the writing-up.

**You say:**

> Here are our notes from today's session going through the boards: [paste them]. Turn them into a spec in the shape of the sample in docs/guides/localizing-tile-art.md, and start our log with it, in docs/imageset-red-valley-log.md. Point out anything a drawing model couldn't act on.

**A sample spec.** This one is for a made-up place, so it can show the shape of a spec without guessing at anyone's real culture. Yours will be longer, and in your team's words.

> **Set:** `red_valley_p3d`, from Playful 3D.
>
> **Who it's for.** Children and adults at the Red Valley settlement on Mars who use the app at school, at home and in the clinic. Most will use it on tablets. The school also prints boards for the dome gardens, where tablets aren't allowed.
>
> **What looks wrong today.**
> - Every person. Our people are Earth people.
> - Meals. Breakfast is cereal and milk, and nobody here has seen a cow.
> - Home, school and *outside*. Our houses have lawns and our school has a yellow bus. Here, home is a pressurized dome, school is the long hall under the ridge, and going outside means a suit and helmet.
> - Weather. *Rain* and *snow* never happen. *Dust storm* happens every season and isn't on any board.
> - Pets. There are no dogs or cats. There are garden beetles, and children keep them.
>
> **What right looks like.**
> - **People:** human in every way, except that their skin is green, from pale mint to deep olive, and two short antennae sprout from the top of the head, with a small round bead at each tip. The antennae show on every person, of every age, in every tile, including the back of a head. Hair is any colour and grows between them. People come in every shape and size; some wear glasses, and some use wheelchairs.
> - **Clothes:** close-fitting one-piece suits in rust, ochre and grey, with a collar ring where a helmet locks on. Children's suits have bright patches on the knees and elbows.
> - **Helmets:** outside, everyone wears a clear bubble helmet, with the antennae inside it. Indoors, nobody does.
> - **Home:** a white dome with a round airlock door and a window of red ground and pink sky.
> - **School:** a long, low hall with curved walls and a slate board.
> - **Food:** breakfast is a bowl of warm grain with red berries from the dome garden. Lunch is a flatbread wrap. Dinner is a stew in a shared pot.
> - **Outside:** red ground, small rocks, a pink sky and a small, pale sun.
>
> **What must not change.**
> - Playful 3D's soft clay look, its colours, and one clear subject per tile.
> - Faces always show. Helmets are clear, never tinted or mirrored.
> - Antennae are part of a person, not a costume. Never alien monsters: these are neighbours.
>
> **Cultural tiles to pick** (step 4): breakfast, lunch, dinner, house, home, school, bus, outside, garden, rain, snow, dog and cat (as garden beetles), plus *dust storm*, *dome* and *suit*, which are new words (see *New words only your language has*).
>
> **Probe keys** (step 5): `baby`, `girl`, `mom`, `grandpa` (ages); `doctor`, `teacher` (work clothes, glasses); `hug` (two people, antennae close together); `walk` (outside, helmet on); `sleep` (indoors, a head on a pillow, no helmet); `breakfast`, `house`, and `apple` (which should not change).

Notice what the spec does. Each point is something you could check on a finished tile. It names the one feature that must appear on every person, so the style prompt can insist on it and your review can check for it. It says when a rule applies (helmets outside, not inside), not just what the rule is. And it says what must stay the same as plainly as what must change.

**Choose your base.** Pick the one of our styles your users already know or will use:

- **Classic:** flat pictograms, like most paper boards.
- **Playful 3D:** soft clay figures.
- **High Contrast:** white on black, for low vision.

You can only localize a style we ship.

## 3. Make the set

**You say:**

> Make a localized set called red_valley_p3d from Playful 3D. Show me what it will do before it does it. Then write the style prompt from the "what right looks like" part of our spec, and add the catalog entry so the app can show the set.

**Claude runs:**

```bash
python3 tools/derive_set.py --base playful_3d --set red_valley_p3d --dry-run
python3 tools/derive_set.py --base playful_3d --set red_valley_p3d
```

This makes your set as a full copy of the base, so every tile you don't redraw stays in the base's style. It also registers the set with the tools. Then Claude does what the tool lists as left over:

1. **The style prompt.** Your set's entry in `claudeBlast/Resources/image_styles.json` starts as a copy of the base's, marked `LOCALIZE:`. Claude replaces the marker with your spec's "what right looks like", in words the model can draw, and keeps the base's description of the drawing style. Read it: it's the most important paragraph in your set.
2. **The tiles with people in your base,** if it isn't Classic. This uses a cheap model to ask "is there a person in this?" of every tile, for about $0.45. Claude asks before running it.
3. **The app's catalog entry** in `claudeBlast/Services/ImageSetCatalog.swift`, with `isShippable: false` until you've reviewed everything.

For Red Valley, the style prompt began like this, ahead of Playful 3D's own description:

> Everyone lives in Red Valley, a settlement on Mars. People are human in every way except two things that appear on every person of every age: their skin is green (from pale mint to deep olive), and two short, thin antennae sprout from the top of the head, each ending in a small round bead. Hair is any colour and grows between the antennae. People wear close-fitting one-piece suits in rust, ochre or grey with a ring collar at the neck… Homes are white domes with a round airlock door and round windows; outside is red ground, small rocks and a pink sky. These are friendly neighbours, never monsters.

## 4. Choose the tiles

**You say:**

> Open the tile picker for red_valley_p3d.

**Claude runs:**

```bash
python3 tools/select_tiles.py --set red_valley_p3d
```

This opens a page with every tile in your base. Here you do the choosing, by clicking, over as many passes as you like:

1. **People.** Press **Select all with people**. Glance down the chosen tiles with the "Chosen" view and click off any that don't belong.
2. **Culture, with your local team.** Filter by class (food, places, clothing…) or search. Click a tile to choose it, or **Select visible** to take everything the filter shows.
3. **Trim.** Reread the chosen list. Each tile you keep costs about 5¢ and some of your review time.

After each pass, press **Export**.

**You say:**

> I exported the selection. Import it and tell me what the full run will cost.

**Claude runs:**

```bash
python3 tools/select_tiles.py --set red_valley_p3d --import ~/Downloads/red_valley_p3d_redraw.json
```

The page opens from your last import next time, so you can come back after the probe and add a tile your team spotted. The import writes `tools/tile_sets/red_valley_p3d_redraw.txt`, the list the next steps draw from, and prints the cost of the run.

**Cultural tiles usually need new words, not just a new look.** "Breakfast" drawn from our subject is a bowl of cereal. In Red Valley it's warm grain with berries, so say so.

**You say:**

> Breakfast here is warm grain with red berries from the dome garden, and a house is a white dome with an airlock door. Write those into our subjects file, and go through the other cultural tiles in our spec the same way. Show me each one before you save it.

Claude writes `tools/tile_sets/red_valley_p3d_subjects.json`, one line per key:

```json
{
  "breakfast": "a bowl of warm grain with red berries on top and a spoon, on a white table",
  "house": "a small white dome with a round airlock door and a round window, on red ground under a pink sky"
}
```

Tiles with people usually need no new words, because the style prompt and the reference pack carry how people look.

## 5. Probe rounds

Before spending $30 on everything, draw a dozen and look. Choose probe keys to break the prompt, not to flatter it. For people, that means variety on every axis your spec names, not just age:

- **ages:** a baby, a child, an adult and an old person (`baby`, `girl`, `mom`, `grandpa`);
- **work and dress:** someone in work clothes, someone with glasses (`doctor`, `teacher`);
- **two people together,** where features can collide or vanish (`hug`);
- **every rule that depends on where you are.** Red Valley's helmets are on outside and off inside, so the probe has both: `walk` outside, `sleep` indoors;
- **a range of skin tones across the probe,** rather than one per tile;
- **your hardest cultural tiles** (`breakfast`, `house`);
- **one tile you expect to be easy** (`apple`). If it changes, the prompt is leaking into things it shouldn't.

**You say:**

> Probe red_valley_p3d with the keys from our spec, using our subjects file. Tell me the cost first. Then open a review page that shows each new tile beside the Playful 3D original.

**Claude runs:**

```bash
python3 tools/generate_by_reference.py --set red_valley_p3d \
  --key baby --key girl --key mom --key grandpa --key doctor --key teacher \
  --key hug --key walk --key sleep --key breakfast --key house --key apple \
  --subjects-file tools/tile_sets/red_valley_p3d_subjects.json --dry-run
python3 tools/generate_by_reference.py --set red_valley_p3d ...   # the same, without --dry-run, once you say yes
python3 tools/build_review_page.py --set red_valley_p3d_gi2 --compare playful_3d:Base \
  --label Localized --keys-file tools/tile_sets/red_valley_p3d_redraw.txt
```

The drawings land in `tools/tile_sets/red_valley_p3d_gi2/`, a holding folder for candidates. Look at them with your team.

**A real first round.** We drew four tiles from the sample spec on 3 December 2026: `mom`, `grandpa` and `boy` with their usual subjects, and `house` with the subject *grandma's house: a small white dome with a round airlock door, with grandma waving from the open door*. It cost $0.22 and took about a minute. Top row, Playful 3D as shipped; bottom row, round 1:

![Four Playful 3D tiles, mom, grandpa, boy and house, above the same four redrawn for Red Valley: the people have green skin and two antennae with bead tips, and the house is a white dome on red ground with grandma waving from the airlock door](/img/guides/red-valley-probe.jpg)

What a team would note in its log:

- **Working:** green skin and antennae on every person, at every age, even though the reference pack still showed an Earth mom. The dome, the airlock door and the red ground all came from words alone, and grandma at the door has antennae too.
- **Not yet:** the suits read as sweaters with an orange collar, not one-piece suits. All four skins are the same mid-green, so the probe needs tiles asked for at each end of the range. And `mom` gained a baby nobody asked for.
- **Next round:** describe the suit more plainly, and freeze a reference pack (below) with a Red Valley person in it, so the pack stops showing an Earth mom.

**You say:**

> Note in the log what worked and what didn't. Then change the style prompt so suits are clearly one-piece, and draw the probe again.

There are two levers:

- **The style prompt** fixes what's wrong everywhere: skin tone, clothing, the look of a place.
- **The subjects file** fixes one tile.

Four rules we learned the expensive way:

1. **Never name the use case** ("AAC", "non-verbal") in a style prompt. The model starts drawing medical and accessibility imagery.
2. **Lead with the picture you want;** put prohibitions last and keep them few.
3. **Be specific.** Write "deep brown skin", not the name of a country or a people.
4. **A colour named in a subject beats the style prompt.** If a rule is ignored by a few tiles, read their subjects.

**Freeze a reference pack.** The model holds a style from examples far better than from words. Your set starts with the base's four reference tiles in `claudeBlast/Resources/ReferencePacks/` (`refpack_red_valley_p3d__*.png`), and they show the base's people.

**You say:**

> Make grandpa, hug, house and apple from this round our reference pack, and draw the probe once more with it.

Choose four that are deliberately unrelated: a person, an action, an object and something abstract. Claude resizes them to 256 px and saves them over the four seeded files, keeping the `refpack_red_valley_p3d__<key>.png` names. The app bundles the pack too, so a word someone adds later in the app is drawn the same way.

**Keep a log** of each round: what you changed, why, and what happened. [`imageset-highcontrast-log.md`](https://github.com/marklucovsky/blasterai/blob/main/docs/imageset-highcontrast-log.md) is a real one. Claude can keep it as you go if you ask it to. The log is how the next person can redo your work.

## 6. The full run

**You say:**

> We're happy with the probe. Draw the full red_valley_p3d list with our subjects file. Tell me the count and cost first.

**Claude runs:**

```bash
python3 tools/generate_by_reference.py --set red_valley_p3d \
  --keys-file tools/tile_sets/red_valley_p3d_redraw.txt \
  --subjects-file tools/tile_sets/red_valley_p3d_subjects.json --skip-existing
```

It prints the count and cost and asks before it starts. It runs six drawings at a time, so 600 tiles take about 25 minutes. If your account runs out of credit it stops cleanly; top up and ask Claude to carry on. Draw the whole list with your final prompt and pack, including the probe tiles: a set drawn across three prompts is not one style.

## 7. Review

**You say:**

> Open the review page for the full run, base beside new.

**Claude runs:**

```bash
python3 tools/build_review_page.py --set red_valley_p3d_gi2 --compare playful_3d:Base \
  --label Localized --keys-file tools/tile_sets/red_valley_p3d_redraw.txt
```

This part is yours. You review one card per tile, with the base beside your new one. The keys:

- **Enter** approves and moves on.
- **x** rejects and lets you type why.
- **n** and **p** move between cards.

**Approval means "someone can rely on this."** It's your team's call, not ours.

**Redrawing rejects.** Export the review, then:

**You say:**

> I exported the review. Read why I rejected each tile, fix the subject or the prompt for each, and redraw just those.

Claude reads your reasons, changes the subjects file or the prompt, and redraws those keys with `--key` (or `--quality high` for a stubborn one). Filter the page to "Rejected → fixed, needs re-review" and look again. A redrawn tile always needs a fresh look.

When everything is approved, press **Export Full Review**.

**You say:**

> Everything's approved. Move the approved tiles into the set.

**Claude runs:**

```bash
python3 tools/promote_candidates.py --set red_valley_p3d --review ~/Downloads/review_red_valley_p3d_gi2.json \
  --subjects-file tools/tile_sets/red_valley_p3d_subjects.json
```

Only approved tiles replace the base copies. The subjects they were drawn with are recorded, so a later redraw uses the same words.

## 8. Run it, then send it to us

**You say:**

> Make the app's copies of red_valley_p3d, check them, and run the app on an iPad simulator.

**Claude runs:**

```bash
python3 tools/optimize_tiles.py --set red_valley_p3d --format heic
python3 tools/sync_to_app.py --set red_valley_p3d
python3 tools/check_tileset_drift.py          # should end with a ✓
open claudeBlast.xcodeproj
```

**On the simulator.** In Xcode, pick an iPad simulator and press Run. If Xcode asks about schemes, let it create them. In the app, open Settings → Look, Sound, Feel → Tile Style and pick your set. It is listed as "(incomplete)" until it is marked shippable. Only your own builds list it; TestFlight and App Store builds don't, until we ship it.

**On your own iPad.** In Xcode, select the claudeBlast target, then Signing & Capabilities:

1. Choose your own Team (an Apple ID works).
2. Change the Bundle Identifier to something of yours.
3. Remove the iCloud capability. The app falls back to keeping its data on the device.

These changes are for your machine only. Don't commit them, and tell Claude not to.

**Send it to us.**

**You say:**

> Commit our red_valley_p3d set, push it to my fork, and open a pull request against marklucovsky/blasterai. Leave out my signing changes. Show me what you'll commit first.

The pull request should include:

- the masters (`tools/tile_sets/red_valley_p3d/`, in LFS) and the app's copies (`claudeBlast/TileImageSets/<prefix>_*.heic`);
- your style prompt, reference pack, subjects file, selection (`red_valley_p3d_redraw.json`) and log;
- the catalog entry, still `isShippable: false`;
- the registry entry in `tools/tile_sets/derived_sets.json`;
- the `.gitattributes` line that `derive_set.py` added.

We review it, mark it shippable, and it ships in the next build. Art in our repository is Apache-2.0 like everything else in it.

**A separate app** is the other route: your copy of the code, shipped under your own name. That means your own bundle id, iCloud container, App Store listing and review, merging our updates by hand, and handling model shutdowns yourself. We don't cover it yet. It waits on the design of a localization kit (labels, art and audio as one package), which may make a separate app unnecessary. If you need it now, talk to us first.

---

## New words only your language has

Every tile has a key, the same in every language: `eat`, `breakfast`, `mom`. Your set redraws the picture behind an existing key, so the key doesn't change.

Some words have no English counterpart, such as a local dish or a game. Key them with your language's code in front, the way board links use `sys:`. In Chichewa, *nsima* becomes `ny:nsima`. A colon can't go in a file name, so on disk it is `ny_nsima`. The app doesn't know these keys yet. Until it does, add such a word to a board the way a caregiver adds any word, and tell us the list. It feeds the localization kit's design.

Red Valley's *dust storm*, *dome* and *suit* are different: they are ordinary words our vocabulary lacks. Ask us to add them, or add them to a board in the app.

## When the drawing model is shut off

OpenAI retires image models. gpt-image-1 went on 2026-10-23, and gpt-image-2 goes on 2027-02-10.

**What survives.** Your drawn tiles are files, and they never break. Only new drawings depend on the model, in these tools and in the app's "draw with AI".

**What we do.**
1. Test the replacement.
2. Switch the tools and the app to it.
3. Check that every reference pack still holds its style.
4. Ship a build before the shutoff.

**What you do.** Tell Claude: *"Pull the upstream change, draw our probe again on the new model, and show me it beside our shipped tiles."* Then approve or redo your reference pack, and send it to us.

The reference pack is why this is cheap. The last switch needed no redraw of any shipped tile.

---

## Appendix: the whole conversation

The whole build, as you'd have it with Claude in the desktop app's Code tab. Your words are the quotes; what Claude does follows each. Lines marked ✋ are where you decide or click.

**Day 1: set up**

1. *In Terminal:* `gh auth login`, and your OpenAI key in `~/.zshrc`. Reopen the Claude app.
2. > Fork marklucovsky/blasterai to my GitHub account and clone it here. Pull the LFS art, install the Python packages, and run the prerequisite check.

    Claude forks, clones, installs and runs `check_prereqs.py`, then walks you through each FAIL until all PASS.

**Day 1–2: the spec**

3. ✋ Go through the boards with your local team and take notes.
4. > Here are our notes: […]. Turn them into a spec like the sample in the guide, and start our log with it in docs/imageset-red-valley-log.md.

    Claude drafts the spec and flags anything a model couldn't draw from. ✋ Your team edits it until it's right.

**Day 2: make and choose**

5. > Make a localized set called red_valley_p3d from Playful 3D. Dry run first. Then write the style prompt from our spec and add the catalog entry.

    Claude runs `derive_set.py` twice, writes the style prompt and adds the catalog entry. ✋ Read the style prompt.
6. > Open the tile picker.

    ✋ Select all with people, then the cultural tiles with your team, then trim. Export.
7. > Import my selection and tell me the cost of the full run. Then write subjects for the cultural tiles from our spec; show me each one.

    Claude imports, prints the count and cost, and drafts the subjects file. ✋ Approve or correct each subject.

**Days 3–4: probe**

8. > Probe with the keys from our spec. Cost first, then a review page beside the base.

    Claude shows the cost. ✋ Say yes. It draws a dozen tiles and opens the page.
9. ✋ Look with your team. Say what's wrong:

    > The suits look like sweaters, and every skin is the same green. Note that in the log, change the prompt, and draw again.

    Repeat until the probe is right. Keep an eye on the total.
10. > Make grandpa, hug, house and apple our reference pack, and draw the probe once more.

**Day 4: the run**

11. > Draw the full list. Count and cost first.

    ✋ Say yes. About 25 minutes.

**Day 5: review and ship**

12. > Open the review page for the full run.

    ✋ Approve or reject every tile, giving a reason for each reject. Export.
13. > Read my rejects, fix each subject or the prompt, and redraw just those.

    ✋ Re-review the redrawn tiles. Repeat until everything is approved. Export Full Review.
14. > Move the approved tiles into the set, make the app's copies, check them, and run the app on an iPad simulator.

    ✋ Pick Red Valley under Tile Style and go through the boards.
15. > Commit our set, push it to my fork, and open a pull request against marklucovsky/blasterai. Show me what you'll commit first.

    ✋ Check the list, then say go.

---

A whole new style, such as one for cortical visual impairment, is this same process with every tile redrawn; [Commissioning a tile style](commissioning-a-tile-style.md) covers what changes. The reasoning behind this guide is in [the design note](https://github.com/marklucovsky/blasterai/blob/main/docs/design-localized-image-sets.md).
