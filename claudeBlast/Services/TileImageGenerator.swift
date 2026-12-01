// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  TileImageGenerator.swift
//  claudeBlast
//
//  Generate a first-pass tile image for a word via the OpenAI images API, styled
//  to match the ACTIVE image set so a generated tile sits alongside the bundled
//  ones (Playful 3D clay, High Contrast, or the flat ARASAAC-style pictogram).
//  The style strings are ported from tools/generate_sets.py so in-app generation
//  matches the offline tile-set workflow. The result is just another source of
//  TileModel.userImageData — callers run it through TilePhotoProcessor and store
//  it like a photo, so it renders everywhere via TileImageResolver and syncs.
//

import Foundation
import UIKit

/// Art that was produced, and why anything missing is missing.
///
/// This used to be a bare `[ImageSetID: UIImage]`, and the reason was thrown
/// away at the point of failure — every path swallowed its error with `try?`.
/// The visible result was a scene-level sheet reporting "Created art for 0 of 2
/// words. Couldn't generate: camera, crowd", which is true and tells a caregiver
/// nothing, and a tile-level button that failed in complete silence. In both
/// cases the answer — the key is out of credit — had been in hand and discarded
/// one stack frame earlier.
///
/// Partial success is normal here and not an error: a style whose base fails
/// contributes nothing while the others still land, and a failed transform ends
/// that style's chain. So the images and the failure are both real at once, and
/// a caller reports what arrived *and* why the rest did not.
struct ArtResult {
    var images: [ImageSetID: UIImage] = [:]

    /// The first refusal encountered, classified.
    ///
    /// First rather than last: a spend limit refuses every subsequent call in
    /// the batch, so the last one is just the same news repeated, while the
    /// first is the one that actually explains the shape of what came back.
    private(set) var failure: OpenAIFailure?

    var isEmpty: Bool { images.isEmpty }
    subscript(id: ImageSetID) -> UIImage? { images[id] }

    /// One sentence for the caregiver, or nil if nothing went wrong.
    var failureMessage: String? { failure?.caregiverMessage }

    mutating func note(_ error: Error) {
        let classified = OpenAIFailure.classify(error)
        if failure == nil { failure = classified }
    }
}

enum TileImageGenerator {
    /// OpenAI images model — `ModelID.image`, so the request and the price table
    /// can't name different models. It always returns base64 and does NOT accept
    /// `response_format`; `quality` is low/medium/high/auto.
    private static let model = ModelID.image
    /// Medium in every style, measured 2026-10-10 against `low` on 47 Classic and
    /// 45 Playful 3D words. Low loses fine detail — teeth, food edges, metallic
    /// shine; in Playful 3D also skin, gradients and cloth drape — 3 of 47
    /// Classic and 9 of 45 Playful 3D tiles failed review. The offline pipeline
    /// can draw Classic at low because every tile there is reviewed and redrawn;
    /// a word added here has no reviewer, so it has to be right first time.
    /// ~$0.063 per drawing with the 256px reference pack.
    private static let quality = "medium" // low | medium | high | auto
    /// Always `opaque`. The gpt-image-2.6 models default to `auto`, which hands
    /// back flat styles (Classic, High Contrast) on a transparent ground — and
    /// that native cut removed white parts of the picture itself on 5 of 20
    /// preview words (the doctor's coat, ball panels, teeth, a glass, the
    /// apple's shine), unrecoverably. A tone edit fed a transparent picture also
    /// grows a dark halo. So every request asks for the ground the style is drawn
    /// on, and `TileCutout` (edge cut + guard) stays the only cut.
    /// `docs/eval/image-model-switch.md`, 2026-11-30.
    private static let background = "opaque"

    /// Generate a square (1024²) image for a word, styled to `imageSet`. Caller
    /// downscales/compresses via TilePhotoProcessor before storing. Throws
    /// OpenAIError on failure.
    /// Soft cap on the optional refinement detail (e.g. "purple tail and mane").
    static let maxDetailLength = 120
    /// Show the character counter only within the last 20% of the cap.
    static var detailCounterThreshold: Int { maxDetailLength * 4 / 5 }

