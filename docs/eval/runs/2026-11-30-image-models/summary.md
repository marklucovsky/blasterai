# Image model bake-off — 2026-11-30-image-models

Models: gpt-image-2, gpt-image-2.6-sunburst, gpt-image-2.6-flare. Quality medium, 1024², reference pack via /images/edits (the app's path). Bench: 9 shipped words + 3 new, × 3 styles; tone step Classic → medium on 7 tiles. Judge: gpt-6.1-sol (blind ID from bench + distractors, then clarity and style 1–5 against the pack). Built by `tools/eval/probe_image_models.py`.

## Performance

| model | ok / asked | refusals | latency p50 | p90 | max | output tok (mean) | $/tile mean |
|---|---|---|---|---|---|---|---|
| gpt-image-2 | 43/43 | 0 | 26.6 s | 29.6 s | 91.9 s | 1756 | $0.0627 |
| gpt-image-2.6-sunburst | 43/43 | 0 | 14.9 s | 17.4 s | 17.9 s | 1449 | $0.0537 |
| gpt-image-2.6-flare | 43/43 | 0 | 6.8 s | 7.8 s | 8.2 s | 1449 | $0.0537 |

## Accuracy and style, by style

Blind ID = the judge named the intended word unprompted. `shipped` is today's master (existing words only) — the line to beat. Hist = colour-histogram distance to the shipped master (0 = same palette). Edge = share of the outermost pixels that are not white (cutout risk).

### classic

| model | blind ID | clarity | style | hist→master | dark Δ | border = ground | edge touch | transparent | flaws |
|---|---|---|---|---|---|---|---|---|---|
| shipped | 8/9 | 4.78 | 4.11 | 0 | 0 | | | | 0 |
| gpt-image-2 | 11/12 | 4.33 | 4.17 | 0.38 | 0.07 | 1.00 | 0.00 | 0.00 | 0 |
| gpt-image-2.6-sunburst | 10/12 | 4.50 | 4.25 | 0.52 | 0.06 | 1.00 | 0.00 | 0.61 | 0 |
| gpt-image-2.6-flare | 10/12 | 4.50 | 4.25 | 0.49 | 0.04 | 1.00 | 0.00 | 0.60 | 0 |

### playful_3d

| model | blind ID | clarity | style | hist→master | dark Δ | border = ground | edge touch | transparent | flaws |
|---|---|---|---|---|---|---|---|---|---|
| shipped | 8/9 | 4.67 | 5.00 | 0 | 0 | | | | 0 |
| gpt-image-2 | 10/12 | 4.58 | 5.00 | 0.39 | 0.04 | 0.96 | 0.03 | 0.00 | 1 |
| gpt-image-2.6-sunburst | 10/12 | 4.58 | 4.92 | 0.39 | 0.04 | 0.98 | 0.00 | 0.00 | 0 |
| gpt-image-2.6-flare | 11/12 | 4.58 | 4.92 | 0.40 | 0.03 | 0.94 | 0.05 | 0.00 | 1 |

### high_contrast_v2

| model | blind ID | clarity | style | hist→master | dark Δ | border = ground | edge touch | transparent | flaws |
|---|---|---|---|---|---|---|---|---|---|
| shipped | 8/9 | 4.56 | 3.78 | 0 | 0 | | | | 2 |
| gpt-image-2 | 10/12 | 4.58 | 4.67 | 0.21 | 0.01 | 1.00 | 0.00 | 0.00 | 4 |
| gpt-image-2.6-sunburst | 11/12 | 4.50 | 4.50 | 0.24 | 0.01 | 1.00 | 0.00 | 0.61 | 0 |
| gpt-image-2.6-flare | 10/12 | 4.50 | 4.58 | 0.22 | 0.01 | 1.00 | 0.00 | 0.53 | 0 |

### Misses and flaws

| model | style | word | judge said | clarity | flaws |
|---|---|---|---|---|---|
| gpt-image-2.6-flare | classic | eat | pizza | 5 |  |
| gpt-image-2.6-sunburst | classic | eat | pizza | 5 |  |
| gpt-image-2 | classic | what_happened | what | 2 |  |
| gpt-image-2.6-flare | classic | what_happened | what | 3 |  |
| gpt-image-2.6-sunburst | classic | what_happened | confused | 3 |  |
| gpt-image-2 | high_contrast_v2 | brush_teeth | brush teeth | 5 | background_not_white |
| gpt-image-2 | high_contrast_v2 | eat | pizza | 5 |  |
| gpt-image-2.6-flare | high_contrast_v2 | eat | pizza | 5 |  |
| gpt-image-2 | high_contrast_v2 | help | help | 5 | background_not_white |
| gpt-image-2 | high_contrast_v2 | pizza | pizza | 5 | background_not_white |
| gpt-image-2 | high_contrast_v2 | scissors | scissors | 5 | background_not_white |
| gpt-image-2 | high_contrast_v2 | what_happened | confused | 3 |  |
| gpt-image-2.6-flare | high_contrast_v2 | what_happened | confused | 3 |  |
| gpt-image-2.6-sunburst | high_contrast_v2 | what_happened | confused | 3 |  |
| gpt-image-2 | playful_3d | brush_teeth | brush teeth | 5 | cropped |
| gpt-image-2.6-flare | playful_3d | doctor | doctor | 5 | cropped |
| gpt-image-2 | playful_3d | eat | pizza | 5 |  |
| gpt-image-2.6-sunburst | playful_3d | eat | pizza | 5 |  |
| gpt-image-2 | playful_3d | what_happened | what | 3 |  |
| gpt-image-2.6-flare | playful_3d | what_happened | confused | 3 |  |
| gpt-image-2.6-sunburst | playful_3d | what_happened | what | 3 |  |

## Tone step (Classic → medium, target #BF8F68)

Skin err = RGB distance of the new skin from the target. Lines = how much lighter the black linework got (0 = untouched). Corner min = darkest background corner pixel (255 = still white).

| model | word | skin RGB | skin err | lines lightened | corner min | latency |
|---|---|---|---|---|---|---|
| gpt-image-2 | brush_teeth | [194, 137, 96] | 10.5 | -0.07 | 0.0 | 26.82 s |
| gpt-image-2.6-flare | brush_teeth | [208, 149, 99] | 18.5 | 0.42 | 0.0 | 5.79 s |
| gpt-image-2.6-sunburst | brush_teeth | [197, 142, 103] | 6.5 | 0.29 | 0.0 | 15.82 s |
| gpt-image-2 | doctor | [200, 143, 102] | 9.5 | -0.04 | 252.0 | 34.17 s |
| gpt-image-2.6-flare | doctor | [211, 153, 100] | 22.5 | -0.22 | 252.0 | 7.07 s |
| gpt-image-2.6-sunburst | doctor | [193, 137, 100] | 7.4 | 2.82 | 253.0 | 13.61 s |
| gpt-image-2 | eat | [199, 137, 90] | 17.1 | 0.1 | 249.0 | 26.59 s |
| gpt-image-2.6-flare | eat | [208, 151, 103] | 19.1 | 0.65 | 251.0 | 8.0 s |
| gpt-image-2.6-sunburst | eat | [204, 144, 101] | 13.1 | 0.77 | 253.0 | 17.38 s |
| gpt-image-2 | family | [193, 136, 94] | 12.7 | -4.45 | 253.0 | 28.9 s |
| gpt-image-2.6-flare | family | [218, 155, 100] | 29.6 | -0.07 | 252.0 | 5.43 s |
| gpt-image-2.6-sunburst | family | [202, 144, 98] | 12.3 | -0.88 | 253.0 | 15.64 s |
| gpt-image-2 | help | [196, 138, 96] | 10.5 | -0.57 | 251.0 | 91.86 s |
| gpt-image-2.6-flare | help | [210, 148, 101] | 19.9 | -0.59 | 252.0 | 6.73 s |
| gpt-image-2.6-sunburst | help | [202, 141, 95] | 14.2 | 0.47 | 253.0 | 13.79 s |
| gpt-image-2 | jump | [192, 128, 87] | 22.7 | -0.32 | 251.0 | 28.14 s |
| gpt-image-2.6-flare | jump | [217, 154, 100] | 28.6 | 0.71 | 251.0 | 7.65 s |
| gpt-image-2.6-sunburst | jump | [198, 141, 99] | 8.8 | 0.22 | 253.0 | 15.55 s |
| gpt-image-2 | mom | [193, 131, 91] | 17.7 | -2.02 | 250.0 | 26.04 s |
| gpt-image-2.6-flare | mom | [206, 153, 110] | 18.9 | -1.63 | 252.0 | 5.28 s |
| gpt-image-2.6-sunburst | mom | [199, 142, 102] | 8.3 | -0.58 | 253.0 | 14.1 s |

3 earlier failed attempts were redrawn on a later pass and are not counted above.

Spend: $7.70 (drawing + judging), from response usage.
