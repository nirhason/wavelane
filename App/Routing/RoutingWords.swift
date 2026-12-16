import AudioEngine

/// How connections are put into words, and which ones the list offers. Pure.
enum RoutingWords {
    static let channelCounts = [2, 4, 6, 8, 16, 32, 64]

    /// What a source's channels are called.
    static func channelNames(_ count: Int) -> [String] {
        count == 2 ? ["L", "R"] : (0..<max(1, count)).map { String($0 + 1) }
    }

    /// The plain-words version of a source's connections.
    static func destination(_ links: Set<RouteLink>, sourceChannels: Int) -> String {
        guard !links.isEmpty else { return "Not connected" }
        let targets = Set(links.map(\.to)).sorted()
        if sourceChannels > 1, links.count > 1, let first = targets.first,
           links == straight(links.count, startingAt: first) {
            return "Channels \(first + 1)–\(first + links.count)"
        }
        if targets.count == 1 { return "Channel \(targets[0] + 1)" }
        if sourceChannels == 1 { return "Channels " + targets.map { String($0 + 1) }.joined(separator: " & ") }
        return "Custom"
    }

    /// The choices for a source in the list, the one to start with first.
    static func destinations(sourceChannels: Int, deviceChannels: Int) -> [Set<RouteLink>] {
        if sourceChannels < 2 {
            let both: [Set<RouteLink>] = deviceChannels > 1 ? [RoutingSource.firstLinks(channels: 1, into: deviceChannels)] : []
            return both + (0..<deviceChannels).map { [RouteLink(from: 0, to: $0)] }
        }
        guard deviceChannels > 1 else { return [RoutingSource.firstLinks(channels: 2, into: 1)] }
        let pairs = stride(from: 0, to: deviceChannels - 1, by: 2).map { straight(2, startingAt: $0) }
        let all = min(sourceChannels, deviceChannels)
        return (all > 2 ? [straight(all, startingAt: 0)] : []) + pairs
    }

    private static func straight(_ count: Int, startingAt first: Int) -> Set<RouteLink> {
        Set((0..<count).map { RouteLink(from: $0, to: first + $0) })
    }

    /// "New Device", "New Device 2"…
    static func newName(among names: [String]) -> String {
        let base = "New Device"
        guard names.contains(base) else { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !names.contains($0) } ?? base
    }
}
