/// Decides who silences an app's own sound when several sessions take it.
///
/// Every session hears an app by a tap of its own, and two taps on one app
/// both hear it (spike 7). What must happen exactly once is the silencing:
/// by whoever plays the app again in the place where it would be heard.
enum AudibilityArbiter {
    enum Muter: Equatable, Sendable {
        /// The app's strip in the mixer, which plays it at its own volume.
        case strip
        /// The session that feeds it into this virtual device.
        case feed(DeviceUID)
    }

    /// - place: where the app is to be heard: the output it was sent to, or
    ///   the one it plays to by itself.
    /// - wantsStrip: whether the mixer has anything to do to it.
    /// - feeds: the virtual devices it is a source of.
    static func muter(place: DeviceInfo?, wantsStrip: Bool, feeds: Set<DeviceUID>) -> Muter? {
        // It plays to the very device it feeds. The device is to get it
        // once, and by way of the connections the user drew: the feed takes
        // it over, and a strip there would only bring it in again.
        if let place, place.isOurs, feeds.contains(place.uid) { return .feed(place.uid) }
        return wantsStrip ? .strip : nil
    }
}
