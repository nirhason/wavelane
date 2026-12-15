import Foundation

/// One app as the user thinks of it: the app and every helper that plays on
/// its behalf.
public struct AppGroup: Sendable, Equatable, Identifiable {
    public var id: String { bundleID }
    public let bundleID: String
    public let name: String
    /// The app's own process when known, for its icon; otherwise a member.
    public let mainPID: Int32
    /// Every member that has audio open, in ascending order.
    public let pids: [Int32]
    /// False for a background service nobody would look for in a mixer.
    public let isApp: Bool
    public let isPlaying: Bool
    public let outputDevices: Set<DeviceUID>

    public init(
        bundleID: String, name: String, mainPID: Int32, pids: [Int32], isApp: Bool,
        isPlaying: Bool, outputDevices: Set<DeviceUID>
    ) {
        self.bundleID = bundleID
        self.name = name
        self.mainPID = mainPID
        self.pids = pids
        self.isApp = isApp
        self.isPlaying = isPlaying
        self.outputDevices = outputDevices
    }
}

/// Turns Core Audio's list of processes into apps.
///
/// Core Audio lists a browser's helpers as processes of their own (spike 5),
/// so a strip built from the app's process alone would miss most of what the
/// app plays. A process belongs to:
///
/// 1. the app that owns it, when the system could say which;
/// 2. itself, when it is an app;
/// 3. otherwise the app whose bundle identifier its own extends
///    ("com.google.Chrome.helper" → "com.google.Chrome"), the longest match;
/// 4. otherwise itself, as a background service.
public enum ProcessGrouper {
    public static func groups(_ processes: [AudioProcess], ownPID: Int32) -> [AppGroup] {
        var seen = Set<Int32>()
        let unique = processes.filter { seen.insert($0.pid).inserted }

        var keys: [Int32: String] = [:]
        var apps = Set<String>()
        for process in unique {
            if let owner = process.owner, !owner.bundleID.isEmpty {
                keys[process.pid] = owner.bundleID
                apps.insert(owner.bundleID)
            } else if process.isApp, !process.bundleID.isEmpty {
                keys[process.pid] = process.bundleID
                apps.insert(process.bundleID)
            }
        }
        for process in unique where keys[process.pid] == nil && !process.bundleID.isEmpty {
            let parent = apps
                .filter { process.bundleID.hasPrefix($0 + ".") }
                .max { ($0.count, $0) < ($1.count, $1) }
            keys[process.pid] = parent ?? process.bundleID
        }

        var members: [String: [AudioProcess]] = [:]
        for process in unique {
            guard let key = keys[process.pid] else { continue }
            members[key, default: []].append(process)
        }

        return members.compactMap { key, list -> AppGroup? in
            let isOurs = list.contains { $0.pid == ownPID || $0.owner?.pid == ownPID }
            guard !isOurs else { return nil }
            let owner = list.lazy.compactMap(\.owner).first { $0.bundleID == key }
            let itself = list.filter { $0.isApp && $0.bundleID == key }.min { $0.pid < $1.pid }
            let pids = list.map(\.pid).sorted()
            return AppGroup(
                bundleID: key,
                name: owner?.name ?? itself?.name ?? list.min { $0.pid < $1.pid }?.name ?? key,
                mainPID: owner?.pid ?? itself?.pid ?? pids[0],
                pids: pids,
                isApp: owner != nil || itself != nil,
                isPlaying: list.contains(where: \.isPlaying),
                outputDevices: list.reduce(into: []) { $0.formUnion($1.outputDevices) }
            )
        }
        .sorted { ($0.name.lowercased(), $0.bundleID) < ($1.name.lowercased(), $1.bundleID) }
    }
}
