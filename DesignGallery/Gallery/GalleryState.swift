import AppKit
import Observation
import SwiftUI

enum AppearanceChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "אוטומטי"
        case .light: "בהיר"
        case .dark: "כהה"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// What lies behind the panel. "Desktop" leaves the window see-through, so
/// the glass is judged over the real desktop.
enum Backdrop: String, CaseIterable, Identifiable {
    case desktop, light, dark, vivid
    var id: String { rawValue }

    var label: String {
        switch self {
        case .desktop: "שולחן העבודה שלי"
        case .light: "רקע בהיר"
        case .dark: "רקע כהה"
        case .vivid: "רקע צבעוני"
        }
    }
}

/// The gallery's own switches. Nothing here is part of the product.
@MainActor @Observable
final class GalleryState {
    var direction: Direction = .clear
    var appearance: AppearanceChoice = .system
    var backdrop: Backdrop = .desktop
    var reduceMotion = false
    var reduceTransparency = false
    /// Shows the direction's symbol in the real menu bar, with its panel under it.
    var showInMenuBar = false

    /// `wavelane-gallery://set?direction=2&appearance=dark…`: lets the gallery
    /// be switched from outside, for taking screenshots. Only reached when the
    /// gallery was started with `--automation`. The menu-bar preview is left
    /// out on purpose: only a click in the gallery turns that on.
    func apply(_ url: URL, mixer: SampleMixer) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for item in items {
            guard let value = item.value else { continue }
            let on = value == "1" || value == "true"
            switch item.name {
            case "direction": direction = Int(value).flatMap(Direction.init(rawValue:)) ?? direction
            case "appearance": appearance = AppearanceChoice(rawValue: value) ?? appearance
            case "backdrop": backdrop = Backdrop(rawValue: value) ?? backdrop
            case "motion": reduceMotion = on
            case "transparency": reduceTransparency = on
            case "trouble": mixer.showTrouble = on
            case "waiting": mixer.showWaiting = on
            case "hidden": mixer.showHidden = on
            case "select": mixer.selectedAppID = mixer.apps.first { $0.name == value }?.id ?? mixer.selectedAppID
            default: break
            }
        }
    }
}
