/// The selected items of a grid, with the clicks Mac users expect.
///
/// Items can disappear while they are selected: a filter changes or a file is
/// deleted elsewhere. Every read therefore names the visible items, so an action
/// never reaches something the user cannot see.
public struct GridSelection<ID: Hashable>: Equatable {
    private var ids: Set<ID> = []
    /// Where a Shift-click range starts.
    private var anchor: ID?

    public init() {}

    /// In the order they are shown.
    public func selected(in visible: [ID]) -> [ID] { visible.filter(ids.contains) }

    /// Handles a click on an item. Returns true when the click should open it:
    /// a plain click opens until something is selected, and then it selects.
    public mutating func click(_ id: ID, in visible: [ID], shift: Bool = false, command: Bool = false) -> Bool {
        keep(only: visible)
        guard shift || command || !ids.isEmpty else { return true }
        if shift { extend(to: id, in: visible) } else { toggle(id) }
        return false
    }

    public mutating func toggle(_ id: ID) {
        if ids.remove(id) == nil { ids.insert(id) }
        anchor = id
    }

    private mutating func extend(to id: ID, in visible: [ID]) {
        guard let anchor, let start = visible.firstIndex(of: anchor), let end = visible.firstIndex(of: id) else {
            ids.insert(id)
            self.anchor = id
            return
        }
        ids.formUnion(visible[min(start, end)...max(start, end)])
    }

    public mutating func selectAll(_ visible: [ID]) { ids = Set(visible) }

    public mutating func clear() { self = Self() }

    public mutating func keep(only visible: [ID]) {
        ids.formIntersection(visible)
        if ids.isEmpty { anchor = nil }
    }

    /// What a right-click on `id` acts on: the whole selection when the item is
    /// part of it, otherwise only that item.
    public func targets(for id: ID, in visible: [ID]) -> [ID] {
        ids.contains(id) ? selected(in: visible) : [id]
    }
}
