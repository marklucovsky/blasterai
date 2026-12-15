import Foundation
import SwiftData

/// Deleting a profile takes what is only that profile's with it: its Me page,
/// its cached sentences and its activity history. Before L2 only the profile
/// record went, and the Me page and history it left had no owner to show them
/// under. Per-object deletes, so the family's other devices follow.
/// docs/design-on-device-artifacts.md, "Rules that follow".
enum ProfileRemoval {
    @MainActor
    static func remove(_ profile: ChildProfile, context: ModelContext) {
        let id = profile.id
        if let me = MeScene.find(profileID: id, context: context) {
            context.delete(me)
        }
        for row in (try? context.fetch(FetchDescriptor<SentenceCache>(predicate: #Predicate { $0.childID == id }))) ?? [] {
            context.delete(row)
        }
        for row in (try? context.fetch(FetchDescriptor<LoggedUtterance>(predicate: #Predicate { $0.childID == id }))) ?? [] {
            context.delete(row)
        }
        for row in (try? context.fetch(FetchDescriptor<LoggedNavigation>(predicate: #Predicate { $0.childID == id }))) ?? [] {
            context.delete(row)
        }
        context.delete(profile)
    }
}
