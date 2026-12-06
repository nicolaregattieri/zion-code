import Foundation
import Network
import Observation

/// Knows whether the Mac has internet, so the chat skips online tools
/// instead of failing on them, and the composer can say it is offline.
/// Starts watching on first use.
@MainActor
@Observable
final class NetworkStatus {
    static let shared = NetworkStatus()

    /// What the composer shows. Follows the network path.
    private(set) var isOffline = false

    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let offline = path.status != .satisfied
            OfflineFlag.setPathOffline(offline)
            Task { @MainActor in
                NetworkStatus.shared.isOffline = offline
            }
        }
        monitor.start(queue: DispatchQueue(label: "zion.network-status"))
    }

    /// Makes sure the watcher is running.
    func start() {}
}

/// The same answer for code off the main actor (tool dispatch). Offline when
/// the network path is down, or when a web call failed for lack of internet
/// in the last minute (Wi-Fi up but no internet behind it).
enum OfflineFlag {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pathOffline = false
    nonisolated(unsafe) private static var lastFailure: Date?
    nonisolated(unsafe) private static var forced: Bool?

    private static func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// How long a failed web call keeps the chat in offline mode.
    static let failureWindow: TimeInterval = 60

    static var isOffline: Bool {
        locked {
            if let forced { return forced }
            if pathOffline { return true }
            if let lastFailure, Date().timeIntervalSince(lastFailure) < failureWindow { return true }
            return false
        }
    }

    static func setPathOffline(_ offline: Bool) {
        locked {
            pathOffline = offline
            // Back online: forget the last failure so tools return at once.
            if !offline { lastFailure = nil }
        }
    }

    static func noteNetworkFailure(at date: Date = Date()) {
        locked { lastFailure = date }
    }

    /// Tests only: pin the answer, or pass nil to go back to the real one.
    static func forceForTests(_ value: Bool?) {
        locked {
            forced = value
            if value == nil {
                pathOffline = false
                lastFailure = nil
            }
        }
    }
}

/// How the chat behaves without internet: online tools leave the list,
/// and any call that still fails for lack of internet gets a short answer
/// the model can work around, never a raw error or a retry loop.
enum OfflineTools {
    static let onlineToolNames: Set<String> = ["web_search", "web_fetch"]

    static func marker(tool: String) -> String {
        "[offline: no internet right now, so \(tool) is unavailable. Don't retry it. "
            + "Answer from what you know and from the project's files, and tell the user the web wasn't reachable.]"
    }

    /// URL errors that mean "no internet", not "this site is broken".
    static func isOfflineError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
             .cannotConnectToHost, .dnsLookupFailed, .timedOut,
             .internationalRoamingOff, .dataNotAllowed, .callIsActive:
            return true
        default:
            return false
        }
    }

    static func filter(_ descriptors: [MCPToolDescriptor], offline: Bool) -> [MCPToolDescriptor] {
        guard offline else { return descriptors }
        return descriptors.filter { !onlineToolNames.contains($0.name) }
    }

    static func guidance(offline: Bool) -> String {
        guard offline else { return "" }
        return [
            "",
            "",
            "## Offline",
            "The Mac has no internet right now. Web search and page reading are off until it comes back.",
            "- Answer from what you know and from the project's files and local tools.",
            "- Say so when an answer may be out of date. Don't ask the user to search for you."
        ].joined(separator: "\n")
    }
}
