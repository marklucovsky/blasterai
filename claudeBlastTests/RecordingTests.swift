// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  RecordingTests.swift
//  claudeBlastTests
//
//  Recording in the app (docs/design-recorded-audio.md §13): the sound itself
//  (`ClipAudioTests`), and the takes of a word: which plays, what survives a
//  switch, a kit update and a sync, and what travels in a file (`TakeTests`).
//

import Testing
import SwiftData
import Foundation
@testable import claudeBlast

struct ClipAudioTests {
    private let rate = ClipAudio.rate

    /// Room noise at `room` dB with a buzzing "voice" at `voice` dB in `speech`.
    private func take(seconds: Double, speech: ClosedRange<Double>?, voice: Double = -18,
                      room: Double = -65) -> ClipAudio {
        var random = SeededNoise()
        let noise = pow(10, room / 20) * 1.7   // uniform noise: RMS is peak / √3
        let tone = pow(10, voice / 20) * 1.4   // a sine: RMS is peak / √2
        return ClipAudio(samples: (0..<Int(seconds * rate)).map { index in
            let time = Double(index) / rate
            var value = noise * random.next()
            if let speech, speech.contains(time) {
                // Swells like syllables, never to silence.
                value += tone * sin(2 * .pi * 180 * time) * (0.75 + 0.25 * sin(2 * .pi * 4 * time))
            }
            return Float(value)
        })
    }

