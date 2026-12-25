import Foundation

/// A link that joins a video meeting. Only made for recognised meeting services; anything else in
/// an event (which may come from a stranger's invitation) is never offered for opening.
public struct MeetingLink: Sendable, Equatable {
    public let url: URL
    public let service: String

    /// Looks in the event's URL, then its location, then its notes.
    public static func find(url: URL?, location: String?, notes: String?) -> MeetingLink? {
        if let url, let link = MeetingLink(url) { return link }
        for text in [location, notes] {
            if let text, let link = find(in: text) { return link }
        }
        return nil
    }

    /// First meeting link in free text or HTML.
    static func find(in text: String) -> MeetingLink? {
        let text = String(text.prefix(20_000))
        let range = NSRange(text.startIndex..., in: text)
        for match in linkPattern.matches(in: text, range: range) {
            guard let r = Range(match.range, in: text) else { continue }
            let candidate = text[r].replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}*"))
            if let url = URL(string: candidate), let link = MeetingLink(url) { return link }
        }
        return nil
    }

    private static let linkPattern = try! NSRegularExpression(
        pattern: #"\b(?:https?|zoommtg|zoomus|msteams)://[^\s<>"'\\]+"#, options: .caseInsensitive)

    /// nil unless `url` is a join link of a recognised service.
    public init?(_ url: URL) {
        self.init(url, unwrap: true)
    }

    private init?(_ url: URL, unwrap: Bool) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(),
              // "https://zoom.us@example.com" and odd ports are not what an invitation contains.
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443 else { return nil }
        let path = parts.path

        // Outlook wraps links in invitations: check, and open, the link inside.
        if unwrap, scheme == "https", Self.host(host, isIn: "safelinks.protection.outlook.com") {
            guard let inner = parts.queryItems?.first(where: { $0.name == "url" })?.value.flatMap(URL.init(string:)),
                  let link = MeetingLink(inner, unwrap: false) else { return nil }
            self = link
            return
        }

        let service: String?
        switch scheme {
        case "https", "http":
            service = Self.services.first { $0.matches(host: host, path: path) }?.name
        case "zoommtg", "zoomus":
            service = Self.host(host, isIn: "zoom.us") || Self.host(host, isIn: "zoomgov.com") ? "Zoom" : nil
        case "msteams":
            service = host == "teams.microsoft.com" && path.hasPrefix("/l/meetup-join/") ? "Teams" : nil
        default:
            service = nil
        }
        guard let service else { return nil }
        self.url = url
        self.service = service
    }

    private static func host(_ host: String, isIn domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    private struct Service: Sendable {
        var name: String
        var domain: String
        var subdomains = false
        /// Regular expression for the start of the path of a join link, so that help, download and
        /// settings pages on the same host don't count.
        var path: String

        func matches(host: String, path: String) -> Bool {
            (subdomains ? MeetingLink.host(host, isIn: domain) : host == domain)
                && path.range(of: "^" + self.path, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    private static let services: [Service] = [
        Service(name: "Zoom", domain: "zoom.us", subdomains: true, path: "/(j|w|s|my|wc)/."),
        Service(name: "Zoom", domain: "zoomgov.com", subdomains: true, path: "/(j|w|s|my|wc)/."),
        Service(name: "Google Meet", domain: "meet.google.com", path: "/([a-z]{3}-[a-z]{4}-[a-z]{3}|lookup/.)"),
        Service(name: "Teams", domain: "teams.microsoft.com", path: "/(l/meetup-join|meet)/."),
        Service(name: "Teams", domain: "teams.live.com", path: "/meet/."),
        Service(name: "Teams", domain: "teams.microsoft.us", path: "/(l/meetup-join|meet)/."),
        Service(name: "Webex", domain: "webex.com", subdomains: true, path: "/(meet/.|join/.|.*/j\\.php|wbxmjs/joinservice/.)"),
        Service(name: "FaceTime", domain: "facetime.apple.com", path: "/join"),
        Service(name: "GoTo Meeting", domain: "meet.goto.com", path: "/."),
        Service(name: "GoTo Meeting", domain: "global.gotomeeting.com", path: "/join/."),
        Service(name: "Whereby", domain: "whereby.com", subdomains: true, path: "/."),
        Service(name: "Jitsi Meet", domain: "meet.jit.si", path: "/."),
        Service(name: "Amazon Chime", domain: "chime.aws", path: "/[0-9]"),
        Service(name: "Slack", domain: "app.slack.com", path: "/huddle/."),
    ]
}
