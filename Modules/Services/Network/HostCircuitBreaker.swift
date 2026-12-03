import Foundation
import os

/// Gives up on a host that has just failed twice in a row, for a short while.
///
/// Why it exists: 2026-12-03 20:05, 番茄聚合's config script walks its seven mirrors one after
/// another (`线路报错，自动切换下一个`). Each request may wait `WebFetcher.sourceRequestTimeout`
/// — 60 s — and with every mirror failing the App sat there for minutes: the log went silent
/// from 20:05:44 to 20:10:46 and the watchdog killed the process. Nearly all of those failures
/// are the same shape — a host that does not resolve, or one that accepts the connection and
/// never answers — so waiting another full minute for the next mirror buys nothing.
///
/// Only transport failures count (DNS, connection, timeout). A 404 or a 500 is a site answering
/// normally, and opening a breaker on it would break sources that probe error pages on purpose.
enum HostCircuitBreaker {
    private struct Failure {
        var count = 0
        var openedUntil: Date?
    }

    private struct State {
        var failures: [String: Failure] = [:]
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// Consecutive transport failures before requests to the host are skipped outright.
    private static let threshold = 2

    /// How long a host stays skipped before one request is let through to probe it.
    private static let coolDown: TimeInterval = 45

    /// The site a request is bound for, or `nil` when there is none to key on.
    ///
    /// Keyed on the registrable domain, not the host: 番茄聚合's mirrors are `v1.gyks.cf` …
    /// `v7.gyks.cf`, and each one failing on its own is exactly the case this has to catch.
    /// A source URL carries Legado's options after `,{`, so only the part before it is parsed.
    static func host(of urlString: String) -> String? {
        let head = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: ",{").first ?? urlString
        guard let host = URL(string: head)?.host?.lowercased() else { return nil }
        // An address literal has no domain to widen to (`101.35.133.34` must stay whole).
        if host.first?.isNumber == true, host.allSatisfy({ $0.isNumber || $0 == "." }) {
            return host
        }
        let labels = host.split(separator: ".")
        guard labels.count > 2 else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        // Two-part suffixes are registries of their own: `x.com.cn` is one site, not `com.cn`.
        let twoPartSuffixes: Set<String> = [
            "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
            "co.uk", "org.uk", "com.tw", "com.hk", "co.jp", "com.au"
        ]
        if twoPartSuffixes.contains(lastTwo), labels.count > 3 {
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    /// Whether this request should fail at once instead of being sent.
    static func isOpen(for host: String) -> Bool {
        state.withLock { state in
            guard let failure = state.failures[host], let openedUntil = failure.openedUntil else {
                return false
            }
            return Date() < openedUntil
        }
    }

    /// Records how one sent request ended. A success clears the host; a transport failure counts
    /// towards the threshold, and past it the host is skipped for `coolDown`.
    static func record(success: Bool, for host: String) {
        state.withLock { state in
            if success {
                state.failures.removeValue(forKey: host)
                return
            }
            var failure = state.failures[host] ?? Failure()
            // The cool-down ran out and this was the probe request: it failed, so the host is
            // skipped again rather than needing two more failures to close.
            if let openedUntil = failure.openedUntil, Date() >= openedUntil {
                failure.count = max(failure.count, threshold) - 1
                failure.openedUntil = nil
            }
            failure.count += 1
            if failure.count >= threshold {
                failure.openedUntil = Date().addingTimeInterval(coolDown)
            }
            state.failures[host] = failure
        }
    }

    /// Drops every host's history — a source edit or a network change makes old failures
    /// meaningless.
    static func reset() {
        state.withLock { $0.failures.removeAll() }
    }
}