    /// Generate a word's art in each of `styles`, keyed by the set it belongs to.
    ///
    /// ## One base image, N transforms — per style
    ///
    /// **A style is the unit art is generated in.** Each style generates its base
    /// ONCE and then transforms it once per remaining variant, each transform
    /// starting from the previous one's output. That is exactly how the shipped
    /// sets were built (`build_tone_variants.py --chain`), so a word added on
    /// device and a word in the bundle arrive by the same process.
    ///
    /// Generating per *set* instead produced a different picture for each: adding
    /// "swimmer" gave three different swimmers across Light, Medium and Dark —
    /// different poses, different swimsuits, one in a cap. In AAC the figure is
    /// the referent, so a child whose caregiver switches tone would have met a
    /// different person.
    ///
    /// A style with one variant needs no special case; it is the loop with zero
    /// transforms. If Playful 3D ever gains tones, it works here unchanged.
    ///
    /// How many styles and how far into each is `ArtPlan`'s decision, not this
    /// function's — see the note there on why that is one place and not three.
    ///
    /// Returns art per set. A style whose base fails contributes nothing and the
    /// others still land; a transform that fails ends that style's chain there,
    /// since every variant below it would have been derived from the missing one.
    static func generate(displayName: String,
                         wordClass: String,
                         plan: [PlannedStyle],
                         detail: String = "",
                         apiKey: String) async -> ArtResult {
        guard !apiKey.isEmpty else { return ArtResult() }
        var out = ArtResult()

        for planned in plan {
            var image: UIImage
            do {
                image = try await generateBase(displayName: displayName,
                                               wordClass: wordClass,
                                               imageSet: planned.base.id,
                                               detail: detail,
                                               apiKey: apiKey)
            } catch {
                out.note(error)
                continue
            }
            out.images[planned.base.id] = image

            guard planned.needsSkinCheck else { continue }
            let wanted = planned.transforms

            // A picture with no person in it is the same picture in every
            // variant — a white house is a white house at any skin tone. Copy it
            // across rather than transforming, which would invent a person.
            guard await depictsSkin(image, apiKey: apiKey) else {
                for variant in wanted { out.images[variant.id] = image }
                continue
            }

            var from = planned.base.id
            for variant in wanted {
                // Absent rather than falling back to the untransformed image: a
                // set silently populated with the wrong skin tone is the exact
                // failure these sets exist to prevent, and the caller reports
                // what is missing by name.
                do {
                    let next = try await transform(image, from: from, to: variant.id,
                                                   apiKey: apiKey)
                    out.images[variant.id] = next
                    image = next
                    from = variant.id
                } catch {
                    out.note(error)
                    break
                }
            }
        }
        return out
    }

    /// Fill in a style's missing variants for one word, from the art it already
    /// has. No new picture is drawn — this is transforms only.
    ///
    /// This is the other half of stopping at the active variant. A caregiver on
    /// Medium adds twenty-five words and gets Light and Medium art for each; if
    /// she later wants the whole style complete, each word needs Dark and nothing
    /// more. Asking her to predict that up front — a "generate every variant"
    /// setting — makes her pay for Dark before she has ever wanted it, for the
    /// same money. This asks at the moment she actually wants it.
    ///
    /// `existing` is the art the word already has, per set. The walk carries the
    /// last image it has seen, so a gap is transformed from whatever sits above
    /// it, and a word with only base art fills the whole chain. A word with no
    /// base art at all yields nothing: there is nothing to transform, and drawing
    /// a fresh one would be a different picture from the rest of its style.
    ///
    /// Returns only the newly produced art.
    static func fillMissingVariants(style: TileStyle,
                                    existing: [ImageSetID: UIImage],
                                    apiKey: String) async -> ArtResult {
        guard !apiKey.isEmpty else { return ArtResult() }
        guard style.variants.contains(where: { existing[$0.id] == nil }),
              let first = style.variants.compactMap({ existing[$0.id] }).first
        else { return ArtResult() }

        // Same rule as generation: a picture with no person is identical in
        // every variant, so it is copied, never transformed.
        guard await depictsSkin(first, apiKey: apiKey) else {
            var copies = ArtResult()
            for variant in style.variants where existing[variant.id] == nil {
                copies.images[variant.id] = first
            }
            return copies
        }

        var produced = ArtResult()
        var carry: UIImage?
        var from: ImageSetID?

        for variant in style.variants {
            if let have = existing[variant.id] {
                carry = have
                from = variant.id
                continue
            }
            guard let source = carry, let previous = from else { break }
            do {
                let filled = try await transform(source, from: previous,
                                                 to: variant.id, apiKey: apiKey)
                produced.images[variant.id] = filled
                carry = filled
                from = variant.id
            } catch {
                produced.note(error)
                break   // the chain cannot skip a link
            }
        }
        return produced
    }

