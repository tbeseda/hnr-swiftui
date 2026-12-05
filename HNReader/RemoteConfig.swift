import Foundation

/// Config fetched from this repo on GitHub. The bundled copy is the fallback. Unknown keys are ignored.
struct RemoteConfig: Decodable, Sendable {
    static let url = URL(string: "https://raw.githubusercontent.com/tbeseda/hnr-swiftui/main/HNReader/RemoteConfig.json")!
    /// Bump only for a change that an older app can't read.
    static let supportedSchemaVersion = 1

    let schemaVersion: Int
    let aiKeywords: AIKeywords

    /// Traps on a missing or malformed bundled file: that is a build error.
    static let bundled: RemoteConfig = {
        let url = Bundle.main.url(forResource: "RemoteConfig", withExtension: "json")!
        return try! decode(Data(contentsOf: url))
    }()

    /// Throws on network, HTTP status, JSON, schema, and pattern errors.
    static func fetch() async throws -> RemoteConfig {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw RemoteConfigError.httpStatus(http.statusCode)
        }
        return try decode(data)
    }

    private static func decode(_ data: Data) throws -> RemoteConfig {
        let config = try JSONDecoder().decode(RemoteConfig.self, from: data)
        guard config.schemaVersion == supportedSchemaVersion else {
            throw RemoteConfigError.unsupportedSchema(config.schemaVersion)
        }
        return config
    }

    /// One line for the notice. Decoding errors name the key path.
    static func describe(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        switch error {
        case .keyNotFound(let key, let context):
            return "missing \"\(path(context, key))\""
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            return "wrong value at \"\(path(context))\""
        case .dataCorrupted(let context):
            let at = path(context)
            return at.isEmpty ? context.debugDescription : "\(context.debugDescription) at \"\(at)\""
        @unknown default:
            return error.localizedDescription
        }
    }

    private static func path(_ context: DecodingError.Context, _ key: (any CodingKey)? = nil) -> String {
        (context.codingPath + [key].compactMap { $0 }).map(\.stringValue).joined(separator: ".")
    }
}

enum RemoteConfigError: LocalizedError {
    case httpStatus(Int)
    case unsupportedSchema(Int)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code): "HTTP \(code)"
        case .unsupportedSchema(let version): "schema version \(version) needs a newer app"
        }
    }
}

/// Compiled ICU regex keyword lists. `terms` match whole words, case-sensitively;
/// `phrases` and `hosts` match anywhere, case-insensitively.
struct AIKeywords: Decodable, Sendable {
    private let terms: NSRegularExpression?
    private let phrases: NSRegularExpression?
    private let hosts: NSRegularExpression?

    private enum CodingKeys: String, CodingKey {
        case terms, phrases, hosts
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        terms = try Self.compile(container, .terms, wholeWord: true, options: [])
        phrases = try Self.compile(container, .phrases, options: .caseInsensitive)
        hosts = try Self.compile(container, .hosts, options: .caseInsensitive)
    }

    /// Matches a term or a phrase.
    func matches(_ text: String) -> Bool {
        terms.matches(text) || phrases.matches(text)
    }

    func matchesHost(_ host: String) -> Bool {
        hosts.matches(host)
    }

    /// Nil for an empty list, because `(?:)` matches everything.
    private static func compile(
        _ container: KeyedDecodingContainer<CodingKeys>,
        _ key: CodingKeys,
        wholeWord: Bool = false,
        options: NSRegularExpression.Options
    ) throws -> NSRegularExpression? {
        let fragments = try container.decode([String].self, forKey: key)
        guard !fragments.isEmpty else { return nil }
        let body = "(?:" + fragments.joined(separator: "|") + ")"
        do {
            return try NSRegularExpression(pattern: wholeWord ? "\\b\(body)\\b" : body, options: options)
        } catch {
            let bad = fragments.first { (try? NSRegularExpression(pattern: $0, options: options)) == nil } ?? body
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "invalid pattern \"\(bad)\"")
        }
    }
}

private extension Optional where Wrapped == NSRegularExpression {
    func matches(_ text: String) -> Bool {
        self?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
