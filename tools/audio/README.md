# tools/audio

Word clips for boards. Design: `docs/design-recorded-audio.md`.

| Tool | Does | Needs |
|---|---|---|
| `make_script.py` | Turns a board into a reading list (`script.json` + `script.html`) | Python 3 |
| `split_takes.py` | Cuts one recorded take into per-word clips, with review (`--self-test`) | numpy, ffmpeg |
| `tts_clips.py` | Synthesises per-word clips with Meta MMS-TTS; writes `manifest.json` and `listen.html` | the venv below, ffmpeg |
| `attach_clips.py` | Puts a clip folder onto a board (`audio` entries, `--set-voice`) | Python 3 |

## The venv, for `tts_clips.py`

```bash
python3 -m venv tools/audio/.venv
tools/audio/.venv/bin/pip install torch==2.15.0 transformers==5.26.0 numpy
```

The model (`facebook/mms-tts-nya`, about 145 MB) downloads on first use into the
Hugging Face cache. Synthesis is cached in `tools/audio/.cache/`. Both the venv and
the cache are gitignored.

## Licence

MMS-TTS is CC BY-NC 4.0, so its clips are **not** Apache-2.0. Every clip records
`provenance` and `license`, and `NOTICE` says so too. See `docs/research/tts-chichewa.md`.

## Chichewa boards, end to end

```bash
tools/audio/.venv/bin/python tools/audio/tts_clips.py \
  --board tools/localization/ny-demo/BlasterAI60-ny.blasterboard \
  --voice ny:mms-1 --out tools/localization/ny-demo/audio
python3 tools/audio/attach_clips.py \
  --board tools/localization/ny-demo/BlasterAI60-ny.blasterboard \
  --clips tools/localization/ny-demo/audio/ny-mms-1 --set-voice \
  -o tools/localization/ny-demo/BlasterAI60-ny.blasterboard
```
