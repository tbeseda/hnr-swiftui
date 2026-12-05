import SwiftUI

/// The toolbar filter panel. Filters apply immediately.
struct FilterPopover: View {
    // Read here, so only this view re-renders as classification progresses.
    @Environment(AppState.self) private var appState
    @AppStorage("minPoints") private var minPoints = 35
    @AppStorage("showCommunityPosts") private var showCommunityPosts = true
    @AppStorage("frontPageOnly") private var frontPageOnly = false
    @AppStorage("classifyAIStories") private var classifyAIStories = false
    @AppStorage("hideAIStories") private var hideAIStories = false
    @FocusState private var pointsFocused: Bool

    let classifierAvailable: Bool
    let shownCount: Int
    let totalCount: Int
    let aiCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Minimum points") {
                // Commits on Enter or focus loss, so typing "100" doesn't fetch at 1 and 10.
                TextField("Points", value: $minPoints, format: .number)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 48)
                    .focused($pointsFocused)
                Stepper("Minimum points", value: $minPoints, in: 1...1000, step: 5)
                    .labelsHidden()
            }

            Toggle("Community posts", isOn: $showCommunityPosts)
            Toggle("Front page only", isOn: $frontPageOnly)

            if classifierAvailable {
                Toggle(isOn: $hideAIStories) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hide AI stories")
                        Text(aiStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            Text("Showing \(shownCount) of \(totalCount)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 260)
        // macOS focuses and selects the points field after the popover opens; see AGENTS.md.
        .task {
            try? await Task.sleep(for: .milliseconds(150))
            pointsFocused = false
        }
        .onChange(of: hideAIStories) {
            // Hiding needs verdicts, so it turns classification on.
            if hideAIStories { classifyAIStories = true }
        }
    }

    private var aiStatus: String {
        guard classifyAIStories else {
            return "Classifies titles on this Mac, and reads page descriptions for the past week's stories"
        }
        let progress = appState.classificationProgress
        if progress.classified < progress.total {
            return "Classifying \(progress.classified) of \(progress.total) stories"
        }
        return "\(aiCount) of \(totalCount) stories are AI"
    }
}
