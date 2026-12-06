import SwiftUI

/// The one palette and the few shapes every screen draws with.
///
/// Paper by day, black by night: every colour has a light and a dark value and follows the
/// system appearance, or the one pinned in Settings. The viewer is black in both, so its own
/// colours (`viewerViolet`, `viewerScrim`) are fixed. Every colour used for words passes AA on
/// its background in both appearances; `violet`, `faint` and `greyBar` are for shapes.
enum Theme {
    // MARK: Colour

    /// Fills, bars and the heart: the accent as a shape. Too light for words on paper (3.6:1),
    /// so violet text and the primary button use `violetInk`. At night it lifts to #B57CF5,
    /// 7.2:1 on black, so the same violet carries words there too.
    static let violet = dynamic(light: rgb(164, 78, 237), dark: rgb(181, 124, 245))
    /// Violet words: 5.6:1 on paper, and the lifted night violet on black.
    static let violetInk = dynamic(light: rgb(126, 47, 204), dark: rgb(181, 124, 245))
    /// The primary button's fill, which carries white words in both appearances (6.6:1). Not
    /// `violetInk`: at night that is too light to put white on.
    static let primaryFill = Color(red: 126 / 255, green: 47 / 255, blue: 204 / 255)
    /// The looked-at fill in the ribbon and the tracks.
    static let paleViolet = dynamic(light: rgb(217, 196, 245), dark: rgb(74, 52, 110))
    /// Screen background: true black at night, which an OLED phone does not light at all.
    static let paper = dynamic(light: rgb(238, 235, 243), dark: rgb(0, 0, 0))
    /// Cards: white by day, #16111E at night, a violet black a step up from the paper.
    static let panel = dynamic(light: rgb(255, 255, 255), dark: rgb(22, 17, 30))
    /// Primary text.
    static let ink = dynamic(light: rgb(42, 30, 58), dark: rgb(240, 236, 246))
    /// Secondary text: 5.15:1 on paper, so an 11 to 13 pt sentence still passes AA; at night
    /// 7.6:1 on black and 6.9:1 on a panel.
    static let muted = dynamic(light: rgb(104, 94, 120), dark: rgb(168, 158, 184))
    /// A grey violet for what is decoration or only half a word: the hearts Immich holds on a
    /// month nobody has culled yet, a download that waits. Never a sentence.
    static let quiet = dynamic(light: rgb(142, 133, 160), dark: rgb(128, 119, 145))
    /// Decoration only (chevrons, dots, hairlines): 1.8:1 on paper, too faint to read.
    static let faint = dynamic(light: rgb(183, 176, 194), dark: rgb(76, 68, 90))
    /// On-device fill and the hollow outline of a month that is not on this phone.
    static let greyBar = dynamic(light: rgb(201, 196, 211), dark: rgb(62, 55, 74))
    /// A favourite already on the server.
    static let gold = Color(red: 224 / 255, green: 165 / 255, blue: 38 / 255)
    /// A heart removed by you, not pushed yet.
    static let removed = Color(red: 217 / 255, green: 134 / 255, blue: 43 / 255)
    static let conflict = dynamic(light: rgb(217, 69, 61), dark: rgb(240, 98, 90))
    static let ok = dynamic(light: rgb(46, 158, 107), dark: rgb(64, 190, 132))
    /// Secondary button fill.
    static let secondaryFill = dynamic(light: rgb(241, 236, 247), dark: rgb(42, 34, 54))
    /// The status strip on Home: a shade off paper so a notice reads as a strip, not a card.
    static let strip = dynamic(light: rgb(246, 244, 249), dark: rgb(17, 13, 23))
    /// The queue strip for changes that wait: a tint a shade darker than paper, never a
    /// warning colour, because nothing is lost. At night a shade lighter, for the same reason.
    static let queueStrip = dynamic(light: rgb(230, 225, 238), dark: rgb(34, 27, 45))
    /// The violet the viewer draws on black. `violet` is tuned for paper and sinks on a dark
    /// photo, so the viewer's hearts, tally and trail use this lifted one.
    static let viewerViolet = Color(red: 196 / 255, green: 154 / 255, blue: 247 / 255)
    /// The viewer's end card, laid over the last photo at 0.9 opacity.
    static let viewerScrim = Color(red: 10 / 255, green: 6 / 255, blue: 16 / 255)