    /// A style's base art — the raw generation everything else transforms from.
    ///
    /// ## Drawn from the style's reference pack when it has one
    ///
    /// gpt-image-2 does not hold a style from a text description: the Classic
    /// recipe that gave bold flat pictograms on gpt-image-1 comes back thin-lined
    /// and shaded. Showing it a few tiles from the set does hold it, so a style
    /// with a bundled pack (`refpack_<style>__<key>.png`) is drawn through
    /// /images/edits with the pack as repeated `image[]` — reference composition,
    /// the operation `transform` must avoid and this one wants. It is the same
    /// recipe `tools/generate_by_reference.py` used to draw the bundled sets, so a
    /// word added on device lands in the same style as the words that shipped.
    /// A style without a pack (an installed third-party set) keeps text-only.
    private static func generateBase(displayName: String,
                                     wordClass: String,
                                     imageSet: ImageSetID,
                                     detail: String,
                                     apiKey: String) async throws -> UIImage {
        let pack = referencePack(for: imageSet)
        if !pack.isEmpty {
            return try await generateFromReferences(
                pack, prompt: referencePrompt(displayName: displayName, wordClass: wordClass,
                                              imageSet: imageSet, detail: detail),
                imageSet: imageSet, apiKey: apiKey)
        }
        let body: [String: Any] = [
            "model": model,
            "prompt": prompt(displayName: displayName, wordClass: wordClass,
                             imageSet: imageSet, detail: detail),
            "size": "1024x1024",
            "quality": quality,
            "background": background,
            "n": 1,
        ]
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/images/generations")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 60

        return try await UsageContext.$current.withValue(
            UsageContext(cause: .tileImageGenerate, detail: imageSet.rawValue)
        ) {
            try await send(request, cause: .tileImageGenerate,
                           endpoint: OpenAIEndpoint.imagesGenerations)
        }
    }

    /// The bundled reference tiles for an image set's style, in name order so the
    /// request is the same every time. Keyed by `stylePromptKey`, so the Classic
    /// tone variants share Classic's pack. The `__` separator keeps
    /// `high_contrast` from matching `high_contrast_v2`'s files.
    ///
    /// **The bundled bytes cannot be sent as they are.** Xcode's `copypng` step
    /// rewrites every loose bundled PNG into Apple's CgBI variant, which UIKit
    /// reads and nothing else does: OpenAI answered "Invalid image data" and the
    /// first on-device word-add failed. `COMPRESS_PNG_FILES = NO` does not stop
    /// it (tried, 2026-10-10). Each file is decoded and re-encoded to a standard
    /// PNG instead — tens of milliseconds against a 30–60 s image request.
    static func referencePack(for imageSet: ImageSetID) -> [(name: String, data: Data)] {
        let styleKey = ImageSetCatalog.descriptor(for: imageSet)?.stylePromptKey ?? imageSet.rawValue
        let prefix = "refpack_\(styleKey)__"
        return (Bundle.main.urls(forResourcesWithExtension: "png", subdirectory: nil) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                guard let png = UIImage(contentsOfFile: url.path)?.pngData() else { return nil }
                return (url.lastPathComponent, png)
            }
    }

    /// Ported from `tools/generate_by_reference.py:PROMPT`. Keep the two in step.
    private static func referencePrompt(displayName: String, wordClass: String,
                                        imageSet: ImageSetID, detail: String) -> String {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = Self.subject(displayName, wordClass) + (trimmed.isEmpty ? "" : ", \(trimmed)")
        return """
        The reference images are tiles from one AAC pictogram symbol set. Draw ONE new tile \
        for this set showing: \(subject).

        Match the references' drawing style exactly: the same outline weight, the same flat \
        colors, the same level of simplicity, and people drawn the same way the references draw \
        them. Keep only what is needed to read the subject — drop small decorative details. \
        Do not copy any reference's subject into the new tile.

        Draw the whole subject inside the frame with a margin of empty background on every \
        side; nothing is cropped by the edge. Close every shape with its outline, white \
        shapes (coats, paper, clouds) especially.

        The set's style, for reference: \(style(for: imageSet))
        """
    }

