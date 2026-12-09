import SwiftUI

/// A problem report or a request for a missing part, started as a new issue
/// on the project's GitHub page with the app and system versions filled in.
/// Nothing is sent until the person submits it there.
@MainActor
enum Feedback {
    /// Where the source, releases and issues are.
    static let repository = URL(string: "https://github.com/bujna94/solderbird")!

    static func reportProblem() {
        compose(title: "Problem: ", body: "**What happened:**\n\n\n**What you expected:**\n\n", label: "bug")
    }

    /// A request for a part the library doesn't have (Help › Suggest a
    /// Part…, or from the library when a search finds nothing, with what
    /// was searched for already in it).
    static func suggestPart(named part: String = "", purpose: String = "") {
        let part = part.trimmingCharacters(in: .whitespacesAndNewlines)
        let purpose = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        compose(
            title: part.isEmpty ? "Part request: " : "Part request: \(part)",
            body: "**Part** (name, part number or a link):\n\(part)\n\n**What for** (optional):\n\(purpose)\n\n",
            label: "part request"
        )
    }

    static func compose(title: String, body: String, label: String) {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        guard var components = URLComponents(url: repository.appending(path: "issues/new"), resolvingAgainstBaseURL: false) else { return }
        components.queryItems = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "body", value: body + "\n---\nSolderbird \(version) for \(Self.device), \(Self.system) \(system)"),
            URLQueryItem(name: "labels", value: label),
        ]
        if let url = components.url { openExternally(url) }
    }

    #if os(macOS)
    private static let device = "Mac"
    private static let system = "macOS"
    #else
    private static let device = "iPad and iPhone"
    private static let system = "iOS"
    #endif
}