    private struct SeededNoise {
        var state: UInt64 = 42
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 33) / Double(UInt32.max >> 1) * 2 - 1
        }
    }

    private func decibels(_ samples: ArraySlice<Float>) -> Double {
        10 * log10(samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(max(samples.count, 1)) + 1e-10)
    }

    @Test func trimFindsTheVoiceWithALittleAir() throws {
        let range = try #require(take(seconds: 3, speech: 1.0...1.8).speechRange)
        #expect(abs(range.lowerBound - 0.94) < 0.04 && abs(range.upperBound - 1.86) < 0.04, "\(range)")
    }

    @Test func aPauseBetweenSungWordsIsKept() throws {
        var audio = take(seconds: 4, speech: 0.8...1.4)
        let second = take(seconds: 4, speech: 2.4...3.0)
        for index in audio.samples.indices { audio.samples[index] += second.samples[index] }
        let range = try #require(audio.speechRange)
        #expect(range.lowerBound < 0.8 && range.upperBound > 3.0)
    }

    @Test func theTapOnStopIsTrimmedOff() throws {
        var audio = take(seconds: 3, speech: 0.5...1.2)
        for index in Int(2.8 * rate)..<Int(2.83 * rate) { audio.samples[index] = 0.6 }
        #expect(try #require(audio.speechRange).upperBound < 1.4)
    }

    /// From the first real take (2026-12-31): a microphone silent between
    /// sounds, faint ticks in the room, and the word nine seconds in. The
    /// whole ten seconds were kept.
    @Test func faintSoundsBeforeTheVoiceAreTrimmedOff() throws {
        var audio = take(seconds: 10, speech: 9.0...9.8, voice: -22, room: -90)
        for index in 0..<Int(1.5 * rate) { audio.samples[index] = 0 }
        for start in [2.0, 6.7, 7.3, 8.0] {
            let tick = take(seconds: 10, speech: start...(start + 0.25), voice: -44, room: -120)
            for index in audio.samples.indices { audio.samples[index] += tick.samples[index] }
        }
        let range = try #require(audio.speechRange)
        #expect(abs(range.lowerBound - 8.94) < 0.05 && abs(range.upperBound - 9.86) < 0.05, "\(range)")
    }

    /// A word is a few KB, not 35: the encoder's blank space is taken out,
    /// and the sound is still where the file says it is.
    @Test func aShortClipIsSmallAndStillPlays() throws {
        let audio = take(seconds: 0.6, speech: 0.1...0.5, voice: -16)
        let data = try audio.encoded()
        #expect(data.count < 6_000, "\(data.count)")
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let back = try ClipAudio(contentsOf: url)
        let range = try #require(back.speechRange)
        #expect(abs(range.lowerBound - 0.04) < 0.06 && abs(range.upperBound - 0.56) < 0.06, "\(range)")
        #expect(ClipAudio.withoutPadding(data) == data)
        #expect(ClipAudio.withoutPadding(Data([1, 2, 3])) == Data([1, 2, 3]))
    }

    /// A phrase that fades is still the phrase.
    @Test func aSofterLastWordIsKept() throws {
        var audio = take(seconds: 4, speech: 0.5...1.2, voice: -18)
        let soft = take(seconds: 4, speech: 1.8...2.4, voice: -30, room: -120)
        for index in audio.samples.indices { audio.samples[index] += soft.samples[index] }
        #expect(try #require(audio.speechRange).upperBound > 2.4)
    }

    @Test func silenceIsNothing() {
        #expect(take(seconds: 2, speech: nil).speechRange == nil)
        #expect(ClipAudio(samples: Array(repeating: 0, count: 44_100)).speechRange == nil)
        #expect(ClipAudio(samples: []).speechRange == nil)
        #expect(take(seconds: 0.05, speech: 0...0.05).speechRange == nil, "a double tap")
    }

    @Test func aTakeThatNeverPausesOrARoomTooLoudKeepsTheWholeTake() throws {
        let sung = take(seconds: 2, speech: 0...2)
        let range = try #require(sung.speechRange)
        #expect(range.lowerBound < 0.05 && range.upperBound > 1.95)
        let loud = try #require(take(seconds: 2, speech: 0.5...1, voice: -22, room: -25).speechRange)
        #expect(loud.lowerBound < 0.05 && loud.upperBound > 1.95)
    }

    @Test func levelsComeTogetherWithoutClipping() {
        let quiet = take(seconds: 1, speech: 0...1, voice: -34).leveled()
        let loud = take(seconds: 1, speech: 0...1, voice: -4).leveled()
        #expect(abs(decibels(quiet.samples[...]) + 16) < 3, "\(decibels(quiet.samples[...]))")
        #expect(abs(decibels(loud.samples[...]) + 16) < 3, "\(decibels(loud.samples[...]))")
        for clip in [quiet, loud] { #expect(clip.samples.allSatisfy { abs($0) <= 0.842 }) }
        let hiss = take(seconds: 1, speech: nil, room: -48).leveled()
        #expect(decibels(hiss.samples[...]) < -27, "a quiet room is not brought up to speech")
    }

    @Test func theLongestTakeFitsAndComesBackTheSameLength() throws {
        let take = take(seconds: ClipAudio.maxSeconds, speech: 0.2...19.8)
        let data = try ClipAudio.clip(from: take, range: 0...take.duration)
        #expect(data.count < TileAudioVariant.maxClipSize)
        #expect(abs(try ClipAudio(clip: data).duration - take.duration) < 0.1)

        let short = try ClipAudio.clip(from: take, range: 1.0...1.5)
        #expect(abs(try ClipAudio(clip: short).duration - 0.5) < 0.1)
        #expect(throws: (any Error).self) { try ClipAudio(clip: Data([1, 2, 3])) }
    }

    @Test func theWaveformIsScaledToItsTallest() {
        let peaks = take(seconds: 2, speech: 1...2).peaks(40)
        #expect(peaks.count == 40 && peaks.max() == 1)
        #expect(peaks[..<18].allSatisfy { $0 < 0.1 })
    }

    @Test func theSoundIsFoundApartFromItsAir() throws {
        let sound = try #require(take(seconds: 3, speech: 1.0...1.8).sound)
        #expect(abs(sound.lowerBound - 1.0) < 0.04 && abs(sound.upperBound - 1.8) < 0.04, "\(sound)")
        #expect(take(seconds: 2, speech: nil).sound == nil)
    }
}