    private static func generateFromReferences(_ pack: [(name: String, data: Data)],
                                               prompt: String,
                                               imageSet: ImageSetID,
                                               apiKey: String) async throws -> UIImage {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        appendField("model", model)
        appendField("prompt", prompt)
        appendField("size", "1024x1024")
        appendField("quality", quality)
        appendField("background", background)
        appendField("n", "1")
        // Repeated `image[]` on purpose: these are references, not the picture
        // being edited. See the note on `transform` for why that distinction matters.
        for ref in pack {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"image[]\"; filename=\"\(ref.name)\"\r\n"
                .data(using: .utf8)!)
            body.append("Content-Type: image/png\r\n\r\n".data(using: .utf8)!)
            body.append(ref.data)
            body.append("\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/images/edits")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 120

        return try await UsageContext.$current.withValue(
            UsageContext(cause: .tileImageGenerate, detail: imageSet.rawValue)
        ) {
            try await send(request, cause: .tileImageGenerate,
                           endpoint: OpenAIEndpoint.imagesEdits)
        }
    }

    /// Does this picture contain a person — anything with skin to recolor?
    ///
    /// **A tone transform applied to a picture with no person destroys it.** The
    /// prompt asserts "the figure currently has light skin", and the model obeys
    /// an instruction about a figure by inventing one: adding "White House" gave
    /// a building in Light and a *child eating dinner* in Medium and Dark, and
    /// "speed boat" became a boy eating a sandwich. The prompt cannot be softened
    /// into "recolor any skin you find" — it earns its accuracy by being
    /// specific, and hedging it costs tone precision on the tiles that do have
    /// people.
    ///
    /// So the picture is looked at first. Ported from
    /// `build_tone_variants.py --classify`, which asked exactly this before
    /// refining any of the 552 shipped tiles and copied the rest byte-for-byte.
    /// The offline build needed it for the same reason and I failed to port it.
    ///
    /// ~$0.0004 per call against ~$0.063 per transform it may save, so it pays
    /// for itself on any word without a person in it.
    ///
    /// **Returns false when the check itself fails.** Copying is the safer
    /// wrong answer: an untransformed person is a familiar figure in the wrong
    /// skin tone, while a transformed object is a different picture altogether.
    private static func depictsSkin(_ image: UIImage, apiKey: String) async -> Bool {
        guard let png = image.pngData() else { return false }
        let body = ChatRequest.body(
            model: ModelID.skinCheck,
            messages: [[
                "role": "user",
                "content": [
                    ["type": "text", "text": classifyPrompt],
                    ["type": "image_url",
                     "image_url": ["url": "data:image/png;base64,\(png.base64EncodedString())",
                                   "detail": "low"]],
                ],
            ]],
            // 16, not 3: gpt-6-luna spends 4 completion tokens on "yes", and a
            // truncated answer comes back EMPTY — which reads as "no", so every
            // person would silently keep the default skin tone (probe 2026-10-23,
            // tools/eval/probe_skin_check.py: 20/40 at 3, all the misses empty).
            temperature: 0, maxTokens: 16)
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return false }

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        request.timeoutInterval = 30

