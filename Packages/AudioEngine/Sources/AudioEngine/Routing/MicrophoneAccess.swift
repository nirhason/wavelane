import AVFoundation

/// The system's permission to use inputs, which everything that belongs to
/// a virtual device needs. Unlike the one for other apps' sound it can be
/// looked up without trying it.
public struct MicrophoneAccess: Sendable {
    var status: @Sendable () -> CapturePermission
    /// Shows the system's question, the first time, and returns the answer.
    var request: @Sendable () async -> Bool

    public init(status: @escaping @Sendable () -> CapturePermission, request: @escaping @Sendable () async -> Bool) {
        self.status = status
        self.request = request
    }

    public static let system = MicrophoneAccess(
        status: {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: .granted
            case .notDetermined: .notRequested
            default: .denied
            }
        },
        request: { await AVCaptureDevice.requestAccess(for: .audio) }
    )

    /// For tests and samples.
    public static let always = MicrophoneAccess(status: { .granted }, request: { true })
}
