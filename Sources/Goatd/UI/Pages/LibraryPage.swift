import AppKit
import GoatdCore
import SwiftUI

/// The library: every recording and screenshot Goatd has saved, with
/// thumbnails, search, type filters and quick actions (open, edit, copy,
/// reveal, delete). Several can be selected and deleted together.
struct LibraryPage: View {
    @EnvironmentObject private var app: AppState
    @ViewState private var selection = GridSelection<URL>()

    private let columns = [
        GridItem(.adaptive(minimum: 250, maximum: 360), spacing: 16, alignment: .top)
    ]

    private var library: LibraryModel { app.library }

    var body: some View {
        let items = library.filteredItems
        let visible = items.map(\.id)
        let selected = selection.selected(in: visible)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                LazyVStack(alignment: .leading, spacing: 12, pinnedViews: [.sectionHeaders]) {
                    Section {
                        content(items, selected: Set(selected))
                    } header: {
                        Group {
                            if selected.isEmpty { toolbar } else { selectionBar(selected, of: items) }
                        }
                        // The same height for both, so the grid stays still when a selection starts.
                        .frame(minHeight: 34)
                        .padding(.vertical, 8)
                        .background(GoatTheme.background)
                    }
                }
            }
            .frame(maxWidth: 1160, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 38)
            .padding(.bottom, 44)
        }
        .background(GoatTheme.background)
        .onAppear { app.refreshLibrary(force: false) }
        .onChange(of: visible) { _, now in selection.keep(only: now) }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            PageTitle(
                title: "Library",
                subtitle: "Every recording and screenshot Goatd has saved."
            )
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Button {
                    app.refreshLibrary(force: true)
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(SecondaryButtonStyle())
                Button {
                    app.reveal(app.prefs.recordingsFolderURL)
                } label: {
                    Label("Recordings folder", systemImage: "folder")
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.top, 4)
        }
    }

    // MARK: - Toolbar

    private func selectionBar(_ selected: [URL], of items: [LibraryItem]) -> some View {
        SelectionBar(
            count: selected.count, total: items.count,
            onSelectAll: { selection.selectAll(items.map(\.id)) },
            onDelete: { delete(selected) },
            onCancel: { selection.clear() }
        )
    }

    private func delete(_ ids: [URL]) {
        let ids = Set(ids)
        app.deleteLibraryItems(library.items.filter { ids.contains($0.id) })
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(LibraryFilter.allCases) { filter in
                    filterChip(filter)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(GoatTheme.mutedText)
                TextField(
                    "Search by filename",
                    text: Binding(
                        get: { app.library.searchText },
                        set: { app.library.searchText = $0 }
                    )
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                if !app.library.searchText.isEmpty {
                    Button {
                        app.library.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(GoatTheme.mutedText)
                    }
                    .buttonStyle(.plain)
                    .hoverTip("Clear search")
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(width: 240)
            .background(GoatTheme.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(GoatTheme.hairline, lineWidth: 1)
            )
        }
    }

    private func filterChip(_ filter: LibraryFilter) -> some View {
        let selected = library.filter == filter
        let count: Int = {
            switch filter {
            case .all: library.items.count
            case .recordings: library.recordingCount
            case .screenshots: library.screenshotCount
            }
        }()
        return Button {
            app.library.filter = filter
        } label: {
            HStack(spacing: 6) {
                Image(systemName: filter.symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(filter.title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        (selected ? GoatTheme.paper : GoatTheme.mutedText).opacity(selected ? 0.22 : 0.12),
                        in: Capsule()
                    )
            }
            .foregroundStyle(selected ? GoatTheme.paper : Color.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                selected ? GoatTheme.ink : GoatTheme.field,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Color.clear : GoatTheme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Content

    @ViewBuilder
    private func content(_ items: [LibraryItem], selected: Set<URL>) -> some View {
        if library.items.isEmpty {
            emptyState(
                symbol: "square.stack.3d.up.slash",
                title: library.isLoading ? "Looking through your captures…" : "No captures yet",
                detail: "Recordings land in \(app.abbreviatedPath(app.prefs.recordingsFolderURL)) and screenshots in \(app.abbreviatedPath(app.prefs.screenshotsFolderURL)). Take one and it will show up here.",
                showRecordButton: true
            )
        } else if items.isEmpty {
            emptyState(
                symbol: "line.3.horizontal.decrease.circle",
                title: "Nothing matches",
                detail: "Try another search or switch back to All.",
                showRecordButton: false
            )
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                ForEach(items) { item in
                    let targets = selected.contains(item.id) ? Array(selected) : [item.id]
                    LibraryCard(
                        item: item,
                        thumbnail: library.thumbnail(for: item.url),
                        isSelected: selected.contains(item.id),
                        isSelecting: !selected.isEmpty,
                        deleteCount: targets.count,
                        onClick: { if selection.click(item.id, in: items.map(\.id)) { open(item) } },
                        onSelect: { selection.mark(item.id, in: items.map(\.id)) },
                        onOpen: { open(item) },
                        onEdit: { app.editImage(at: item.url) },
                        onCopyImage: { app.copyScreenshotFromLibrary(item) },
                        onCopyPath: { app.copyPath(of: item) },
                        onReveal: { app.reveal(item.url) },
                        onDelete: { delete(targets) }
                    )
                }
            }
        }
    }

    private func open(_ item: LibraryItem) {
        if item.isRecording {
            app.openFile(item.url)
        } else {
            app.editImage(at: item.url)
        }
    }

    private func emptyState(symbol: String, title: String, detail: String, showRecordButton: Bool) -> some View {
        VStack(spacing: 12) {
            GoatIcon(symbol: symbol, size: 54)
            Text(title)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
            Text(detail)
                .font(.system(size: 12.5))
                .foregroundStyle(GoatTheme.mutedText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)
            if showRecordButton {
                HStack(spacing: 10) {
                    Button {
                        app.section = .recorder
                    } label: {
                        Label("Open Recorder", systemImage: "record.circle")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    Button {
                        app.section = .capture
                    } label: {
                        Label("Take a screenshot", systemImage: "viewfinder")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
        .padding(.horizontal, 24)
        .background(GoatTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(GoatTheme.hairline, lineWidth: 1)
        )
    }
}

/// One grid cell: fixed 16:9 thumbnail, filename, metadata and a context menu.
private struct LibraryCard: View {
    let item: LibraryItem
    let thumbnail: NSImage?
    let isSelected: Bool
    let isSelecting: Bool
    /// How many items Delete in the menu removes.
    let deleteCount: Int
    let onClick: () -> Void
    let onSelect: () -> Void
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onCopyImage: () -> Void
    let onCopyPath: () -> Void
    let onReveal: () -> Void
    let onDelete: () -> Void
    @ViewState private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onClick) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black.opacity(0.86))
                    if let thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Image(systemName: item.kind.symbol)
                            .font(.system(size: 26, weight: .medium))
                            .foregroundStyle(.white.opacity(0.42))
                    }
                    if item.isRecording {
                        Circle()
                            .fill(Color.black.opacity(0.55))
                            .frame(width: 38, height: 38)
                            .overlay(
                                Image(systemName: "play.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.white)
                                    .offset(x: 1.5)
                            )
                    }
                }
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(GoatTheme.hairline, lineWidth: 1)
                )
                .overlay(alignment: .topLeading) {
                    kindBadge
                        .padding(9)
                }
                .overlay(alignment: .bottomTrailing) {
                    if let duration = item.duration, item.isRecording {
                        Text(DurationFormat.clock(duration))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.62), in: Capsule())
                            .padding(9)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.name)
            .overlay(alignment: .topTrailing) {
                if isHovered || isSelecting { SelectionMark(name: item.name, isSelected: isSelected, action: onSelect) }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(metadataLine)
                    .font(.system(size: 11))
                    .foregroundStyle(GoatTheme.mutedText)
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                if item.isRecording {
                    Button("Open", action: onOpen)
                        .buttonStyle(SecondaryButtonStyle())
                } else {
                    Button("Copy", action: onCopyImage)
                        .buttonStyle(SecondaryButtonStyle())
                    Button("Edit", action: onEdit)
                        .buttonStyle(PrimaryButtonStyle())
                }
                Spacer(minLength: 0)
                iconButton("trash", help: "Delete", action: onDelete)
                    .accessibilityLabel("Delete \(item.name)")
                iconButton("folder", help: "Reveal in Finder", action: onReveal)
                    .accessibilityLabel("Reveal \(item.name) in Finder")
            }
            // These act on one item, which is not what a selection asks for.
            .disabled(isSelecting)
            .opacity(isSelecting ? 0 : 1)
            .accessibilityHidden(isSelecting)
        }
        .padding(11)
        .background(GoatTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isSelected ? GoatTheme.ink : GoatTheme.hairline, lineWidth: isSelected ? 2 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        // While selecting, the whole card is the target.
        .onTapGesture { if isSelecting { onClick() } }
        .onHover { isHovered = $0 }
        .contextMenu {
            if deleteCount > 1 {
                Button("Delete \(deleteCount) Items", action: onDelete)
            } else {
                Button(item.isRecording ? "Open" : "Edit", action: onOpen)
                if !item.isRecording {
                    Button("Copy Image", action: onCopyImage)
                }
                Button("Copy File Path", action: onCopyPath)
                Button("Reveal in Finder", action: onReveal)
                Divider()
                Button("Delete", action: onDelete)
            }
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                // Symbols differ in size; the buttons must not.
                .frame(width: 16, height: 16)
        }
        .buttonStyle(SecondaryButtonStyle())
        // Hidden while selecting, so there is nothing to explain.
        .hoverTip(isSelecting ? nil : help, scrollsUnderHeader: true)
    }

    private var kindBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: item.isRecording ? "film" : "photo")
                .font(.system(size: 9, weight: .bold))
            Text(item.isRecording ? "Recording" : "Screenshot")
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            Color.black.opacity(0.62),
            in: Capsule()
        )
    }

    private var metadataLine: String {
        var parts: [String] = [item.byteSizeText]
        if let size = item.pixelSize {
            parts.append("\(Int(size.width))×\(Int(size.height))")
        }
        parts.append(item.modified.formatted(.relative(presentation: .named)))
        return parts.joined(separator: " · ")
    }
}
