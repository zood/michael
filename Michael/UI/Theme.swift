import CoreText
import SwiftUI

/// Theme holds the app's fonts. Headings use Montserrat; body text uses the
/// system font.
enum Theme {
    /// A Choice is the appearance picked in Settings.
    enum Choice: Int {
        case system = 0
        case light = 1
        case dark = 2

        /// InterfaceStyle returns the style to force on the app's windows,
        /// or unspecified to follow the system.
        var interfaceStyle: UIUserInterfaceStyle {
            switch self {
            case .system:
                return .unspecified
            case .light:
                return .light
            case .dark:
                return .dark
            }
        }
    }

    /// RegisterFonts makes the bundled Montserrat fonts available. Call it
    /// once at launch.
    static func registerFonts() {
        for name in ["montserrat_bold", "montserrat_extra_bold"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else {
                continue
            }
            // Registering a font twice fails harmlessly.
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Montserrat Bold, 30 points (Headline4).
    static let headline4 = Font.custom("Montserrat-Bold", size: 30, relativeTo: .largeTitle)
    /// Montserrat ExtraBold, 18 points (Headline5), for screen titles.
    static let headline5 = Font.custom("Montserrat-ExtraBold", size: 18, relativeTo: .title2)
    /// Montserrat ExtraBold, 14 points (Headline6), for section titles and
    /// names.
    static let headline6 = Font.custom("Montserrat-ExtraBold", size: 14, relativeTo: .headline)
    /// Montserrat Bold, 14 points, for buttons.
    static let button = Font.custom("Montserrat-Bold", size: 14, relativeTo: .body)

    /// ContentWidth is the widest the forms, the onboarding pages and the
    /// map's cards grow. It is about the width of the largest iPhone, so they
    /// don't stretch across a wider display.
    static let contentWidth: CGFloat = 440
}

/// A ZoodButtonStyle draws a filled button in Zood blue with white capital
/// letters.
struct ZoodButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        var background = Color.zoodBlue
        var foreground = Color.white
        if !isEnabled {
            background = Color.divider
            foreground = Color.textTertiary
        }
        var opacity = 1.0
        if configuration.isPressed {
            opacity = 0.7
        }
        return configuration.label
            .font(Theme.button)
            .textCase(.uppercase)
            .foregroundStyle(foreground)
            .padding(.horizontal, 20)
            .frame(minWidth: 112, minHeight: 36)
            .background(background, in: RoundedRectangle(cornerRadius: 4))
            .opacity(opacity)
    }
}

/// A ZoodTextButtonStyle draws a text button in Zood blue capital letters
/// with no background.
struct ZoodTextButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        var color = Color.zoodBlue
        if !isEnabled {
            color = Color.outline
        }
        var opacity = 1.0
        if configuration.isPressed {
            opacity = 0.6
        }
        return configuration.label
            .font(Theme.button)
            .textCase(.uppercase)
            .foregroundStyle(color)
            .frame(minHeight: 44)
            .padding(.horizontal, 8)
            .opacity(opacity)
    }
}