        let answer: String? = try? await UsageContext.$current.withValue(
            UsageContext(cause: .tileArtClassify, detail: "")
        ) {
            let (payload, response) = try await OpenAIClient.send(
                request, cause: .tileArtClassify, endpoint: OpenAIEndpoint.chatCompletions)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let text = message["content"] as? String
            else { throw OpenAIError.decodingError("No answer from the art check") }
            return text
        }
        guard let answer else { return false }
        return answer.lowercased().contains("yes")
    }

    private static let classifyPrompt = """
        This is a pictogram from an AAC (augmentative communication) symbol set. \
        Answer with one word, yes or no: does it depict a human being or any \
        human body part with visible skin — a face, hand, arm, or whole figure? \
        Answer no for animals, objects, food, places, and abstract symbols with \
        no person in them.
        """

    /// Apply one variant transform, `from` → `to`, within a style.
    ///
    /// Skin tone is the only transform that exists today, so this is a recolor.
    /// A style whose variants differ some other way would branch here on what
    /// `to` declares — the shape of the call, one image in and one image out, is
    /// what the generation loop depends on and would not change.
    ///
    /// A caregiver on "Classic — Dark" who adds *policeman* gets art drawn in
    /// Classic's style, and Classic is light-skinned — so without this the new
    /// word arrives as the only light-skinned figure in their set. That is exactly
    /// the absence these sets exist to remove.
    ///
    /// ## Why one image and an explicit target, not an exemplar
    ///
    /// The first version passed **two** images to /images/edits — the new art plus
    /// an existing correctly-toned tile as a color swatch — on the reasoning that
    /// a tone cannot be described in words. That shipped and was wrong on both
    /// counts. Multi-image input to gpt-image-1 is *reference composition*, not an
    /// edit of the first image: adding "swimmer" with all styles on came back as
    /// three different swimmers again, and the tone overshot well past the target.
    /// Repeated `image[]` says "here are references, make a picture", which is a
    /// different operation from "modify this picture".
    ///
    /// A single image plus the target as **channel values** is what
    /// `build_tone_variants.py` used to build the 552-tile shipped sets, so it is
    /// the recipe with 500+ reviewed results behind it. The prompt below is ported
    /// from its `chain_prompt`, including the two failure modes review actually
    /// caught: terracotta skin when blue is left unpinned, and blond hair left on
    /// brown skin.
    private static func transform(_ image: UIImage,
                                  from: ImageSetID,
                                  to: ImageSetID,
                                  apiKey: String) async throws -> UIImage {
        guard let target = to.toneTarget else { return image }
        guard let png = image.pngData() else {
            throw OpenAIError.decodingError("Couldn't encode the generated image")
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("model", model)
        appendField("prompt", toneStepPrompt(from: from, to: target))
        appendField("size", "1024x1024")
        appendField("quality", quality)
        appendField("background", background)
        appendField("n", "1")
        // Single `image`, not repeated `image[]` — see the note above.
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"image\"; filename=\"image.png\"\r\n"
            .data(using: .utf8)!)
        body.append("Content-Type: image/png\r\n\r\n".data(using: .utf8)!)
        body.append(png)
        body.append("\r\n".data(using: .utf8)!)
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/images/edits")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 90

        let toned = try await UsageContext.$current.withValue(
            UsageContext(cause: .tileImageRefine, detail: to.rawValue)
        ) {
            try await send(request, cause: .tileImageRefine,
                           endpoint: OpenAIEndpoint.imagesEdits)
        }
        return clampWhite(toned)
    }

    /// Ported from `build_tone_variants.py:clamp_white`, same threshold.
    ///
    /// Each gpt-image-2 edit greys a white background by a few levels, and the
    /// chain compounds it: the first on-device word-add came back with Medium and
    /// Dark tiles on a visibly grey square beside Light's white. Any pixel whose
    /// three channels are all at or above the threshold is snapped to pure white,
    /// so pale skin and a cream shirt are left alone. Returns the input unchanged
    /// if it cannot be rasterised — a slightly grey tile beats a missing one.
    static func clampWhite(_ image: UIImage, threshold: UInt8 = 244) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let width = cg.width, height = cg.height
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let base = ctx.data
        else { return image }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let px = base.bindMemory(to: UInt8.self, capacity: width * height * 4)
        for i in stride(from: 0, to: width * height * 4, by: 4)
        where px[i] >= threshold && px[i + 1] >= threshold && px[i + 2] >= threshold {
            px[i] = 255; px[i + 1] = 255; px[i + 2] = 255
        }
        guard let out = ctx.makeImage() else { return image }
        return UIImage(cgImage: out, scale: image.scale, orientation: image.imageOrientation)
    }

    /// Ported from `build_tone_variants.py:chain_prompt`. Keep the two in step —
    /// the shipped art and a runtime word-add have to land on the same palette,
    /// and they only do so because they ask for the same thing in the same terms.
    private static func toneStepPrompt(from: ImageSetID, to target: ToneTarget) -> String {
        let origin = from.toneTarget?.origin ?? "light skin (#F0B482)"
        return """
        The figure currently has \(origin). Darken the skin ONE STEP to \
        \(target.hex) — RGB red \(target.red), green \(target.green), blue \
        \(target.blue) — a \(target.summary) tone (\(target.label), \
        \(target.fitzpatrick), the \(target.emoji) emoji modifier).

        This is a small, controlled step along a skin-tone scale, not a jump. The \
        result must be clearly darker than \(origin). Land on \(target.hex): blue \
        should be about \(target.bluePercent)% of red and green about \
        \(target.greenPercent)% of red. A tone with too little blue reads as \
        orange, rust or terracotta, which is wrong. Keep it soft and slightly \
        desaturated — a natural skin tone, not a saturated color. Do not go \
        darker than \(target.hex); err lighter if anything.

        HAIR: if the hair is blond, yellow, golden, light brown, or any pale \
        color, you MUST change it to dark brown. Pale hair on brown skin is wrong \
        and is the most common mistake made on this task. Hair that is already \
        dark stays exactly as it is. Keep strong value contrast at the hairline so \
        it reads clearly against the skin, and never tint hair with the skin \
        color. This contrast instruction applies to HAIR ONLY.

        Do NOT adjust the contrast, brightness or value of anything else to suit \
        the new skin tone, and never invert or swap black and white anywhere in \
        the picture. White paper stays white with black print on it. A black \
        shirt stays black; a white shirt stays white. Elements next to skin — \
        sleeves, collars, a held object — are the ones most often wrongly \
        flipped; they must come through untouched.

        Change NOTHING else. Same person, same pose, same facial expression, same \
        hairstyle, same clothing and identical clothing colors, same objects, \
        same background, same black outlines at the same weight, same composition. \
        Do not redraw or restyle. Do not recolor clothing, paper, print, food, \
        bread, wood, sand, or any object — only skin. No text anywhere.
        """
    }

    /// Refine an existing image (image-to-image) via /images/edits: sends the
    /// current image + an instruction so the result keeps the base and applies
    /// just the change — true iterative refinement (each refine builds on the
    /// last image), unlike a fresh text-to-image generation.
    static func edit(baseImage: UIImage, instruction: String, apiKey: String) async throws -> UIImage {
        guard !apiKey.isEmpty else { throw OpenAIError.missingAPIKey }
        // Flattened onto white first: shipped art is cut off its ground, and the
        // edit endpoint would otherwise be handed a picture on nothing and asked
        // to keep "the same background".
        guard let png = baseImage.flattenedOnWhite().pngData() else {
            throw OpenAIError.decodingError("Couldn't encode the base image")
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        appendField("model", model)
        appendField("prompt", editPrompt(instruction: instruction))
        appendField("size", "1024x1024")
        appendField("quality", quality)
        appendField("background", background)
        appendField("n", "1")
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"image\"; filename=\"image.png\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/png\r\n\r\n".data(using: .utf8)!)
        body.append(png)
        body.append("\r\n".data(using: .utf8)!)
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        let url = URL(string: "https://api.openai.com/v1/images/edits")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 90
        return try await send(request, cause: .tileImageRefine,
                              endpoint: OpenAIEndpoint.imagesEdits)
    }

    private static func editPrompt(instruction: String) -> String {
        let inst = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let change = inst.isEmpty ? "Refine the image" : inst
        return "\(change). Keep the same subject, composition, and art style."
    }

    /// Shared: run an images request, surface OpenAI's structured error, decode
    /// the returned image (base64 or URL).
    private static func send(_ request: URLRequest,
                             cause: UsageCause,
                             endpoint: String) async throws -> UIImage {
        let (data, response) = try await OpenAIClient.send(
            request, cause: cause, endpoint: endpoint)
        guard let http = response as? HTTPURLResponse else {
            throw OpenAIError.httpError(statusCode: 0, body: "Invalid response")
        }
        guard http.statusCode == 200 else {
            // The status and the raw body both travel, and that is the point.
            //
            // This used to pull OpenAI's `message` out and throw
            // `OpenAIError.apiError(message)` — a case carrying no status code
            // and no structured fields. `OpenAIFailure.classify` only matches
            // `.httpError`, so every art failure classified as `.transient` and
            // a spend-limited key reported "Couldn't reach OpenAI just now.
            // Check the connection" on a verified 429. Extracting the friendly
            // string destroyed the two fields that say what actually happened.
            //
            // The friendly string is not lost: `OpenAIFailure` parses the same
            // body and hands back better copy, and passes OpenAI's own message
            // through for the refusals where it is genuinely the right thing to
            // show (content policy, invalid parameter).
            throw OpenAIError.httpError(statusCode: http.statusCode,
                                        body: String(data: data, encoding: .utf8) ?? "Unknown error")
        }
        return try await decodeImage(data: data)
    }

    /// Build the prompt as `<style> Subject: <word> (<class>).` — mirroring
    /// tools/generate_sets.py `build_prompt`. The word class is a sense hint so
    /// ambiguous words resolve correctly (e.g. "snack bar (food)" → a granola bar,
    /// "snack bar (place)" → a building).
    private static func prompt(displayName: String, wordClass: String, imageSet: ImageSetID, detail: String) -> String {
        let base = "\(style(for: imageSet)) Subject: \(subject(displayName, wordClass))."
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? base : "\(base) \(trimmed)."
    }

    /// The class as the prompt names it. A cover — a page's or a scene's — is
    /// a `page_link` tile, which says nothing to the model; what it draws is a
    /// topic in one picture.
    static func promptClass(_ wordClass: String) -> String {
        wordClass == PageLink.wordClass ? "a topic, shown as one picture" : wordClass
    }

    /// `cat (animal)`, or just `cat` for a word with no class yet: Unspecified
    /// is a missing answer, and naming it would ask for a picture of one.
    static func subject(_ displayName: String, _ wordClass: String) -> String {
        VocabularyClasses.isUnspecified(wordClass)
            ? displayName : "\(displayName) (\(promptClass(wordClass)))"
    }

    /// Style prefix per image set. Loaded from the shared `image_styles.json`
    /// (the single source of truth, also read by tools/generate_sets.py) so
    /// in-app generation matches the offline tile-set art. Falls back to a short
    /// built-in style only if the bundled file is missing/corrupt.
    private static func style(for imageSet: ImageSetID) -> String {
        // ImageSetID raw values are the JSON keys in image_styles.json (classic
        // carries its own entry — a flat ARASAAC-style pictogram recipe).
        // Look up by the set's declared style key rather than its id: the Classic
        // tone variants have their own ids but are drawn in Classic's style, and
        // `image_styles.json` has no entry under `classic_medium`. Without this
        // every tone-variant word-add would silently take the generic fallback.
        loadedStyles[ImageSetCatalog.descriptor(for: imageSet)?.stylePromptKey ?? imageSet.rawValue]
            ?? fallbackStyle(for: imageSet)
    }

    /// Decoded `image_styles.json` (key → style prefix), loaded once.
    private static let loadedStyles: [String: String] = {
        guard let url = Bundle.main.url(forResource: "image_styles", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }()

    /// Minimal graceful-degradation styles if the JSON is unavailable. The
    /// authoritative long versions live in image_styles.json — keep these short.
    /// Keyed on the descriptor's `stylePromptKey`, not the set id, so the three
    /// Classic tone variants share Classic's style — they differ in skin tone,
    /// not in how the art is drawn — and an installed set falls back to its own
    /// declared style rather than to whichever case happened to be listed last.
    private static func fallbackStyle(for imageSet: ImageSetID) -> String {
        let styleKey = ImageSetCatalog.descriptor(for: imageSet)?.stylePromptKey ?? ""
        switch styleKey {
        case "playful_3d":
            return "3D clay/plasticine sculpture, soft rounded shapes, pastel-bright colors, clean solid-color background, no text. Square format, single clear subject centered."
        case "high_contrast", "high_contrast_v2":
            return "High-contrast pictogram: one bold white subject on a pure solid black background, thick clean lines, no frame, no border, no text. Square format, subject centered."
        default:
            return "Flat 2D AAC pictogram, bold clean outlines, bright saturated solid colors, white background, no text. Square format, single clear subject centered."
        }
    }

    private static func decodeImage(data: Data) async throws -> UIImage {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OpenAIError.decodingError("Response was not JSON")
        }
        // Surface a structured API error if present (content policy, access, etc.)
        if let error = json["error"] as? [String: Any],
           let message = error["message"] as? String {
            throw OpenAIError.apiError(message)
        }
        guard let first = (json["data"] as? [[String: Any]])?.first else {
            throw OpenAIError.decodingError("No image in response")
        }
        // Inline base64 (current default)…
        if let b64 = first["b64_json"] as? String,
           let imgData = Data(base64Encoded: b64),
           let image = UIImage(data: imgData) {
            return image
        }
        // …or a URL to fetch.
        if let urlString = first["url"] as? String, let url = URL(string: urlString) {
            let (imgData, _) = try await URLSession.shared.data(from: url)
            if let image = UIImage(data: imgData) { return image }
        }
        throw OpenAIError.decodingError("No image in response")
    }
}
