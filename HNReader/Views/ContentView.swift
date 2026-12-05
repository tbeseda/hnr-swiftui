import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @AppStorage("minPoints") private var minPoints = 35
    @AppStorage("lastSeenStoryID") private var lastSeenStoryID = ""
    @AppStorage("showCommunityPosts") private var showCommunityPosts = true
    @AppStorage("frontPageOnly") private var frontPageOnly = false
    @AppStorage("refreshInterval") private var refreshInterval = 300
    @AppStorage("showDockBadge") private var showDockBadge = true
    @AppStorage("classifyAIStories") private var classifyAIStories = false
    @AppStorage("hideAIStories") private var hideAIStories = false
    @State private var classifierAvailable = false
    @State private var hasLoaded = false
    @State private var showFilters = false
    @State private var visitedIDs: Set<String> = []
    @State private var filterText = ""

    private var classifierEnabled: Bool { classifyAIStories && classifierAvailable }

    private var isHidingAI: Bool { classifierEnabled && hideAIStories }

    /// A filter other than the points threshold narrows the list.
    private var anyFilterActive: Bool { !showCommunityPosts || frontPageOnly || isHidingAI }

    var body: some View {
        Group {
            if appState.isLoading && appState.stories.isEmpty {
                ProgressView("Loading stories...")
            } else if let error = appState.error, appState.stories.isEmpty {
                VStack(spacing: 8) {
                    Text("Failed to load stories")
                        .font(.headline)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Retry") {
                        Task { await refresh() }
                    }
                }
            } else {
                storyList
            }
        }
        .frame(minWidth: 550, minHeight: 400)
        .safeAreaInset(edge: .top, spacing: 0) {
            if classifyAIStories, let message = appState.remoteConfigError {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.bar)
            }
        }
        .overlay(alignment: .bottomLeading) {
            HoveredLinkBar()
        }
        .searchable(text: $filterText, placement: .toolbar, prompt: "Filter")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showFilters.toggle()
                } label: {
                    Label("Filters", systemImage: "line.3.horizontal.decrease.circle")
                        .symbolVariant(anyFilterActive ? .fill : .none)
                }
                .help(anyFilterActive ? "Filters (active)" : "Filters")
                .popover(isPresented: $showFilters, arrowEdge: .bottom) {
                    FilterPopover(
                        classifierAvailable: classifierAvailable,
                        shownCount: filteredStories.count,
                        totalCount: appState.stories.count,
                        aiCount: aiStoryCount
                    )
                }

                Button {
                    Task { await refresh() }
                } label: {
                    if appState.isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .badge(appState.newStoryCount)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(appState.isLoading)
            }
        }
        .task(id: minPoints) {
            // The first run is the launch load. Later runs are threshold changes.
            if hasLoaded {
                await appState.applyThreshold(minPoints: minPoints, classify: classifyAIStories)
            } else {
                hasLoaded = true
                classifierAvailable = StoryClassifier.unavailableReason == nil
                await refresh()
            }
        }
        .task(id: refreshInterval) {
            guard refreshInterval > 0 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(refreshInterval))
                await appState.checkForNewStories(
                    minPoints: minPoints,
                    classify: classifyAIStories,
                    hidingAI: isHidingAI
                )
                updateDockBadge()
            }
        }
        .onChange(of: appState.newStoryCount) {
            updateDockBadge()
        }
        .onChange(of: showDockBadge) {
            updateDockBadge()
        }
        .onChange(of: classifyAIStories) {
            // The user may have just turned on Apple Intelligence.
            classifierAvailable = StoryClassifier.unavailableReason == nil
            if classifierEnabled {
                appState.loadRemoteConfig()
                appState.classifyPendingStories()
            } else {
                appState.stopClassifying()
            }
            appState.recountNewStories(minPoints: minPoints, hidingAI: isHidingAI)
        }
        .onChange(of: hideAIStories) {
            // A user action, so the latest verdicts can apply now.
            if hideAIStories { appState.syncVerdictSnapshot() }
            appState.recountNewStories(minPoints: minPoints, hidingAI: isHidingAI)
        }
    }

    /// Stories after the community, front page, and text filters
    private var visibleStories: [Story] {
        let query = filterText.lowercased()
        return appState.stories.filter { story in
            if !showCommunityPosts && (story.isShowHN || story.isAskHN || story.isLaunchHN) {
                return false
            }
            if frontPageOnly && !story.isFrontPage {
                return false
            }
            if !query.isEmpty {
                return story.title.lowercased().contains(query)
                    || story.hostname?.lowercased().contains(query) == true
            }
            return true
        }
    }

    /// Stories on screen: `visibleStories` minus AI verdicts while hiding
    private var filteredStories: [Story] {
        guard isHidingAI else { return visibleStories }
        return visibleStories.filter { appState.verdicts[$0.storyID] != .ai }
    }

    /// Stories at the current threshold that the classifier marked AI
    private var aiStoryCount: Int {
        appState.stories.count { appState.verdicts[$0.storyID] == .ai }
    }

    private var storyList: some View {
        let stories = filteredStories
        let dividerID = dividerStoryID(in: stories)
        return List {
            ForEach(stories) { story in
                if story.storyID == dividerID {
                    UnreadDivider()
                        .listRowSeparator(.hidden)
                }
                StoryRowView(
                    story: story,
                    isNewlyQualified: isNewlyQualified(story),
                    isVisited: visitedIDs.contains(story.storyID),
                    onVisit: { visitedIDs.insert(story.storyID) }
                )
            }
        }
    }

    /// The first displayed story at or below the last-seen ID, so a hidden last-seen story keeps the divider.
    private func dividerStoryID(in stories: [Story]) -> String? {
        guard let lastSeen = Int(lastSeenStoryID) else { return nil }
        return stories.first { $0.itemID <= lastSeen }?.storyID
    }

    /// Below the divider, and not displayed before the last refresh.
    private func isNewlyQualified(_ story: Story) -> Bool {
        guard !appState.previousStoryIDs.isEmpty, let lastSeen = Int(lastSeenStoryID) else { return false }
        return story.itemID <= lastSeen && !appState.previousStoryIDs.contains(story.storyID)
    }

    private func updateDockBadge() {
        NSApp.dockTile.badgeLabel = showDockBadge && appState.newStoryCount > 0
            ? "\(appState.newStoryCount)"
            : nil
    }

    private func refresh() async {
        lastSeenStoryID = appState.beginRefresh(
            minPoints: minPoints,
            lastSeenStoryID: lastSeenStoryID
        )
        await appState.finishRefresh(minPoints: minPoints, classify: classifyAIStories)

        // First launch: mark the top story seen, so no divider shows.
        if lastSeenStoryID.isEmpty {
            lastSeenStoryID = appState.stories.first?.storyID ?? ""
        }
    }
}

/// Reads `hoveredURL` in its own body, so a hover doesn't re-render the story list.
private struct HoveredLinkBar: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let url = appState.hoveredURL {
            Text(url.absoluteString)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.bar, in: UnevenRoundedRectangle(topTrailingRadius: 6))
        }
    }
}
