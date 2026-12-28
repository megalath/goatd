import AppKit
import GoatdCore
import SwiftUI

/// Shared visual language for Goatd.
///
/// The interface has no hue: icons are plain glyphs, and emphasis comes from ink
/// against paper. The only color on screen is then the user's screenshot and
/// their marks. State is shown by symbol, weight and words, never by color, so do
/// not add an accent color here. `off` is the one deliberate exception.
enum GoatTheme {
    /// Icons, selection and the primary button.
    static let ink = Color(light: 0x1C1C1E, dark: 0xF1F0EC)
    /// Text and icons on top of `ink`.
    static let paper = Color(light: 0xFFFFFF, dark: 0x161618)
    /// Sliders. Their knob is white in both appearances.
    static let control = Color(light: 0x2C2C2F, dark: 0x85858C)
    /// The track of a switch that is off. One that is on is white.
    static let switchOff = Color(light: 0xC4C1BA, dark: 0x3E3E46)

    /// Only the X that says keep awake is off.
    static let off = Color(light: 0xD0342C, dark: 0xFF5A4F)

    static let background = Color(light: 0xF6F5F2, dark: 0x111112)
    static let sidebar = Color(light: 0xEEECE7, dark: 0x17171A)
    static let card = Color(light: 0xFFFFFF, dark: 0x1D1D21)
    static let cardRaised = Color(light: 0xFFFFFF, dark: 0x25252B)
    static let field = Color(light: 0xF3F2EF, dark: 0x28282E)
    static let hairline = Color(light: 0xE2DFD8, dark: 0x323239)
    static let mutedText = Color(light: 0x6B6862, dark: 0x9B9BA3)
    static let sidebarSelection = Color(light: 0xE2DFD8, dark: 0x29292F)

    static let sidebarWidth: CGFloat = 224
}

extension Color {
    /// Builds an appearance-aware color from two hex values without requiring
    /// an asset catalog, which SwiftPM executable bundles do not process.
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

extension Color {
    init(hexString: String, fallback: Color = GoatTheme.ink) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            self = fallback
            return
        }
        self.init(nsColor: NSColor(hex: value))
    }
}

/// Rounded surface used for every panel in the app.
struct GoatCard<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    init(padding: CGFloat = 20, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GoatTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(GoatTheme.hairline, lineWidth: 1)
            )
    }
}

struct PageTitle: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(GoatTheme.mutedText)
        }
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(GoatTheme.mutedText)
            }
        }
    }
}

struct StatusPill: View {
    let text: String
    /// Active states use a filled dot, the rest an outlined one.
    var isActive = true

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: isActive ? "circle.fill" : "circle").font(.system(size: 6, weight: .bold))
            Text(text).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(isActive ? GoatTheme.ink : GoatTheme.mutedText)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .overlay(Capsule().strokeBorder(GoatTheme.hairline, lineWidth: 1))
    }
}

/// A plain glyph in a fixed frame, so rows of icons line up. No tile behind it.
struct GoatIcon: View {
    let symbol: String
    var size: CGFloat = 38
    var isMuted = false

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: size * 0.5, weight: .regular))
            .foregroundStyle(isMuted ? GoatTheme.mutedText : GoatTheme.ink)
            .frame(width: size, height: size)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(GoatTheme.paper)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(GoatTheme.ink.opacity(configuration.isPressed ? 0.78 : 1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // In a narrow row the text beside the button should wrap, not the button.
            .lineLimit(1)
            .fixedSize()
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(GoatTheme.field.opacity(configuration.isPressed ? 0.65 : 1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(GoatTheme.hairline, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Every switch in the app. The track is white when on. The system
/// switch always has a white knob, so tinting it white would hide the knob and the
/// state with it. This one turns the knob dark, and outlines the track in the light
/// appearance, where white would vanish into the card.
struct GoatSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { GoatSwitch(configuration: configuration) }
}

extension ToggleStyle where Self == GoatSwitchStyle {
    static var goat: GoatSwitchStyle { GoatSwitchStyle() }
}

/// A view of its own, because a style cannot read whether its control is enabled.
private struct GoatSwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let isOn = configuration.isOn
        let height: CGFloat = controlSize == .small ? 18 : 24
        // The row beside a switch names it, so the label is only for VoiceOver.
        // `labelsHidden` does not reach a custom style.
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(isOn ? Color(light: 0x1C1C1E, dark: 0xFFFFFF) : GoatTheme.switchOff)
                .overlay(Capsule().fill(isOn ? Color.white : GoatTheme.switchOff).padding(1.5))
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(isOn ? Color(light: 0x1C1C1E, dark: 0x1C1C1E) : Color(light: 0xFFFFFF, dark: 0xA9A9B1))
                        .padding(3)
                }
                .frame(width: height * 1.8, height: height)
                .contentShape(Capsule())
                .animation(.easeOut(duration: 0.15), value: isOn)
        }
        .buttonStyle(.plain)
        .compositingGroup()
        .opacity(isEnabled ? 1 : 0.6)
        // VoiceOver should still meet a switch, not a button.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

/// A compact selectable option tile used by mode pickers.
struct OptionTile: View {
    let title: String
    let subtitle: String
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    GoatIcon(symbol: symbol, size: 34, isMuted: !isSelected)
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(GoatTheme.ink)
                        .opacity(isSelected ? 1 : 0)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(GoatTheme.mutedText)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GoatTheme.field.opacity(isSelected ? 1 : 0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? GoatTheme.ink : GoatTheme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

/// Row with a title, optional detail and a trailing control.
struct SettingRow<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(GoatTheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}

extension NSWindow {
    /// Applies the shared hidden-titlebar chrome and makes the window draggable
    /// by its background, matching the look of Goatd's main window.
    func applyGoatChrome() {
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        styleMask.insert(.fullSizeContentView)
        isMovableByWindowBackground = false
        backgroundColor = .windowBackgroundColor
    }
}