/// Which part of a take is kept, and how its ends move.
struct ClipTrimTests {
    private func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.0001 }
    private let new = ClipTrim(duration: 10, sound: 6...7, range: nil)

    @Test func aNewTakeIsCenteredOnItsSound() {
        #expect(new.isCentered)
        #expect(near(new.before, 0.06) && near(new.body, 1) && near(new.after, 0.06) && near(new.total, 1.12))
        #expect(near(new.window.lowerBound, 5.5) && near(new.window.upperBound, 7.5), "close in on a long take")
    }

    @Test func centeredEndsMoveTogetherAndNeverCutTheSound() {
        for wider in [new.moving(.start, by: -0.2), new.moving(.end, by: 0.2)] {
            #expect(near(wider.before, 0.26) && near(wider.after, 0.26))
        }
        for tight in [new.moving(.start, by: 3), new.moving(.end, by: -3)] {
            #expect(tight.range == 6...7)
        }
        let widest = new.moving(.start, by: -9)
        #expect(widest.range == widest.window, "the handles stay on the waveform")
    }

    @Test func aSoundByTheEdgeKeepsWhatAirThereIs() {
        let early = ClipTrim(duration: 3, sound: 0.04...1, range: nil)
        #expect(near(early.before, 0.04) && near(early.after, 0.06))
        let wider = early.moving(.end, by: 0.1)
        #expect(near(wider.before, 0.04) && near(wider.after, 0.16))
    }

    @Test func apartEachEndMovesAloneAndCanCut() {
        var trim = new
        trim.setCentered(false)
        #expect(trim.range == new.range, "turning it off changes nothing")
        #expect(trim.window == 0...10)
        trim = trim.moving(.start, by: 0.5)
        #expect(near(trim.before, 0) && near(trim.body, 0.56) && near(trim.after, 0.06))
        trim = trim.moving(.end, by: -9)
        #expect(near(trim.total, ClipAudio.minSeconds))
        #expect(trim.moving(.start, by: -99).range.lowerBound == 0)
        trim.setCentered(true)
        #expect(trim == new, "turning it on is the automatic trim again")
    }

    @Test func thePartsAddUpWhereverTheEndsAre() {
        var trim = new
        trim.setCentered(false)
        trim = trim.moving(.start, by: -5).moving(.end, by: -4)   // all of it before the sound
        #expect(near(trim.body, 0) && near(trim.before + trim.body + trim.after, trim.total))
    }

    @Test func aSavedClipOpensAsItWasLeft() {
        let even = ClipTrim(duration: 1.12, sound: 0.06...1.08, range: 0...1.12)
        #expect(even.isCentered && even.range == 0...1.12)
        let uneven = ClipTrim(duration: 2, sound: 0.06...1.06, range: 0...2)
        #expect(!uneven.isCentered && uneven.range == 0...2)
        var long = ClipTrim(duration: 10, sound: 6...7, range: 0...10)
        long.setCentered(true)
        #expect(near(long.total, 1.12) && near(long.window.lowerBound, 5.5), "and centering closes in on it")
        let roomy = ClipTrim(duration: 3, sound: 1...2, range: 0...3)
        #expect(roomy.isCentered && roomy.window == 0...3)
    }

    @Test func withNoSoundToFindTheEndsAreApart() {
        for sound in [nil, 0...2.0] {
            var trim = ClipTrim(duration: 2, sound: sound, range: nil)
            #expect(!trim.canCenter && !trim.isCentered && trim.range == 0...2)
            trim.setCentered(true)
            #expect(!trim.isCentered && near(trim.moving(.start, by: 0.5).total, 1.5))
        }
    }
}

extension SerialTests {
@MainActor
@Suite(.serialized)
struct TakeTests {
    private func bytes(_ marker: UInt8) -> Data { Data([0x00, 0x00, 0x00, 0x18, marker] + Array(repeating: marker, count: 32)) }

    private func context() -> ModelContext {
        let context = TestStore.freshContainer().mainContext
        context.insert(TileModel(key: "eat", wordClass: "actions"))
        return context
    }

    private func plays(_ voice: String = "ny:k", recorded: String = "", _ context: ModelContext) -> Data? {
        TileAudioVariant.clip(for: "eat", language: "ny", voice: voice, fallbackVoice: recorded, context: context)
    }

    private func plays(_ context: ModelContext) -> Data? { plays("ny:k", context) }

