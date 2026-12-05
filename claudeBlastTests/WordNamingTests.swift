// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Mark Lucovsky
//
//  WordNamingTests.swift
//  claudeBlastTests
//
//  A word's Name (shown) and what it Says (spoken), #167.
//

import Foundation
import SwiftData
import Testing
@testable import claudeBlast

extension SerialTests {
@Suite(.serialized)
struct WordNamingTests {

    private func word(_ key: String, _ name: String) -> TileModel {
        TileModel(key: key, value: name, wordClass: "animal")
    }

    /// Renaming moves what is shown and what is said together.
    @Test func renameMovesNameAndSays() {
        let cat = word("cat", "cat")
        #expect(cat.rename(to: "kitty"))
        #expect(cat.name == "kitty")
        #expect(cat.value == "kitty")
        #expect(cat.key == "cat")
    }

    /// A blank rename changes nothing.
    @Test func blankRenameIsRefused() {
        let cat = word("cat", "cat")
        #expect(!cat.rename(to: "  "))
        #expect(cat.name == "cat")
    }

    /// Once Says is set apart, a rename leaves it alone; clearing it follows the name again.
    @Test func saysSetApartSurvivesRename() {
        let name = word("siobhan", "Siobhan")
        name.setSays("shiv on")
        #expect(!name.saysFollowsName)
        name.rename(to: "Siobhán")
        #expect(name.name == "Siobhán")
        #expect(name.value == "shiv on")
        name.setSays("")
        #expect(name.value == "Siobhán")
        #expect(name.saysFollowsName)
    }

    /// A placement label is shown, and spoken too while Says follows the name.
    @Test func placementLabelIsShownAndSpoken() {
        let dog = word("dog", "dog")
        #expect(dog.name(label: "puppy") == "puppy")
        #expect(dog.spoken(label: "puppy") == "puppy")
        #expect(dog.name(label: "") == "dog")
        #expect(dog.name(label: nil) == "dog")
        dog.setSays("doggy")
        #expect(dog.spoken(label: "puppy") == "doggy")
    }

    /// The tray chip reads the name; the sentence reads what is said.
    @Test func selectionCarriesNameAndSays() {
        let dog = word("dog", "dog")
        dog.setSays("doggy")
        let plain = TileSelection(from: dog)
        #expect(plain.name == "dog")
        #expect(plain.value == "doggy")
        let labelled = TileSelection(from: word("dog", "dog"), label: "puppy")
        #expect(labelled.name == "puppy")
        #expect(labelled.value == "puppy")
        #expect(labelled.key == "dog")
    }

    /// A record from before both fields were always written still has a name.
    @Test func emptyDisplayNameFallsBackToValue() {
        let old = word("cup", "cup")
        old.displayName = ""
        #expect(old.name == "cup")
        #expect(old.saysFollowsName)
    }

    /// A vocabulary update relabels only words still carrying the old default,
    /// so a caregiver's rename survives it.
    @Test @MainActor func renameSurvivesVocabularyRelabel() throws {
        let container = TestStore.freshContainer()
        let context = ModelContext(container)
        let tv = word("tv", "tv")
        tv.isSystem = true
        context.insert(tv)
        let i = word("i", "i")
        i.isSystem = true
        i.rename(to: "me myself")
        context.insert(i)
        try context.save()

        let vocab = [TileModelCodable(key: "tv", wordClass: "object", label: "TV"),
                     TileModelCodable(key: "i", wordClass: "people", label: "I")]
        _ = BootstrapLoader.applyBundledLabels(vocab, context: context)
        #expect(tv.name == "TV")
        #expect(i.name == "me myself")
        #expect(i.value == "me myself")
    }

    /// Changing what a word says evicts cached sentences built from it, and no others.
    @Test @MainActor func saysChangeEvictsOnlyThatWordsSentences() throws {
        let container = TestStore.freshContainer()
        let context = ModelContext(container)
        let dog = TileSelection(key: "dog", value: "dog", wordClass: "animal")
        let cat = TileSelection(key: "cat", value: "cat", wordClass: "animal")
        let eat = TileSelection(key: "eat", value: "eat", wordClass: "actions")
        context.insert(SentenceCache(tiles: [dog, eat], stage: .one, sentence: "The dog eats."))
        context.insert(SentenceCache(tiles: [cat, eat], stage: .one, sentence: "The cat eats."))
        try context.save()

        TileModel.evictCachedSentences(using: "dog", in: context)
        try context.save()
        let left = try context.fetch(FetchDescriptor<SentenceCache>())
        #expect(left.count == 1)
        #expect(left.first?.tileKeys.contains("cat") == true)
    }
}
}
