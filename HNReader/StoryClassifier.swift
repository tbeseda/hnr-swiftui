import Foundation
import FoundationModels

enum AIVerdict: String, Codable, Sendable {
    case ai
    case notAI
    /// No usable model answer. The filter shows these stories.
    case unknown
}

/// The classifier stage that produced a verdict.
enum VerdictSource: String, Codable, Sendable {
    case title
    case model
    case page
}

/// A verdict pinned to the prompt and model versions that produced it.
struct StoredVerdict: Codable, Sendable {
    let verdict: AIVerdict
    /// Nil on verdicts from before prompt version 3.
    let source: VerdictSource?
    let promptVersion: Int
    let modelVersion: String

    var isCurrent: Bool {
        promptVersion == StoryClassifier.promptVersion
            && modelVersion == StoryClassifier.modelVersion
    }
}

/// Classifies a story as AI-topic in three stages: keywords on the title and host, the
/// on-device model on the title, then keywords on the page description. Read AGENTS.md
/// before you change the prompt or the stages.
struct StoryClassifier: Sendable {
    /// Bump when the instructions, the prompt, the stages, or the bundled keyword lists change.
    static let promptVersion = 3

    /// Apple ships distinct on-device models at 26.0, 26.4, and 27.0.
    static var modelVersion: String {
        if #available(macOS 27, *) { return "27.0" }
        if #available(macOS 26.4, *) { return "26.4" }
        return "26.0"
    }

    /// Why the model can't run, or nil when it can.
    static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(.deviceNotEligible):
            return "This Mac doesn't support Apple Intelligence"
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Turn on Apple Intelligence in System Settings"
        case .unavailable(.modelNotReady):
            return "The Apple Intelligence model is still downloading"
        case .unavailable:
            return "Apple Intelligence is unavailable"
        }
    }

    /// Stories older than this skip the page stage.
    static let pageHorizon: TimeInterval = 7 * 24 * 3600

    private static let pageByteLimit = 256 * 1024

    private static let descriptionKeys: Set<String> = [
        "og:description", "twitter:description", "description", "og:title",
    ]

    let keywords: AIKeywords

    private static let pageSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForRequest = 6
        config.httpShouldSetCookies = false
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        config.httpAdditionalHeaders = [
            "User-Agent": "HNReader/\(version) (macOS; +https://github.com/tbeseda/hnr-swiftui)",
            "Accept": "text/html",
        ]
        return URLSession(configuration: config)
    }()

    /// Strict: a generic title gets "no". Rubric adapted from unslop.news (github.com/leiDnedyA/hn-without-ai).
    private static let instructions = """
    You decide whether a Hacker News submission is about artificial intelligence, from its title alone.

    The default answer is no. Answer yes only when the title itself clearly refers to AI:
    - LLMs, chatbots, generative AI, diffusion models, agents, prompting, RAG, embeddings
    - AI companies, models, or products (OpenAI, Anthropic, Claude, GPT, Gemini, Llama, Copilot, Cursor, Midjourney, ...)
    - AI funding, regulation, safety, hype, backlash, job displacement, or AI-generated media
    - Tooling whose primary purpose is building, serving, or running AI models

    Everything else is no: programming languages, developer tools, hardware, operating systems, security, science, business, politics, and products with no AI angle in the title. A vague or generic title is no. Do not guess at AI content that the title does not mention.
    """

    /// The keyword stage alone: an AI verdict on a match, else nil.
    func keywordVerdict(for story: Story) -> StoredVerdict? {
        let hit = keywords.matches(story.title) || story.hostname.map(keywords.matchesHost) == true
        return hit ? verdict(.ai, source: .title) : nil
    }

    func classify(_ story: Story) async -> StoredVerdict {
        if let verdict = keywordVerdict(for: story) { return verdict }

        // Runs alongside the model call. Unawaited after a "yes", so Swift cancels it.
        let recent = Date().timeIntervalSince1970 - Double(story.createdAtTimestamp) < Self.pageHorizon
        async let page: String? = recent ? await pageDescription(of: story) : nil
        let fromModel = await modelVerdict(for: story)
        if fromModel != .ai, let description = await page, keywords.matches(description) {
            return verdict(.ai, source: .page)
        }
        return verdict(fromModel, source: .model)
    }

    private func modelVerdict(for story: Story) async -> AIVerdict {
        let session = LanguageModelSession(instructions: Self.instructions)
        let prompt = """
        Title: \(story.title)
        Site: \(story.hostname ?? "(self post)")
        Is this submission about AI? Answer only yes or no.
        """

        // Refusals, guardrail violations, and context errors all fail open.
        guard let response = try? await session.respond(
            to: prompt,
            options: GenerationOptions(sampling: .greedy)
        ) else { return .unknown }

        let answer = response.content.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if answer.hasPrefix("yes") { return .ai }
        if answer.hasPrefix("no") { return .notAI }
        return .unknown
    }

    /// The description meta tags from the page head, joined, or nil.
    private func pageDescription(of story: Story) async -> String? {
        guard let url = story.url.flatMap(URL.init(string:)),
              url.scheme == "http" || url.scheme == "https",
              let (bytes, response) = try? await Self.pageSession.bytes(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.value(forHTTPHeaderField: "Content-Type")?.contains("html") ?? true
        else { return nil }

        var data = Data()
        let headEnd = Array("</head>".utf8)
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= Self.pageByteLimit { break }
                // `| 0x20` lowercases ASCII letters and leaves `<`, `/`, and `>` unchanged.
                if byte == UInt8(ascii: ">"), data.count >= headEnd.count,
                   data.suffix(headEnd.count).map({ $0 | 0x20 }).elementsEqual(headEnd) {
                    break
                }
            }
        } catch {
            // A connection dropped mid-body still leaves a usable head.
            if Task.isCancelled { return nil }
        }

        let html = String(decoding: data, as: UTF8.self)
        let values = html.matches(of: /<meta\b[^>]*>/.ignoresCase()).compactMap { match -> String? in
            let tag = match.output
            guard let key = tag.firstMatch(of: /\b(?:property|name)\s*=\s*["']([^"']+)["']/.ignoresCase())?.1,
                  Self.descriptionKeys.contains(key.lowercased()),
                  let content = tag.firstMatch(of: /\bcontent\s*=\s*(?:"([^"]*)"|'([^']*)')/.ignoresCase()),
                  let value = content.1 ?? content.2, !value.isEmpty
            else { return nil }
            return String(value)
        }
        return values.isEmpty ? nil : values.joined(separator: "\n").decodingHTMLEntities
    }

    private func verdict(_ verdict: AIVerdict, source: VerdictSource) -> StoredVerdict {
        StoredVerdict(
            verdict: verdict,
            source: source,
            promptVersion: Self.promptVersion,
            modelVersion: Self.modelVersion
        )
    }
}
