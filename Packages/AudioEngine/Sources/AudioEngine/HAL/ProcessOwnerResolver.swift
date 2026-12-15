import AppKit
import Darwin

/// What is known about one process beyond what Core Audio says.
struct ProcessIdentity: Sendable, Equatable {
    var name: String
    /// An app in its own right, as opposed to a helper or a background service.
    var isApp: Bool
    /// The app it plays for; nil for an app, and when nobody could tell.
    var owner: ProcessOwner?
}

/// Works out which app a process plays for.
///
/// A browser's sound comes from helper processes that the system starts on
/// the browser's behalf; they are not its children, and their bundle
/// identifiers need not resemble the browser's. The system does keep track of
/// which app each process is "responsible" to (the same record it uses to
/// decide whose name a privacy prompt shows), so that is asked first. A
/// program started by hand in a terminal has no such record, but is a
/// descendant of the terminal app, so the line of parents is tried next.
struct ProcessOwnerResolver: Sendable {
    struct App: Sendable, Equatable {
        let bundleID: String
        let name: String
    }

    /// How far up the line of parents to look.
    static let ancestorLimit = 16

    /// The app running as this process, if it is one the user would know.
    var app: @Sendable (Int32) -> App?
    /// The process the system holds responsible for this one.
    var responsible: @Sendable (Int32) -> Int32?
    var parent: @Sendable (Int32) -> Int32?
    var processName: @Sendable (Int32) -> String?

    func identity(of pid: Int32, bundleID: String) -> ProcessIdentity {
        // Asked first, before "is it an app?": the helpers that play a
        // browser's sound are small applications of their own to the system
        // (seen 2026-12-16), and would otherwise each become a row.
        let keeper = responsible(pid).flatMap { $0 > 0 && $0 != pid ? $0 : nil }
        if keeper == nil, let itself = app(pid) {
            return ProcessIdentity(name: itself.name, isApp: true, owner: nil)
        }
        let name = processName(pid).flatMap { $0.isEmpty ? nil : $0 } ?? bundleID
        if let keeper, let owner = app(keeper) {
            return ProcessIdentity(
                name: name, isApp: false,
                owner: ProcessOwner(pid: keeper, bundleID: owner.bundleID, name: owner.name)
            )
        }
        var current = pid
        for _ in 0..<Self.ancestorLimit {
            guard let next = parent(current), next > 1, next != current else { break }
            if let owner = app(next) {
                return ProcessIdentity(
                    name: name, isApp: false,
                    owner: ProcessOwner(pid: next, bundleID: owner.bundleID, name: owner.name)
                )
            }
            current = next
        }
        // A helper of something that is not an app is not an app either.
        return ProcessIdentity(name: name, isApp: false, owner: nil)
    }
}

extension ProcessOwnerResolver {
    /// The resolver that asks the real system. Read only.
    static let system = ProcessOwnerResolver(
        app: { pid in
            // Background-only programs are "applications" to the system too;
            // only those with a place in the Dock or the menu bar count here.
            guard pid > 0, let running = NSRunningApplication(processIdentifier: pid),
                  running.activationPolicy != .prohibited,
                  let bundleID = running.bundleIdentifier, !bundleID.isEmpty else { return nil }
            return App(bundleID: bundleID, name: running.localizedName ?? bundleID)
        },
        responsible: { pid in
            guard pid > 0, let function = responsibleFunction else { return nil }
            let answer = function(pid)
            return answer > 0 ? answer : nil
        },
        parent: { pid in
            guard pid > 0 else { return nil }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return Int32(bitPattern: info.pbi_ppid)
        },
        processName: { pid in
            guard pid > 0 else { return nil }
            var buffer = [CChar](repeating: 0, count: 256)
            guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
            return String(cString: buffer)
        }
    )

    /// The system's own record of responsibility. It has no public header,
    /// so it is looked up by name when first needed; if a future system no
    /// longer has it, the line of parents and the bundle identifiers still
    /// group most apps.
    private static let responsibleFunction: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()
}
