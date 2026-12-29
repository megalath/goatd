import AppKit
import GoatdCore
import SwiftUI

/// Actions the toolbar needs from its window.
@MainActor
struct EditorActions {
    var copy: () -> Void
    var save: () -> Void
    var saveAs: () -> Void
    var addCapture: () -> Void
    var paste: () -> Void
    var customResize: () -> Void
    var zoomToFit: () -> Void
    var zoomToActualSize: () -> Void
}

/// Copy and the tools on the first row, settings for the current tool on the second.
///
/// The second row follows the selected mark when there is one, otherwise the
/// active tool, so there is no separate inspector to open.
struct EditorToolbar: View {
    static let height: CGFloat = 92

    @ObservedObject var session: EditorSession
    let actions: EditorActions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button("Copy", action: actions.copy)
                    .buttonStyle(PrimaryButtonStyle())
                    .fixedSize()
                    .hoverTip("Copy and close", keys: "⌘C", detail: "Reopen it from Screenshots to change your marks")
                separator
                ForEach(Array(EditorTool.groups.enumerated()), id: \.offset) { index, group in
                    if index > 0 { separator }
                    HStack(spacing: 2) { ForEach(group) { toolButton($0) } }
                }
                Spacer(minLength: 8)
                output
            }
            .padding(.leading, 82)
            .padding(.trailing, 14)
            .frame(height: 52)

            HStack(spacing: 12) {
                options
                Spacer(minLength: 8)
                canvasActions
            }
            .padding(.leading, 16)
            // The menu at the end has 6 points of its own, so this lines up with Save.
            .padding(.trailing, 8)
            .frame(height: 40)
            .background(GoatTheme.field)
        }
        .frame(height: Self.height)
        .tint(GoatTheme.control)
        .lineLimit(1)
        .background(GoatTheme.card)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var separator: some View {
        Rectangle().fill(GoatTheme.hairline).frame(width: 1, height: 20)
    }

    private func toolButton(_ tool: EditorTool) -> some View {
        Button { session.tool = tool } label: {
            Image(systemName: tool.symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 30)
                .foregroundStyle(session.tool == tool ? GoatTheme.paper : GoatTheme.ink)
                .background(session.tool == tool ? GoatTheme.ink : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverTip(tool.title, keys: String(tool.key).uppercased(), detail: tool.explanation)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(session.tool == tool ? .isSelected : [])
    }

    private var output: some View {
        HStack(spacing: 6) {
            icon("arrow.uturn.backward", "Undo", "⌘Z", enabled: session.canUndo) { session.undo() }
            icon("arrow.uturn.forward", "Redo", "⇧⌘Z", enabled: session.canRedo) { session.redo() }
            separator
            DragHandleView(session: session)
                .frame(width: 30, height: 30)
                .hoverTip("Drag out", detail: "Drag this icon into another app")
            Button("Save", action: actions.save)
                .buttonStyle(SecondaryButtonStyle())
                .hoverTip("Save to your screenshots folder", keys: "⌘S")
        }
        .fixedSize()
    }

    private func icon(_ symbol: String, _ title: String, _ keys: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.3)
        .disabled(!enabled)
        .hoverTip(title, keys: keys)
        .accessibilityLabel("\(title) (\(keys))")
    }

    // MARK: - Settings of the current tool

    private var kind: Annotation.Kind? {
        session.selected.first?.kind ?? session.tool.kind
    }

    private var mark: Annotation? { session.selected.first }

    @ViewBuilder
    private var options: some View {
        if let region = session.region {
            Text("\(Int((region.width / session.scale).rounded())) × \(Int((region.height / session.scale).rounded())) pt").monospacedDigit()
            Button("Crop") { session.applyCrop() }.hoverTip("Crop to the area", keys: "↩")
            Button("Copy area", action: actions.copy)
            Button("Copy text") { session.copyRecognizedText() }
            Text("B blurs, K blocks, E erases").foregroundStyle(.secondary)
        } else if let kind {
            if kind != .image, !(kind == .redact && redaction != .cover) { colors(kind) }
            settings(kind)
        } else {
            Text(hint).foregroundStyle(.secondary)
        }
    }

    private var hint: String {
        switch session.tool {
        case .crop: "Drag the area to keep, then press Return"
        case .picker: "Click a pixel to copy its color"
        default: "Click a mark to change it, or drag to select an area"
        }
    }

    private var redaction: Annotation.Redaction { mark?.redaction ?? session.style.redaction(for: session.tool) }

    @ViewBuilder
    private func settings(_ kind: Annotation.Kind) -> some View {
        switch kind {
        case .rectangle, .oval:
            widthSlider
            choice("Fill", Annotation.Fill.allCases, selected: mark?.fill ?? session.style.fill,
                   title: { ["none": "Outline", "tint": "Tint", "solid": "Solid"][$0.rawValue] ?? "" }) { value in
                session.setStyle("fill", { $0.fill = value }, mark: { $0.fill = value })
            }
        case .text:
            slider("Size", value: (mark?.fontSize).map { $0 / session.scale } ?? session.style.fontSize, in: 10...96) { value in
                session.setFontSize { _ in value }
            }
        case .counter:
            widthSlider
            Stepper("Number \(mark?.number ?? session.document.nextCounter)", value: Binding(
                get: { mark?.number ?? 1 },
                set: { value in
                    guard let id = mark?.id else { return }
                    session.edit("number") { document in
                        if let index = document.annotations.firstIndex(where: { $0.id == id }) { document.annotations[index].number = value }
                    }
                }
            ), in: 0...999).disabled(mark == nil)
        case .redact:
            if redaction == .blur || redaction == .pixelate {
                choice("Blur style", [Annotation.Redaction.blur, .pixelate], selected: redaction,
                       title: { $0 == .blur ? "Smooth" : "Pixels" }) { value in
                    session.setStyle("redaction", { $0.blurStyle = value }, mark: {
                        // A block or erased area selected along with it stays what it is.
                        if $0.redaction == .blur || $0.redaction == .pixelate { $0.redaction = value }
                    })
                }
                slider("Strength", value: (mark?.strength).map { $0 / session.scale } ?? session.style.strength, in: 6...40) { value in
                    session.setStyle("strength", { $0.strength = value }, mark: { $0.strength = value * session.scale })
                }
            } else if redaction == .erase, mark == nil {
                // An eraser could also mean deleting marks.
                Text("Drag over part of the picture to remove it").foregroundStyle(.secondary)
            }
        case .magnifier:
            slider("Zoom", value: mark?.zoom ?? session.style.zoom, in: 1.5...6) { value in
                session.setStyle("zoom", { $0.zoom = value }, mark: { $0.zoom = value })
            }
            Text("Drag the circle away from the detail").foregroundStyle(.secondary)
        case .ruler:
            Text("Click: width. ⌥-click: height").foregroundStyle(.secondary)
        case .arrow, .line, .pen, .highlighter:
            widthSlider
        case .spotlight, .image:
            EmptyView()
        }
    }

    private var widthSlider: some View {
        let width = EditorStyle.width(for: kind)
        return slider("Width", value: (mark?.width).map { $0 / session.scale } ?? session.style[keyPath: width], in: 1...24) { value in
            session.setStyle("width", { $0[keyPath: width] = value }, mark: { $0.width = value * session.scale })
        }
    }

    private func slider(_ title: String, value: CGFloat, in range: ClosedRange<CGFloat>, set: @escaping (CGFloat) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary).fixedSize()
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: set), in: range)
                .controlSize(.small)
                .frame(width: 96)
                .accessibilityLabel(title)
        }
    }

    private func choice<Value: Hashable>(
        _ label: String, _ values: [Value], selected: Value, title: @escaping (Value) -> String, set: @escaping (Value) -> Void
    ) -> some View {
        Picker(label, selection: Binding(get: { selected }, set: set)) {
            ForEach(values, id: \.self) { Text(title($0)).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel(label)
    }

    private func colors(_ kind: Annotation.Kind) -> some View {
        let isHighlighter = kind == .highlighter
        let current = mark?.color ?? (isHighlighter ? session.style.highlighterColor : session.style.color)
        let set: (String) -> Void = { hex in
            session.setStyle("color", { if isHighlighter { $0.highlighterColor = hex } else { $0.color = hex } }, mark: { $0.color = hex })
        }
        return HStack(spacing: 5) {
            ForEach(EditorStyle.colors, id: \.self) { hex in
                Button { set(hex) } label: {
                    Circle()
                        .fill(Color(cgColor: HexColor.cgColor(hex)))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.5))
                        .frame(width: 16, height: 16)
                        .padding(2)
                        .overlay(Circle().strokeBorder(current == hex ? GoatTheme.ink : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .hoverTip(EditorStyle.colorNames[hex])
                .accessibilityLabel(EditorStyle.colorNames[hex] ?? hex)
            }
            ColorPicker("Custom color", selection: Binding(
                get: { Color(cgColor: HexColor.cgColor(current)) },
                set: { set(Self.hex($0)) }
            ), supportsOpacity: false)
            .labelsHidden()
            .controlSize(.small)
            .hoverTip("Custom color")
        }
    }

    private static func hex(_ color: Color) -> String {
        let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .black
        return String(
            format: "#%02X%02X%02X",
            Int((rgb.redComponent * 255).rounded()), Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded())
        )
    }

    // MARK: - Whole image

    private var canvasActions: some View {
        HStack(spacing: 10) {
            if session.isBusy { ProgressView().controlSize(.small) }
            Button { session.copyRecognizedText() } label: { Label("Copy text", systemImage: "text.viewfinder") }
                // Borderless menus draw their titles this heavy and ignore the font.
                .fontWeight(.semibold)
                .hoverTip("Copy text", detail: "Includes QR codes")
            imageMenu
            Menu("\(Int((session.zoom * 100).rounded()))%") {
                Button("Fit (⌘9)", action: actions.zoomToFit)
                Button("Actual size (⌘0)", action: actions.zoomToActualSize)
            }
            .frame(width: 58, alignment: .trailing)
        }
        .font(.system(size: 13))
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .tint(GoatTheme.ink)
        .foregroundStyle(GoatTheme.ink)
        .fixedSize()
    }

    private var imageMenu: some View {
        Menu {
            Button("Add capture beside…", action: actions.addCapture)
            Button("Paste image (⌘V)", action: actions.paste)
            Divider()
            Button("Rotate right (⌘R)") { session.rotate() }
            Button("Resize to half") { session.resize(by: 0.5) }
            Button("Resize…", action: actions.customResize)
            if session.isCropped { Button("Undo all cropping") { session.resetCrop() } }
            Divider()
            Button("Save As… (⇧⌘S)", action: actions.saveAs)
        } label: { Label("Image", systemImage: "photo") }
    }
}

/// A button that is dragged instead of clicked, giving the target app a file.
struct DragHandleView: NSViewRepresentable {
    let session: EditorSession
    func makeNSView(context: Context) -> DragHandle { DragHandle(session: session) }
    func updateNSView(_ view: DragHandle, context: Context) {}
}

@MainActor
final class DragHandle: NSImageView, NSDraggingSource {
    private let session: EditorSession

    init(session: EditorSession) {
        self.session = session
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "square.and.arrow.up.on.square", accessibilityDescription: "Drag image")
        contentTintColor = .labelColor
        unregisterDraggedTypes()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard let url = session.dragFile() else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let preview = NSImage(contentsOf: url) ?? NSImage()
        let factor = min(1, 160 / max(1, max(preview.size.width, preview.size.height)))
        let size = CGSize(width: preview.size.width * factor, height: preview.size.height * factor)
        item.setDraggingFrame(CGRect(x: 0, y: -size.height / 2, width: size.width, height: size.height), contents: preview)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}
