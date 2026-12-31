# Kits: giving someone access, and commissioning a new one

Draft for review, 2026-12-21. It covers how a review link is given today (ny-MW), what a second kit (ja-JP) looks like end to end, and the questions to ask when commissioning one.

## Framing

A kit is a language (and optionally a look) for BlasterAI's boards. It is built from a private repo (`blasterai-kits`) and reviewed by people in the country on `review.blasterai.app`. ny-MW is the only kit so far, and its tooling grew around it. A second kit, ja-JP, tests whether the tooling is really per-kit: its own link, rounds, review PRs and releases, reviewed by someone other than Mark.

## Assumptions

1. Commissioning is Mark's act. A person asks, and Mark decides and starts the kit. Nobody creates a kit from the site.
2. A reviewer never needs a GitHub account. They have a link, and the site posts their answers into a review PR that Mark merges.
3. Secrets stay with Mark. Review tokens, the Cloudflare token and the OpenAI key are set by Mark, never pasted into chat or committed.
4. One site serves every kit. A link can be limited to some kits.
5. Machine translation is an acceptable starting point for any language, labelled as machine until a person approves it.

## 1. A review link today (ny-MW)

**How it works.** A link is `https://review.blasterai.app/<kit>/#t=<token>`. The site keeps the token the first time it's opened and takes it out of the address bar, so afterwards the bookmark is just the site. It asks `/api/me` who the token belongs to: it fills in the reviewer's name, opens their kit's current round, and shows a banner for each open review PR of that kit.

Tokens live in one Cloudflare Pages variable, `REVIEW_TOKENS`, on the `blasterai-review` project:

```json
{
  "<token>": "Mark",
  "<token>": { "name": "Amara", "kits": ["ny-MW"] }
}
```

A plain name opens every kit. `{name, kits}` limits the link to those kits: other kits' rounds and review PRs are refused or hidden.

**Steps (all Mark, by hand):**
1. Make a token, e.g. `python3 -c "import secrets; print(secrets.token_urlsafe(16))"`.
2. In the Cloudflare dashboard: Pages › blasterai-review › Settings › Variables › `REVIEW_TOKENS`. Add the entry and save.
3. Redeploy. A Pages variable takes effect only on the next deployment: retry the latest one, or merge anything to `blasterai-kits` main.
4. Send the person the link, once.
5. To revoke: delete the entry and redeploy. Their answers already sent stay in the repo.

**What's weak about it:**
- Editing JSON in a dashboard text box. One bad comma breaks every link at once.
- Nothing records who has a link except the variable itself, which can't be read back at all if it's stored encrypted.
- Forgetting step 3 is silent: the new link just says "not valid".
- No tool for it. Everything else in the kit flow is a tool or a workflow.

**Built (2026-12-21):** `tools/review_link.py`, run by Mark on his own wrangler and gh logins.
- `add "Amara" --kits ny-MW` makes the token, rewrites the secret (production and preview), runs the kit repo's `main.yml` to redeploy, and prints the link to send.
- `list` shows who has a link and for which kits. `revoke "Amara"` takes it back. `check "Amara"` asks the live site whether it accepts the link yet.
- The list itself is `~/.config/blasterai/review-links.json` on Mark's Mac (mode 600), because a secret can't be read back. That file is the record of who can review what. It is not in the repo: it holds the keys.
- The first time: `import` the secret's current JSON from standard input, or re-`add` everyone and send new links. The first push replaces the secret, so a link not in the file stops working.

## 2. ja-JP end to end

### Access

Same site, same mechanism. Mark's contact in Japan gets a link limited to `ja-JP`: `https://review.blasterai.app/ja-JP/#t=…`.
- They see only ja-JP. Their sends become `reviews/ja-JP/<version>/…` on branch `review/ja-JP-<version>`, a review PR separate from ny-MW's.
- Mark's own link (a plain name) sees both. With more than one kit and none named in the address, the site shows a "Which project?" chooser.
- They can't see ny-MW's rounds, PRs or names. ny-MW's reviewers can't see theirs.

### The life of the kit

| Step | Who | What happens | Exists today? |
|---|---|---|---|
| 1. Intake | Mark, with the requester | The questions in §3 answered | No: this doc |
| 2. Start the kit | Mark runs a tool | `kits/ja-JP/kit.json` (id, language, name, goal, boards, voice, authorName), an empty `words.csv` and `machine/labels.csv`, sent as a kit change PR | No: by hand for ny-MW; proposed `tools/new_kit.py` |
| 3. Machine starting point | Mark runs `translate-kit` (his key, about $0.50) | Every word gets a machine label, marked "machine" on the site | Partly: `translate_kit.py` knows only Chichewa |
| 4. First round | CI | Merging publishes `ja-JP/<version>` on the site | Yes, if every step loops over `kits/*` |
| 5. Link | Mark | `review_link.py add … --kits ja-JP` | Yes |
| 6. Review | Translator | Approve, fix, flag; or export a sheet, fill it in, import it; Send | Yes |
| 7. Accept | Mark | Reads the review PR summary and merges | Yes |
| 8. Try it | Mark | Build kit › internal → a test kit on a device | Yes (the kit is an input; the default is ny-MW) |
| 9. Release | Mark | Build kit › release → published; the next round opens | Yes |

