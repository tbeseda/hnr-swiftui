import Foundation

@MainActor @Observable
final class AppState {
    var stories: [Story] = []
    var isLoading = false
    var error: String?
    var hoveredURL: URL?
    /// Why the last keyword list fetch failed; nil after a success.
    var remoteConfigError: String?
    /// Stored stories that the next refresh shows above the divider.
    var newStoryCount = 0
    /// IDs displayed before the last refresh, for the unread dot.
    private(set) var previousStoryIDs: Set<String> = []
    /// The snapshot of `storedVerdicts` that the list filters by. Changes only on user action.
    private(set) var verdicts: [String: AIVerdict] = [:]

    private let client = HNClient()
    private var classifier = StoryClassifier(keywords: RemoteConfig.bundled.aiKeywords)
    /// Every qualifying story seen within `storeHorizonSeconds`, persisted.
    private var storedStories: [String: Story] = [:]
    private var storedVerdicts: [String: StoredVerdict] = [:]
    private var classifyTask: Task<Void, Never>?
    /// Below-threshold IDs fetched this session at `checkedMinPoints`.
    private var checkedIDs: Set<Int> = []
    private var checkedMinPoints: Int?

    private static let storeHorizonSeconds = 14 * 24 * 3600

    init() {
        storedStories = Self.loadStore()
        storedVerdicts = Self.loadVerdicts()
    }

    /// Shows stored stories at once and returns the new last-seen story ID.
    func beginRefresh(minPoints: Int, lastSeenStoryID: String) -> String {
        isLoading = true
        error = nil
        newStoryCount = 0
        resetCheckedIDsIfThresholdChanged(minPoints)

        let previousTopID = stories.first?.storyID ?? lastSeenStoryID
        let shown = stories
        syncVerdictSnapshot()
        stories = displayList(minPoints: minPoints)
        // At launch nothing is shown yet, and the store holds what the last session showed.
        previousStoryIDs = Set((shown.isEmpty ? stories : shown).map(\.storyID))
        return previousTopID
    }

    /// Fetches stories, stores the qualifying ones, and shows the store, also when the fetch fails.
    func finishRefresh(minPoints: Int, classify: Bool) async {
        if classify { loadRemoteConfig() }
        do {
            let result = try await client.fetchStories(minPoints: minPoints, checkedIDs: checkedIDs)
            checkedIDs.formUnion(result.belowThresholdIDs)
            for story in result.qualifying {
                storedStories[story.storyID] = story
            }
            pruneStore()
            saveStore()
            saveVerdicts()
        } catch {
            // A newer threshold change cancelled this task and owns `isLoading`.
            if Task.isCancelled { return }
            self.error = error.localizedDescription
        }

        syncVerdictSnapshot()
        stories = displayList(minPoints: minPoints)
        isLoading = false
        if classify { classifyPendingStories() }
    }

    /// Shows the store at a new threshold and fetches only when the threshold went down.
    /// The unread divider and the new-story count do not change.
    func applyThreshold(minPoints: Int, classify: Bool) async {
        let previous = checkedMinPoints
        resetCheckedIDsIfThresholdChanged(minPoints)
        error = nil
        syncVerdictSnapshot()
        stories = displayList(minPoints: minPoints)

        // Both branches set `isLoading`, which a cancelled fetch left on.
        if let previous, minPoints < previous {
            isLoading = true
            await finishRefresh(minPoints: minPoints, classify: classify)
        } else {
            isLoading = false
        }
    }

    /// Stores stories newer than the top displayed story and recounts. Never changes the list.
    func checkForNewStories(minPoints: Int, classify: Bool, hidingAI: Bool) async {
        guard let referenceID = stories.first?.itemID else { return }
        resetCheckedIDsIfThresholdChanged(minPoints)

        let knownIDs = Set(storedStories.keys.compactMap(Int.init).filter { $0 > referenceID })
        if let result = try? await client.fetchNewStories(
            minPoints: minPoints,
            newerThan: referenceID,
            knownIDs: knownIDs,
            checkedIDs: checkedIDs
        ) {
            checkedIDs.formUnion(result.belowThresholdIDs)
            if !result.qualifying.isEmpty {
                for story in result.qualifying {
                    storedStories[story.storyID] = story
                }
                saveStore()
                // Classify before the count, so the badge excludes AI stories while hiding.
                if classify { await classifyNow(result.qualifying) }
            }
            recountNewStories(minPoints: minPoints, hidingAI: hidingAI)
        }

        if classify { classifyPendingStories() }
    }

    func recountNewStories(minPoints: Int, hidingAI: Bool) {
        guard let referenceID = stories.first?.itemID else { return }
        newStoryCount = storedStories.values.count {
            $0.itemID > referenceID
                && $0.points >= minPoints
                && !(hidingAI && storedVerdicts[$0.storyID]?.verdict == .ai)
        }
    }