    @discardableResult
    private func take(_ marker: UInt8, voice: String = "ny:k", use: Bool = true,
                      _ context: ModelContext) -> TileAudioVariant {
        TileAudioVariant.addTake(tileKey: "eat", language: "ny", voice: voice, audioData: bytes(marker),
                                 use: use, context: context)
    }

    private func kitClip(_ marker: UInt8, _ context: ModelContext) {
        TileAudioVariant.upsert(tileKey: "eat", languageRaw: "ny", voiceKey: "ny:k", audioData: bytes(marker),
                                source: "kit:ny-MW", context: context)
    }

    @Test func switchingBetweenTakesAndTheOriginalLosesNothing() throws {
        let context = context()
        kitClip(1, context)
        let first = take(2, context)
        #expect(plays(context) == bytes(2), "a new take plays at once")
        let second = take(3, context)
        #expect(plays(context) == bytes(3) && !first.isInUse)
        TileAudioVariant.useOriginal(for: "eat", language: "ny", voice: "ny:k", context: context)
        #expect(plays(context) == bytes(1), "the kit's own sound is still there")
        TileAudioVariant.choose(first, context: context)
        #expect(plays(context) == bytes(2))
        #expect(TileAudioVariant.takes(for: "eat", language: "ny", voice: "ny:k", context: context).count == 2)
        context.delete(first)
        try context.save()
        #expect(plays(context) == bytes(1), "deleting the take in use goes back to the original")
        #expect(second.audioData == bytes(3))
    }

    @Test func aTakeSavedWithoutUsingStaysQuiet() {
        let context = context()
        take(2, use: false, context)
        #expect(plays(context) == nil)
        #expect(TileAudioVariant.takes(for: "eat", language: "ny", voice: "ny:k", context: context).count == 1)
    }

    @Test func aTakePlaysOnlyWhereItsVoiceDoes() {
        let context = context()
        take(2, context)
        #expect(plays("ny:other", context) == nil)
        #expect(plays("ny:other", recorded: "ny:k", context) == bytes(2), "as the Recorded Voice")
        take(3, voice: "", context)
        #expect(plays("ny:other", context) == bytes(3), "with no voice, every board in the language")
        #expect(plays(context) == bytes(2), "the board's voice comes first")
        #expect(TileAudioVariant.clip(for: "eat", language: "", voice: "", context: context) == nil, "never another language")
    }

    @Test func aVoiceWithSlashesSurvivesTheTakesKey() {
        let context = context()
        let made = take(2, voice: "board:test.example/farm/v2", context)
        #expect(made.voice == "board:test.example/farm/v2" && made.isTake)
        #expect(abs(made.recorded.timeIntervalSinceNow) < 5)
        #expect(plays("board:test.example/farm/v2", context) == bytes(2))
    }

    @Test func voicesCountAWordOnceAndNeverListATake() {
        let context = context()
        kitClip(1, context)
        take(2, context); take(3, context)
        take(4, voice: "", context)
        take(5, voice: "ny:unused", use: false, context)
        let voices = TileAudioVariant.voices(context: context)
        #expect(voices.map(\.voiceKey) == ["ny:k"] && voices.first?.count == 1)
    }

    /// Each device chose while the other was away; both rows arrive.
    @Test func twoDevicesChoicesSettleOnTheLatestAndKeepBoth() throws {
        let context = context()
        let mine = take(2, context), theirs = take(3, context)
        mine.chosen = Date(timeIntervalSince1970: 2_000)
        theirs.chosen = Date(timeIntervalSince1970: 1_000)
        try context.save()
        CloudKitDedupReconciler.reconcile(context: context)
        #expect(plays(context) == bytes(2))
        #expect(TileAudioVariant.takes(for: "eat", language: "ny", voice: "ny:k", context: context).count == 2,
                "sync cleanup keeps every take")
    }

