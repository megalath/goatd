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
    static let ink = Color(light: 0x202126, dark: 0xF5F5F7)
    /// Text and icons on top of `ink`.
    static let paper = Color(light: 0xFFFFFF, dark: 0x161618)
    /// Sliders. Their knob is white in both appearances.
    static let control = Color(light: 0x2C2C2F, dark: 0x85858C)
    /// The track of a switch that is off.
    static let switchOff = Color(light: 0x787A81, dark: 0x7C7E88)

    /// Only the X that says keep awake is off.
    static let off = Color(light: 0xD0342C, dark: 0xFF5A4F)

    static let background = Color(light: 0xF6F7F9, dark: 0x141518)
    static let sidebar = Color(light: 0xECEEF2, dark: 0x1A1B20)
    static let card = Color(light: 0xFFFFFF, dark: 0x202126)
    static let cardRaised = Color(light: 0xFFFFFF, dark: 0x292B31)
    static let field = Color(light: 0xEFF0F4, dark: 0x2E3037)
    static let hairline = Color(light: 0xDADCE2, dark: 0x3B3D46)
    static let mutedText = Color(light: 0x535762, dark: 0xB9BDC8)
    static let hover = ink.opacity(0.06)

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
            .background(GoatTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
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
                .font(.system(size: 27, weight: .bold))
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.system(size: 13))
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
                .font(.system(size: 16, weight: .semibold))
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
        .background(GoatTheme.field, in: Capsule())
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
            .background(GoatTheme.ink.opacity(configuration.isPressed ? 0.78 : 1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
            .background(configuration.isPressed ? GoatTheme.hairline : GoatTheme.field,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Use the same inverse pair as primary actions so the knob stays visible in both appearances.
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
                .fill(isOn ? GoatTheme.ink : GoatTheme.switchOff)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(isOn ? GoatTheme.paper : .white)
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
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .medium))
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark.circle.fill")
                        .opacity(isSelected ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(GoatTheme.ink)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(GoatTheme.mutedText)
                    .lineLimit(2, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GoatTheme.field, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(GoatTheme.ink, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
                        .font(.system(size: 12))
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
