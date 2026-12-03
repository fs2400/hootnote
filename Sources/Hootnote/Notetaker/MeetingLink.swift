import Foundation

/// A Zoom, Teams or Google Meet link, and the page the notetaker opens to join it from a browser.
struct MeetingLink: Equatable {
    enum Service: String {
        case zoom, teams, meet
        var name: String {
            switch self {
            case .zoom: "Zoom"
            case .teams: "Microsoft Teams"
            case .meet: "Google Meet"
            }
        }
    }

    let service: Service
    /// The link as found (unwrapped from Outlook's Safe Links).
    let url: URL
    /// Where the notetaker goes: Zoom's web client for Zoom links, the link itself for Teams, and the
    /// meeting in English for Meet (the join script reads the page's words).
    let joinURL: URL

    init?(_ given: URL) {
        let url = Self.unwrapped(given)
        guard let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        // zoommtg://zoom.us/join?confno=123&pwd=abc (calendar entries sometimes carry the app link).
        if ["zoommtg", "zoomus"].contains(url.scheme?.lowercased() ?? ""),
           let number = query.first(where: { $0.name == "confno" })?.value, Self.isMeetingNumber(number) {
            guard let join = Self.zoomWebClient(host: "zoom.us", number: number, query: query) else { return nil }
            self.init(service: .zoom, url: url, joinURL: join)
            return
        }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }

        if host == "zoom.us" || host.hasSuffix(".zoom.us") || host == "zoomgov.com" || host.hasSuffix(".zoomgov.com") {
            // /j/123 (meeting), /w/123 (webinar), /wc/join/123 (already the web client), /my/name (personal link).
            if parts.count >= 2, ["j", "w"].contains(parts[0]), Self.isMeetingNumber(parts[1]),
               let join = Self.zoomWebClient(host: host, number: parts[1], query: query) {
                self.init(service: .zoom, url: url, joinURL: join)
            } else if parts.count >= 3, parts[0] == "wc", parts[1] == "join" {
                self.init(service: .zoom, url: url, joinURL: url)
            } else if parts.count >= 2, parts[0] == "my" {
                // A personal link only resolves on Zoom's launch page; the notetaker may need a hand there.
                self.init(service: .zoom, url: url, joinURL: url)
            } else {
                return nil
            }
            return
        }

        let teamsHosts = ["teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft", "teams.microsoft.us"]
        if teamsHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            let path = url.path.lowercased()
            guard path.contains("/l/meetup-join/") || path.hasPrefix("/meet/") else { return nil }
            self.init(service: .teams, url: url, joinURL: url)
            return
        }

        // meet.google.com/abc-defg-hij, or /lookup/<nickname> for some company meetings.
        if host == "meet.google.com" {
            let code: String
            if parts.count == 1, Self.isMeetCode(parts[0]) {
                code = parts[0].lowercased()
            } else if parts.count == 2, parts[0] == "lookup",
                      let nickname = parts[1].addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), !nickname.isEmpty {
                code = "lookup/" + nickname
            } else {
                return nil
            }
            guard let join = URL(string: "https://meet.google.com/\(code)?hl=en") else { return nil }
            self.init(service: .meet, url: url, joinURL: join)
            return
        }
        return nil
    }

    private init(service: Service, url: URL, joinURL: URL) {
        self.service = service
        self.url = url
        self.joinURL = joinURL
    }

    /// The first Zoom, Teams or Meet link in some text (a calendar event's notes, the clipboard).
    static func first(in text: String) -> MeetingLink? { all(in: text).first }

    /// Every Zoom, Teams or Meet link in some text, in order, each once.
    static func all(in text: String) -> [MeetingLink] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let link = MeetingLink(url) { return [link] }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var found: [MeetingLink] = []
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let url = match.url, let link = MeetingLink(url), !found.contains(where: { $0.joinURL == link.joinURL }) { found.append(link) }
        }
        return found
    }

    // MARK: - Helpers

    private static func isMeetingNumber(_ s: String) -> Bool {
        (9...12).contains(s.count) && s.allSatisfy(\.isNumber)
    }

    /// Meet's codes are three, four and three letters: abc-defg-hij.
    private static func isMeetCode(_ s: String) -> Bool {
        let groups = s.split(separator: "-", omittingEmptySubsequences: false)
        return groups.map(\.count) == [3, 4, 3] && groups.allSatisfy { $0.allSatisfy { $0.isASCII && $0.isLetter } }
    }

    /// Zoom's browser client for a meeting number, keeping the passcode.
    private static func zoomWebClient(host: String, number: String, query: [URLQueryItem]) -> URL? {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = "/wc/join/\(number)"
        if let pwd = query.first(where: { $0.name == "pwd" })?.value, !pwd.isEmpty {
            c.queryItems = [URLQueryItem(name: "pwd", value: pwd)]
        }
        return c.url
    }

    /// Outlook's Safe Links and Google's redirect wrap the real link in a query parameter.
    private static func unwrapped(_ url: URL) -> URL {
        guard let host = url.host?.lowercased(),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return url }
        let key: String?
        if host.hasSuffix("safelinks.protection.outlook.com") { key = "url" }
        else if (host == "www.google.com" || host == "google.com") && url.path == "/url" { key = "q" }
        else { key = nil }
        guard let key, let inner = items.first(where: { $0.name == key })?.value, let innerURL = URL(string: inner) else { return url }
        return innerURL
    }
}