    private func kit(version: String, marker: UInt8) throws -> ExportableKit {
        try JSONDecoder().decode(ExportableKit.self, from: JSONSerialization.data(withJSONObject: [
            "@type": BlasterKitFormat.mediaType, "version": "1.0.0",
            "kit": ["id": "ny-MW", "kind": "language", "version": version, "name": "Chichewa",
                    "language": "ny-MW", "look": "MW", "voice": "ny:k"],
            "labels": ["eat": ["label": "kudya"]],
            "tiles": [["key": "eat", "wordClass": "actions", "displayName": "eat",
                       "audio": [["language": "ny", "voiceKey": "ny:k",
                                  "audioData": bytes(marker).base64EncodedString()]]]],
        ] as [String: Any]))
    }

    @Test func aKitUpdateAndUninstallLeaveTakesAlone() throws {
        let context = context()
        try KitInstaller.install(try kit(version: "1", marker: 1), context: context)
        take(2, context)
        try KitInstaller.install(try kit(version: "2", marker: 7), context: context)
        #expect(plays(context) == bytes(2), "still mine")
        TileAudioVariant.useOriginal(for: "eat", language: "ny", voice: "ny:k", context: context)
        #expect(plays(context) == bytes(7), "and the original is the kit's new one")
        try KitInstaller.uninstall("ny-MW", context: context)
        #expect(plays(context) == nil)
        #expect(TileAudioVariant.takes(for: "eat", language: "ny", voice: "ny:k", context: context).count == 1)
    }

    @Test func aBoardsWordWithARecordingStaysWhenTheBoardGoes() {
        let context = TestStore.freshContainer().mainContext
        for key in ["goat", "eat"] {
            let tile = TileModel(key: key, wordClass: "object")
            tile.sourceID = "test.example/farm"
            context.insert(tile)
        }
        let scene = BlasterScene(name: "Farm")
        scene.sceneID = "test.example/farm"
        scene.pages = [PageSpec(key: "home", tiles: [TileEntry(key: "goat"), TileEntry(key: "eat")])]
        context.insert(scene)
        take(2, context)
        let plan = Footprint.plan(removing: [scene], context: context)
        #expect(plan.tiles.map(\.key) == ["goat"] && plan.clips.isEmpty)
    }

    @Test func aFileCarriesTheTakeInUseAsItsVoice() throws {
        let context = context()
        kitClip(1, context)
        take(2, use: false, context)
        var audio = SceneExporter.storedClips(for: ["eat"], language: "ny", context: context)["eat"]
        #expect(audio?.map(\.audioData) == [bytes(1).base64EncodedString()], "one saved and not used stays home")
        TileAudioVariant.addTake(tileKey: "eat", language: "ny", voice: "ny:k", audioData: bytes(3),
                                 author: "Mark", context: context)
        audio = SceneExporter.storedClips(for: ["eat"], language: "ny", context: context)["eat"]
        #expect(audio?.count == 1 && audio?.first?.voiceKey == "ny:k")
        #expect(audio?.first?.audioData == bytes(3).base64EncodedString())
        #expect(audio?.first?.provenance?.hasPrefix("Recorded in BlasterAI by Mark") == true)
    }

    @Test func aRecordingIsFiledByTheBoardThenTheRecordedVoiceThenNone() {
        let context = context()
        kitClip(1, context)
        let scene = BlasterScene(name: "B")
        scene.languageRaw = "ny-MW"
        context.insert(scene)
        func home(_ recorded: String = "") -> RecordingVoice {
            RecordingVoice.on(scene, kits: [], recordedVoice: recorded, context: context)
        }
        #expect(home() == RecordingVoice(language: "ny", voice: "", origin: .universal))
        #expect(home("ny:k") == RecordingVoice(language: "ny", voice: "ny:k", origin: .recordedVoice))
        #expect(home("en:slp").origin == .universal, "a voice with nothing in this language is another language's")
        scene.voiceKey = "ny:own"
        #expect(home("ny:k") == RecordingVoice(language: "ny", voice: "ny:own", origin: .board))
    }

    @Test func aWordThatGoesTakesItsRecordings() throws {
        let context = context()
        kitClip(1, context)
        take(2, context); take(3, context)
        TileAudioVariant.deleteTakes(of: ["eat"], context: context)
        try context.save()
        #expect(try context.fetch(FetchDescriptor<TileAudioVariant>()).map(\.voiceKey) == ["ny:k"], "takes only")
    }
}
}
