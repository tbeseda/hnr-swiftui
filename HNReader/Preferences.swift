import SwiftUI

/// An `@AppStorage` key and its default. Declare every preference here.
struct Preference<Value> {
    let key: String
    let defaultValue: Value
}

extension Preference<Int> {
    static var minPoints: Self { .init(key: "minPoints", defaultValue: 35) }
    /// Seconds between background checks; 0 turns them off.
    static var refreshInterval: Self { .init(key: "refreshInterval", defaultValue: 300) }
}

extension Preference<Bool> {
    static var showCommunityPosts: Self { .init(key: "showCommunityPosts", defaultValue: true) }
    static var frontPageOnly: Self { .init(key: "frontPageOnly", defaultValue: false) }
    static var showDockBadge: Self { .init(key: "showDockBadge", defaultValue: true) }
    static var classifyAIStories: Self { .init(key: "classifyAIStories", defaultValue: false) }
    static var hideAIStories: Self { .init(key: "hideAIStories", defaultValue: false) }
}

extension Preference<String> {
    static var lastSeenStoryID: Self { .init(key: "lastSeenStoryID", defaultValue: "") }
}

extension AppStorage {
    init(_ preference: Preference<Value>) where Value == Int {
        self.init(wrappedValue: preference.defaultValue, preference.key)
    }

    init(_ preference: Preference<Value>) where Value == Bool {
        self.init(wrappedValue: preference.defaultValue, preference.key)
    }

    init(_ preference: Preference<Value>) where Value == String {
        self.init(wrappedValue: preference.defaultValue, preference.key)
    }
}
