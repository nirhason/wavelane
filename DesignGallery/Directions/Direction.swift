import SwiftUI

/// The directions on show. Each one is a complete answer: panel, HUD, app
/// icon and menu-bar symbol.
enum Direction: Int, CaseIterable, Identifiable {
    case clear = 1, console, lanes, dials

    var id: Int { rawValue }

    var name: String {
        switch self {
        case .clear: "Clear"
        case .console: "Console"
        case .lanes: "Lanes"
        case .dials: "Dials"
        }
    }

    /// One line for the owner, in Hebrew.
    var tagline: String {
        switch self {
        case .clear: "שקט ומוכר: רשימה פשוטה על זכוכית אחת"
        case .console: "שולחן מיקס: פיידרים אנכיים ומדי LED"
        case .lanes: "מסלולים: כל אפליקציה היא פס זכוכית צבעוני שגוררים"
        case .dials: "חוגות: רשת קומפקטית עם אזור פרטים למטה"
        }
    }

    /// What it is like to use, and what it gives up.
    var notes: String {
        switch self {
        case .clear:
            "הכי קרוב למה ש-macOS עצמו עושה. הכול בשורה אחת לכל אפליקציה, מספרים מופיעים רק כשנוגעים במחוון. מוותר על אופי משלו ועל מדי עוצמה בולטים."
        case .console:
            "רואים את כל העוצמות והמדים במבט אחד, כמו במיקסר אמיתי. מוותר על קומפקטיות: החלונית רחבה, ושמות ארוכים מתקצרים."
        case .lanes:
            "הכי \"זכוכית נוזלית\": אין חלונית, רק פסים צפים, והפס עצמו הוא גם המחוון וגם המד. מוותר על צפיפות: פחות אפליקציות נכנסות בלי גלילה."
        case .dials:
            "הכי קטן על המסך: כל האפליקציות ברשת, ולוחצים על אחת כדי לקבל את כל הפרטים שלה למטה. מוותר על שינוי מהיר ומדויק של כמה אפליקציות בבת אחת."
        }
    }
}

struct DirectionPanel: View {
    let direction: Direction
    let mixer: SampleMixer
    let meters: SampleMeters

    var body: some View {
        switch direction {
        case .clear: ClearPanel(mixer: mixer, meters: meters)
        case .console: ConsolePanel(mixer: mixer, meters: meters)
        case .lanes: LanesPanel(mixer: mixer, meters: meters)
        case .dials: DialsPanel(mixer: mixer, meters: meters)
        }
    }
}

struct DirectionHUD: View {
    let direction: Direction
    let mixer: SampleMixer

    var body: some View {
        switch direction {
        case .clear: ClearHUD(mixer: mixer)
        case .console: ConsoleHUD(mixer: mixer)
        case .lanes: LanesHUD(mixer: mixer)
        case .dials: DialsHUD(mixer: mixer)
        }
    }
}

struct DirectionIcon: View {
    let direction: Direction
    var size: CGFloat = 256

    var body: some View {
        switch direction {
        case .clear: ClearIcon(size: size)
        case .console: ConsoleIcon(size: size)
        case .lanes: LanesIcon(size: size)
        case .dials: DialsIcon(size: size)
        }
    }
}

struct DirectionSymbol: View {
    let direction: Direction
    var level = 0.7
    var muted = false

    var body: some View {
        switch direction {
        case .clear: ClearSymbol(level: level, muted: muted)
        case .console: ConsoleSymbol(level: level, muted: muted)
        case .lanes: LanesSymbol(level: level, muted: muted)
        case .dials: DialsSymbol(level: level, muted: muted)
        }
    }
}
