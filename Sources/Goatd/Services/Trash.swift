import Foundation

/// Deletes by moving to the macOS Trash. Nothing in Goatd removes a capture for good.
enum Trash {
    struct Item {
        let original: URL
        /// Where it is now. macOS renames a file when the Trash already has that name.
        let trashed: URL?
    }

    static func move(_ url: URL) throws -> Item {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return Item(original: url, trashed: trashed as URL?)
    }

    /// Returns how many could not be put back. Never replaces a file that has
    /// taken the old name since.
    static func putBack(_ items: [Item]) -> Int {
        items.filter { item in
            guard let trashed = item.trashed else { return true }
            do {
                try FileManager.default.moveItem(at: trashed, to: item.original)
                return false
            } catch {
                NSLog("Goatd: could not put back \(item.original.path): \(error.localizedDescription)")
                return true
            }
        }.count
    }
}
