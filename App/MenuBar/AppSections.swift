import AudioEngine

/// The app rows, split the way the panel lists them. The engine's order
/// (by name) is kept within each part.
struct AppSections: Equatable {
    var pinned: [AppState] = []
    var regular: [AppState] = []
    /// Shown only when asked for. Hiding wins over pinning.
    var hidden: [AppState] = []

    init(_ apps: [AppState]) {
        for app in apps {
            if app.hidden {
                hidden.append(app)
            } else if app.pinned {
                pinned.append(app)
            } else {
                regular.append(app)
            }
        }
    }

    var isEmpty: Bool { pinned.isEmpty && regular.isEmpty && hidden.isEmpty }
}

/// Why a row has words where its slider would be.
enum AppRowNote: Equatable {
    case conferencing, proAudio, user
    /// The app plays to an output this version cannot work on.
    case unsupportedOutput

    init?(_ app: AppState) {
        switch app.exclusion {
        case .conferencing?: self = .conferencing
        case .proAudio?: self = .proAudio
        case .user?: self = .user
        case nil:
            guard !app.isControllable else { return nil }
            self = .unsupportedOutput
        }
    }

    var text: String {
        switch self {
        case .conferencing: "Left alone · calls"
        case .proAudio: "Left alone · pro audio"
        case .user: "Left alone"
        case .unsupportedOutput: "Not on this output yet"
        }
    }

    var symbol: String {
        switch self {
        case .conferencing: "phone.fill"
        case .proAudio: "pianokeys"
        case .user: "hand.raised.fill"
        case .unsupportedOutput: "headphones"
        }
    }

    var help: String {
        switch self {
        case .conferencing:
            "Wavelane does not touch the sound of calling apps, so a call can never be disturbed. Right-click to control it anyway."
        case .proAudio:
            "Wavelane does not touch the sound of music-making apps. Right-click to control it anyway."
        case .user:
            "You asked Wavelane to leave this app alone. Right-click to control it again."
        case .unsupportedOutput:
            "Per-app volume does not work yet on outputs that also have a microphone, such as headsets."
        }
    }
}