    /// A colour that resolves against the trait collection it is drawn in, so SwiftUI swaps it
    /// when the appearance changes, including one pinned with `preferredColorScheme`.
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    private static func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> UIColor {
        UIColor(red: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
    }

    // MARK: Type

    /// Serif is reserved for month names and the one big number a screen may have.
    static func monthTitle(_ size: CGFloat = 30) -> Font {
        .system(size: size, design: .serif)
    }

    /// Only the viewer's "121 / 340" counter. Monospaced nowhere else.
    static let hudCounter: Font = .system(.caption, design: .monospaced).weight(.semibold)

    // MARK: Shape

    static let panelRadius: CGFloat = 16
    static let buttonRadius: CGFloat = 12
    /// A button's height: a thumb's target, whatever the label.
    static let buttonHeight: CGFloat = 48
}

/// The one violet verb a screen offers. Disabled, it fades rather than changing shape, so the
/// panel does not jump between states. 15 pt on a 48 pt target, white on the deeper violet.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(15, weight: .semibold)
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: Theme.buttonHeight)
            .padding(.horizontal, 14)
            .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: Theme.buttonRadius))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
    }
}

/// The quiet companion to the primary verb: "Grid", "Stop", "Test connection".
struct SecondaryButtonStyle: ButtonStyle {
    /// Full width, for when it stacks under the primary verb at accessibility text sizes.
    var fills = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(15, weight: .semibold)
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: Theme.buttonHeight)
            .padding(.horizontal, 18)
            .background(Theme.secondaryFill, in: RoundedRectangle(cornerRadius: Theme.buttonRadius))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

/// A third-rank action written as a line of text, with an optional reason why it waits, such
/// as "after the push".
struct TertiaryLink: View {
    var title: String
    var note: String?
    var enabled = true
    var action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Button(action: action) {
                Text(title)
                    .scaledFont(13)
                    .foregroundStyle(Theme.muted)
                    .opacity(enabled ? 1 : 0.55)
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            Spacer(minLength: 8)
            if let note {
                Text(note)
                    .scaledFont(12)
                    .foregroundStyle(Theme.muted)
            }
        }
    }
}

extension View {
    /// A card (white by day, a violet black at night) with the panel radius and a hairline shadow.
    func panel() -> some View {
        padding(16)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.panelRadius))
            .shadow(color: Theme.ink.opacity(0.04), radius: 0, y: 1)
    }
}

/// One heart shape, whose colour and shape come from `FavouriteLook` so a heart means the same
/// thing on a thumbnail, in the viewer and on a badge.
struct HeartGlyph: View {
    var look: FavouriteLook
    var size: CGFloat = 14

    var body: some View {
        Image(systemName: look.symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(look.colour)
            .accessibilityLabel(look.title)
    }
}

extension View {
    /// The design's point size, grown or shrunk with Dynamic Type. The sizes stay the ones the
    /// mockups were drawn at for the default text size, and scale along the curve of the text
    /// style nearest to them, so a 12 pt caption grows like a caption and a serif month like a
    /// title.
    func scaledFont(
        _ size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design))
    }
}

private struct ScaledFont: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let scaled = UIFontMetrics(forTextStyle: style).scaledValue(for: size, compatibleWith: traits)
        return content.font(.system(size: scaled, weight: weight, design: design))
    }

    /// The text style whose default size is closest below this one.
    private var style: UIFont.TextStyle {
        switch size {
        case ..<12: return .caption2
        case ..<13: return .caption1
        case ..<15: return .footnote
        case ..<16: return .subheadline
        case ..<17: return .callout
        case ..<20: return .body
        case ..<22: return .title3
        case ..<28: return .title2
        default: return .title1
        }
    }
}