    private func resetCheckedIDsIfThresholdChanged(_ minPoints: Int) {
        if checkedMinPoints != minPoints {
            checkedIDs = []
            checkedMinPoints = minPoints
        }
    }

    private func displayList(minPoints: Int) -> [Story] {
        storedStories.values
            .filter { $0.points >= minPoints }
            .sorted { $0.itemID > $1.itemID }
    }

    // MARK: - AI classification

    /// Call only on user action: the list must not change from background work.
    func syncVerdictSnapshot() {
        verdicts = storedVerdicts.mapValues(\.verdict)
    }

    /// The latest verdict, for the expanded row. The list filters by `verdicts`.
    func storedVerdict(for storyID: String) -> StoredVerdict? {
        storedVerdicts[storyID]
    }

    /// Stored stories with a current verdict, out of all stored stories.
    var classificationProgress: (classified: Int, total: Int) {
        let classified = storedStories.keys.count { storedVerdicts[$0]?.isCurrent == true }
        return (classified, storedStories.count)
    }

    /// Classifies stored stories without a current verdict, newest first. A no-op while a pass runs.
    func classifyPendingStories() {
        guard classifyTask == nil, StoryClassifier.unavailableReason == nil else { return }

        classifyTask = Task {
            var unsaved = 0
            while !Task.isCancelled, let story = nextPendingStory() {
                await classifyAndStore(story)
                unsaved += 1
                if unsaved >= 25 {
                    saveVerdicts()
                    unsaved = 0
                }
            }
            if unsaved > 0 { saveVerdicts() }
            // `stopClassifying` cleared a cancelled pass, and a newer pass can own the slot.
            if !Task.isCancelled { classifyTask = nil }
        }
    }

    func stopClassifying() {
        classifyTask?.cancel()
        classifyTask = nil
    }

    /// Fetches the keyword lists from GitHub. A failure keeps the current lists.
    func loadRemoteConfig() {
        Task {
            do {
                let config = try await RemoteConfig.fetch()
                classifier = StoryClassifier(keywords: config.aiKeywords)
                remoteConfigError = nil
                reapplyKeywords()
            } catch {
                remoteConfigError = "Couldn't fetch the AI keyword list from GitHub: \(RemoteConfig.describe(error)). Classifying with the last list that loaded."
            }
        }
    }

    /// Runs the keyword stage over stored stories not already AI. Never removes an AI verdict.
    private func reapplyKeywords() {
        var changed = false
        for story in storedStories.values where storedVerdicts[story.storyID]?.verdict != .ai {
            if let verdict = classifier.keywordVerdict(for: story) {
                storedVerdicts[story.storyID] = verdict
                changed = true
            }
        }
        if changed { saveVerdicts() }
    }

    private func classifyNow(_ stories: [Story]) async {
        guard StoryClassifier.unavailableReason == nil else { return }
        for story in stories where storedVerdicts[story.storyID]?.isCurrent != true {
            await classifyAndStore(story)
        }
        saveVerdicts()
    }

    private func classifyAndStore(_ story: Story) async {
        storedVerdicts[story.storyID] = await classifier.classify(story)
    }

    private func nextPendingStory() -> Story? {
        storedStories.values
            .filter { storedVerdicts[$0.storyID]?.isCurrent != true }
            .max { $0.createdAtTimestamp < $1.createdAtTimestamp }
    }

    // MARK: - Store persistence

    private static var storeURL: URL { fileURL("stories.json") }
    private static var verdictsURL: URL { fileURL("verdicts.json") }

    private static func fileURL(_ name: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "HNReader", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: name)
    }

    private static func loadStore() -> [String: Story] {
        guard let data = try? Data(contentsOf: storeURL),
              let stories = try? JSONDecoder().decode([Story].self, from: data) else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: stories.map { ($0.storyID, $0) })
    }

    private func saveStore() {
        guard let data = try? JSONEncoder().encode(Array(storedStories.values)) else { return }
        try? data.write(to: Self.storeURL, options: .atomic)
    }

    private static func loadVerdicts() -> [String: StoredVerdict] {
        guard let data = try? Data(contentsOf: verdictsURL),
              let verdicts = try? JSONDecoder().decode([String: StoredVerdict].self, from: data) else {
            return [:]
        }
        return verdicts
    }

    private func saveVerdicts() {
        guard let data = try? JSONEncoder().encode(storedVerdicts) else { return }
        try? data.write(to: Self.verdictsURL, options: .atomic)
    }

    private func pruneStore() {
        let cutoff = Int(Date().timeIntervalSince1970) - Self.storeHorizonSeconds
        storedStories = storedStories.filter { $0.value.createdAtTimestamp >= cutoff }
        storedVerdicts = storedVerdicts.filter { storedStories[$0.key] != nil }
    }
}
