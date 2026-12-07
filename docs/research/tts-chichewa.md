# Chichewa TTS for bulk word clips

Stage 6 of the Malawi prep. Session 22, researched 2026-12-05.

## Framing

iOS has no Chichewa voice, so a Chichewa board is silent unless its words
carry clips (docs/design-recorded-audio.md). Human recordings are the end
state. A synthetic voice gets the pilot talking first: clips generated once,
on a developer machine, then shipped inside the board like any recording, under
their own voice key. The app never calls a TTS service.

## Assumptions

- Generated audio is shipped to families, so the provider's terms must allow
  storing and redistributing the output, **in an app used by children**.
- A native speaker judges quality. We can't.
- A synthetic voice is replaced, not patched, when the team records: the
  board's `voiceKey` moves to the human voice and the newest-clip fallback
  covers any word not yet recorded.

## Non-goals

- Live or on-device TTS in the app (Say It / MLX).
- Generated sentences as audio.

## Findings

Only three engines speak Chichewa. Each has a licence problem.

| Engine | Chichewa | Can the clips ship in a children's app? | Cost for ~1,200 words |
|---|---|---|---|
| **Meta MMS-TTS `facebook/mms-tts-nya`** (open, runs locally) | A dedicated model, one speaker | **CC-BY-NC-4.0.** No age clause. Clips ship under their own NC notice with credit to Meta's MMS, separate from Apache-2.0. Whether a model licence binds its output is unsettled. | Free |
| **ElevenLabs Eleven v3** | Listed as "Chichewa (ny)" (v3 only) | You own the output on a paid plan, but their use policy prohibits apps directed at under-18s **unless they approve it in writing**. | about $1 |
| **Gemini Flash TTS** (Gemini API) | "Nyanja" listed, language auto-detected | **No.** The terms forbid use in an application "directed towards or likely to be accessed by" under-18s, with no exception. | under $0.50 |

**Ruled out**, because they don't offer Chichewa TTS:

- Azure (speech-to-text only);
- Google Cloud TTS (Chirp 3 HD, Cloud Gemini-TTS);
- OpenAI TTS;
- Piper;
- Lelapa (South African languages);
- Intron (Hausa only).

Spitch, Polly, Cartesia, Speechify and PlayHT advertise no Chichewa (not checked in depth). CLEAR Global's XTTS and YourTTS Chichewa fine-tunes publish no licence.

Quality is unknown for all three. MMS was trained on read religious text, so
its delivery may sound like scripture reading. ElevenLabs has no native
Chichewa voice, so an accent is likely.

## Decision (Mark, 2026-12-05)

- **The pilot ships MMS clips.** Voice key `ny:mms-1`. The clips carry a CC-BY-NC-4.0 notice and credit to Meta's MMS, in the kit and in `NOTICE`.
- **Mark asks ElevenLabs for written approval** for a free AAC app for non-verbal children. If approved, a v3 voice is generated as `ny:el-<voice>`, and the board's `voiceKey` switches to it.
- **The team's own recordings replace both** when they exist.

## Sources

- https://huggingface.co/facebook/mms-tts-nya
- https://elevenlabs.io/docs/overview/models, https://elevenlabs.io/use-policy, https://elevenlabs.io/terms-of-use
- https://aistudio.google.com/docs/speech-generation, https://aistudio.google.com/docs/terms
- https://learn.microsoft.com/en-us/azure/ai-services/speech-service/language-support?tabs=tts
- https://huggingface.co/collections/CLEAR-Global/chichewa-tts-models-68249e22f699f8626e31177b