### Gaps a second kit will hit

*Closed by L4′ (below), except the script choice, which is a question for each kit.*

- **The site says "Chichewa" and "Malawi" in its own words:** 28 and 25 places in `review/app.js`. These must come from the kit (its language name, its look's name, or "BlasterAI's pictures" when it has no look).
- **`translate_kit.py`:** its language table has only `ny`, and the prompt asks for "a word a Malawian parent or teacher would say". It needs a per-language entry: name, audience, script rules.
- **A kit with no look.** ja-JP may start with BlasterAI's own pictures. The Look tab, picture scope and "Malawi pictures" card all assume a look. With no look they should go, not show zeros.
- **Japanese labels have no spaces.** The new two- and three-line tile labels wrap at spaces, so a long Japanese label would shrink rather than wrap. Japanese needs breaking between characters (with the usual rules about small kana and punctuation), in the app and on paper.
- **Script choice.** For young children, hiragana is usual; kanji with furigana for older ones. That's a kit decision (§3), and it may mean two labels per word (written, and how it's read), which `says` already half covers.
- **Workflows default to ny-MW.** Harmless, but Build kit and Translate kit should list the kits rather than default to one.
- **Voice.** iOS has good Japanese voices, so runtime TTS covers ja-JP from day one, and recorded sounds are optional. That's a kit setting (sound not required), as decided for kits generally.

## 3. Commissioning: the questions to ask

The answers become `kits/<id>/kit.json` plus an `intake.md` kept beside it, so a kit always records why it is the way it is.

**The language**
1. Language and region (e.g. ja-JP). Its name in English, and in itself (日本語).
2. Script: which writing system on the tiles, for which ages (hiragana only; kanji with readings; mixed)? Is there a common AAC convention there already?
3. Words with no English equivalent that a board here needs (like *nsima* for Malawi). These become the kit's own words.

**Who it's for**
4. The users: ages, settings (home, school, clinic), and whether boards will be printed.
5. Who will use the app with them (parents, teachers, therapists), and in which language they read the caregiver screens.

**The pictures**
6. Are BlasterAI's pictures right as they are, or do people, food, homes and clothes need a local look? (A look is a much bigger job: a description, drawing rounds and review.)
7. If a look is wanted: which words matter most to get right first?

**The voice**
8. Is the device's own voice acceptable? Any voices to avoid?
9. Do they want recorded voices for some words (names, local words)?

**The people**
10. Who reviews, and in what role: translator, therapist, parent? Who has the final say when two disagree?
11. How each reviewer should be named in the record (it appears in the review PRs).
12. Do they agree to their contributions being released with BlasterAI under Apache-2.0, credited as the kit's author (`authorName`)?

**The goal and the release**
13. One or two sentences: what this kit is for and who it serves. This becomes the kit's goal, the first thing reviewers approve.
14. What "ready" means to them: every word approved, or the core pages first?
15. Machine translation as the starting point: OK? (It costs about $0.70 a language on the kit's key and is marked "machine" until a person approves each word.)

**Who pays**
16. Who pays for this kit's translation and drawing: BlasterAI, or an OpenAI account of theirs? (Each kit has its own key. An account of theirs can replace it at any time.)
17. The most one run may spend, for drawing and for translation. ($5 and $2 unless they say otherwise; `maxUsd` in `kit.json`.)

## The stage that did this (L4′, December 2026)

1. `tools/new_kit.py`: the intake answers → a kit change PR, with `intake.md` and, for a new look, a description to write on the site.
2. `tools/review_link.py`: links, given and taken back.
3. The site's words come from the kit (`languageName`, `nativeName`, the look's name). A look nobody has described yet is a normal state.
4. `translate_kit.py` per language, with a ja entry: hiragana, loanwords in katakana.
5. Labels in scripts without spaces wrap between characters, in the app, in its PDF, and on the kit site (`LabelBreaks.swift`).
6. A kit whose `speech.runtimeTTS` is `"device"` speaks in the browser's own voice on the kit site, and says so when the device has none.

Then: intake with the contact, their review link, the first send.

## Who can open what (L6, December 2026)

The server checks every file, so knowing an address is not enough:

| | Opens for |
|---|---|
| A round: its words, notes, names, pictures | a link for that kit |
| A released kit's site (Talk, Print) | anyone, unless the kit says `"access": {"player": "link"}` |
| A kit's site before its first release | a link for that kit, unless it says `"public"` |
| The kit directory (L7): the released file of each listed kit | anyone |

A kit is built from the review site: its Start page has **Build a test kit** and **Release**, only for a link that opens every kit. They start the kit repo's `build-kit.yml`.

A kit is in the directory only when its `kit.json` says `"access": {"app": "listed"}`. The setting is apart from the player's, and a test build is never listed. See "The directory" in [design-localization-packs.md](design-localization-packs.md).
