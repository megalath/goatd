import AppKit
import GoatdCore
import SwiftUI

extension GridSelection {
    /// A click with the modifier keys of the event that caused it.
    mutating func click(_ id: ID, in visible: [ID]) -> Bool {
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        return click(id, in: visible, shift: flags.contains(.shift), command: flags.contains(.command))
    }

    /// A click on the round checkmark, which never opens the item.
    mutating func mark(_ id: ID, in visible: [ID]) {
        let shift = (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.shift)
        _ = click(id, in: visible, shift: shift, command: true)
    }
}

/// Takes the place of a grid's own controls while items are selected, so there
/// is no search field left for ⌘A and ⌘⌫ to mean something else in.
struct SelectionBar: View {
    let count: Int
    let total: Int
    let onSelectAll: () -> Void
    let onDelete: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("\(count) selected")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
            Spacer(minLength: 12)
            if count < total {
                Button("Select all", action: onSelectAll)
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut("a", modifiers: .command)
            }
            Button("Cancel", action: onCancel)
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("Delete", action: onDelete)
                .buttonStyle(PrimaryButtonStyle())
                .background(DeleteKey(action: onDelete))
        }
    }
}

/// ⌘⌫. A SwiftUI `keyboardShortcut(.delete)` on a button in a window never fires.
private struct DeleteKey: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.action = action }

    final class KeyView: NSView {
        var action: () -> Void = {}

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard event.keyCode == 51, flags == .command else { return super.performKeyEquivalent(with: event) }
            action()
            return true
        }
    }
}

/// The round checkmark in the corner of a thumbnail. Readable on any picture.
struct SelectionMark: View {
    let name: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isSelected {
                    Circle().fill(GoatTheme.paper)
                    Circle().inset(by: 1.5).fill(GoatTheme.ink)
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(GoatTheme.paper)
                } else {
                    // An empty ring: the dark line shows on light pictures, the white one on dark.
                    Circle().strokeBorder(.black.opacity(0.45), lineWidth: 1)
                    Circle().inset(by: 1).strokeBorder(.white.opacity(0.95), lineWidth: 1.5)
                }
            }
            .frame(width: 20, height: 20)
            // A larger target than the circle, so a near miss does not open the item.
            .padding(9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverTip(isSelected ? "Deselect" : "Select", scrollsUnderHeader: true)
        .accessibilityLabel("\(isSelected ? "Deselect" : "Select") \(name)")
    }
}
