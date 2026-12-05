import SwiftUI

/// The toolbar filter panel. Toggles apply immediately; the points threshold applies when the panel closes.
struct FilterPopover: View {
    // Read here, so only this view re-renders as classification progresses.
    @Environment(AppState.self) private var appState
    @AppStorage(.minPoints) private var minPoints
    @AppStorage(.showCommunityPosts) private var showCommunityPosts
    @AppStorage(.frontPageOnly) private var frontPageOnly
    @AppStorage(.classifyAIStories) private var classifyAIStories
    @AppStorage(.hideAIStories) private var hideAIStories
    @FocusState private var pointsFocused: Bool
    @State private var pointsDraft: Int?

    let classifierAvailable: Bool
    let shownCount: Int
    let totalCount: Int
    let aiCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Minimum points") {
                TextField("Points", value: points, format: .number)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 48)
                    .focused($pointsFocused)
                Stepper("Minimum points", value: points, in: 1...1000, step: 5)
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
        .onDisappear {
            if let pointsDraft { minPoints = pointsDraft }
        }
        .onChange(of: hideAIStories) {
            // Hiding needs verdicts, so it turns classification on.
            if hideAIStories { classifyAIStories = true }
        }
    }

    private var points: Binding<Int> {
        Binding(get: { pointsDraft ?? minPoints }, set: { pointsDraft = $0 })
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
