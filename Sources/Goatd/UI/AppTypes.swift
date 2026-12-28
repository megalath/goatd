import GoatdCore
import SwiftUI

/// Top-level sections shown in the main window sidebar.
enum AppSection: String, CaseIterable, Identifiable {
    case capture
    case recorder
    case library
    case hotkeys
    case mouseKeyboard
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recorder: "Recorder"
        case .library: "Library"
        case .capture: "Screenshots"
        case .hotkeys: "Hotkeys"
        case .mouseKeyboard: "Mouse & keyboard"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .recorder: "record.circle"
        case .library: "square.stack.3d.up"
        case .capture: "viewfinder"
        case .hotkeys: "keyboard"
        case .mouseKeyboard: "display.2"
        case .settings: "gearshape"
        }
    }
}

enum ToastStyle {
    case info
    case success
    case error
}

enum CaptureFolderKind {
    case screenshots
    case recordings
}

extension HotKeyAction {
    /// Icon used wherever the action is listed: Hotkeys, the menu bar and the
    /// Screenshots page.
    var symbol: String {
        switch self {
        case .shootArea: "rectangle.dashed"
        case .shootText: "text.viewfinder"
        case .shootFullScreen: "display"
        case .shootWindow: "macwindow"
        case .shootScrolling: "arrow.up.and.down.text.horizontal"
        case .repeatArea: "arrow.clockwise"
        case .reopenLast: "clock.arrow.circlepath"
        case .openClipboard: "doc.on.clipboard"
        case .toggleRecording: "record.circle"
        case .toggleKeepAwake: "bolt"
        case .switchMac: "display.2"
        }
    }
}
