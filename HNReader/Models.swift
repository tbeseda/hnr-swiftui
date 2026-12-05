import Foundation

struct Story: Identifiable, Hashable, Sendable, Codable {
    let storyID: String
    let title: String
    let author: String
    let url: String?
    let points: Int
    let commentsCount: Int
    let createdAtTimestamp: Int
    let tags: [String]
    let storyText: String?

    var id: String { storyID }

    /// HN item IDs increase with creation time.
    var itemID: Int { Int(storyID) ?? 0 }

    var isShowHN: Bool { tags.contains("show_hn") }
    var isAskHN: Bool { tags.contains("ask_hn") }
    var isLaunchHN: Bool { tags.contains("launch_hn") }
    var isFrontPage: Bool { tags.contains("front_page") }

    /// Self-post text with HTML stripped and entities decoded
    var plainStoryText: String? {
        guard let storyText, !storyText.isEmpty else { return nil }
        let text = storyText
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .decodingHTMLEntities
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Host without a leading "www."
    var hostname: String? {
        guard let url, let host = URL(string: url)?.host() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var hnURL: URL {
        URL(string: "https://news.ycombinator.com/item?id=\(storyID)")!
    }

    /// The story URL, or the HN discussion for self posts
    var linkURL: URL {
        url.flatMap(URL.init(string:)) ?? hnURL
    }

    /// "5m ago" today, "Tue 14:30" for the past six days, else `postedLabel`. A weekday never repeats.
    var timeLabel: String {
        let date = Date(timeIntervalSince1970: Double(createdAtTimestamp))
        let calendar = Calendar.current
        let daysAgo = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day ?? 0

        switch daysAgo {
        case ...0:
            let elapsed = Int(Date().timeIntervalSince1970) - createdAtTimestamp
            if elapsed < 60 { return "\(elapsed)s ago" }
            if elapsed < 3600 { return "\(elapsed / 60)m ago" }
            return "\(elapsed / 3600)h ago"
        case 1...6:
            return Self.weekdayFormatter.string(from: date)
        default:
            return postedLabel
        }
    }

    var postedLabel: String {
        Self.postedDateFormatter.string(from: Date(timeIntervalSince1970: Double(createdAtTimestamp)))
    }

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE HH:mm"
        return f
    }()

    private static let postedDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// Nil for non-stories and deleted or dead items. Tags come from the title prefix and `isFrontPage`.
    init?(item: HNItem, isFrontPage: Bool) {
        guard item.type == "story",
              item.deleted != true, item.dead != true,
              let title = item.title,
              let time = item.time else { return nil }

        var tags = ["story"]
        let lowered = title.lowercased()
        if lowered.hasPrefix("show hn") { tags.append("show_hn") }
        if lowered.hasPrefix("ask hn") { tags.append("ask_hn") }
        if lowered.hasPrefix("launch hn") { tags.append("launch_hn") }
        if isFrontPage { tags.append("front_page") }

        self.storyID = String(item.id)
        self.title = title
        self.author = item.by ?? ""
        self.url = item.url
        self.points = item.score ?? 0
        self.commentsCount = item.descendants ?? 0
        self.createdAtTimestamp = time
        self.tags = tags
        self.storyText = item.text
    }
}

extension String {
    /// Decodes the HTML entities HN item text and page metadata use
    var decodingHTMLEntities: String {
        replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x2F;", with: "/")
    }
}
