import AudioCore

/// Facade over the audio graph. The UI sends commands and observes snapshots;
/// it never calls Core Audio directly.
public actor Engine {
    public init() {}

    /// ABI version of the linked realtime core, for diagnostics.
    public nonisolated var coreABIVersion: UInt32 { sc_core_abi_version() }
}
