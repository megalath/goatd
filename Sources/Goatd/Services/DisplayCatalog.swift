import CoreGraphics
import Foundation
import GoatdCore
import AppKit

/// Describes the physical displays currently attached, bridging NSScreen's
/// Cocoa coordinates with the CGDirectDisplayID that ScreenCaptureKit and
/// ScreenCapture use. Order follows NSScreen (main display first).
@MainActor
enum DisplayCatalog {
    static func current() -> [DisplayOption] {
        let mainID = CGMainDisplayID()
        let displays: [DisplayOption] = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let id = number.uint32Value
            // CGDisplayPixelsWide reports points on a Retina display, which halved
            // the resolution of recordings. The backing scale gives real pixels.
            let pixelSize = CGSize(
                width: screen.frame.width * screen.backingScaleFactor,
                height: screen.frame.height * screen.backingScaleFactor
            )
            return DisplayOption(
                id: id,
                name: screen.localizedName,
                pixelSize: pixelSize,
                pointSize: screen.frame.size,
                isMain: id == mainID
            )
        }
        return displays.sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            return lhs.name < rhs.name
        }
    }

    static func mainDisplay() -> DisplayOption? {
        current().first
    }
}
