import PCBCore
import PCBLibrary
import SwiftUI

/// Browse and search parts, then drag them onto the board (or double-click to
/// drop one in the middle).
struct LibrarySidebar: View {
    let editor: EditorModel

    @State private var query = ""
    @State private var category: PartCategory?
    /// Up to one more than shown, searched off the main thread: the library
    /// holds tens of thousands of parts.
    @State private var results: [LibraryPart]

    /// Every category with parts, the full library's included.
    @State private var categories: [PartCategory] = []
    /// How many parts each category holds in the full library.
    @State private var categoryCounts: [PartCategory: Int] = [:]
    /// Which ends of the category row have more pills scrolled out of view.
    @State private var hiddenCategories = HiddenEnds()

    /// More than this many matches is a list nobody scrolls; type more instead.
    private static let shownLimit = 300
    /// Parts shown per category while browsing everything.
    private static let browsePreview = 6

    init(editor: EditorModel) {
        self.editor = editor
        _results = State(initialValue: editor.library.parts)
    }

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, Theme.Spacing.regular)
                .padding(.top, Theme.Spacing.regular)
            categoryPicker
            // A plain stack rather than a sidebar List, which paints its own
            // background over the card's glass.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if editor.library.parts.isEmpty {
                        ContentUnavailableView("No Parts", systemImage: "shippingbox", description: Text("The parts library couldn't be loaded."))
                            .padding(.top, 40)
                    } else if results.isEmpty {
                        ContentUnavailableView {
                            Label(query.isEmpty ? "No Parts" : "No Results for “\(query)”", systemImage: "magnifyingglass")
                        } description: {
                            Text("Try a part number, or a word like “regulator”.")
                        }
                        .padding(.top, 24)
                        let searched = query.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !searched.isEmpty {
                            SuggestPartCard(searched: searched)
                                .id(searched)
                                .padding(.horizontal, Theme.Spacing.small)
                        }
                    } else if query.isEmpty && category == nil {
                        // The hand-picked parts, a few from each category;
                        // a category's pill shows all of it.
                        ForEach(categories, id: \.self) { category in
                            let parts = results.filter { $0.category == category }
                            if !parts.isEmpty {
                                sectionHeader(category.title)
                                ForEach(parts.prefix(Self.browsePreview)) { part in
                                    row(part)
                                }
                                let total = categoryCounts[category, default: parts.count]
                                if total > min(parts.count, Self.browsePreview) {
                                    Button("Show all \(total.formatted())") { self.category = category }
                                        .linkButtonStyle()
                                        .font(.callout)
                                        .padding(.horizontal, Theme.Spacing.small)
                                        .padding(.vertical, Theme.Spacing.tight)
                                }
                            }
                        }
                    } else {
                        ForEach(results.prefix(Self.shownLimit)) { part in
                            row(part)
                        }
                        if results.count > Self.shownLimit {
                            Text("Showing the first \(Self.shownLimit). Type more to narrow it down.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(Theme.Spacing.regular)
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.small)
                .padding(.bottom, Theme.Spacing.small)
            }
        }
        .task {
            let counts = Dictionary(editor.library.allParts.map { ($0.category, 1) }, uniquingKeysWith: +)
            categoryCounts = counts
            categories = PartCategory.allCases.filter { counts[$0] != nil }
        }
        .task(id: SearchRequest(query: query, category: category)) {
            // The last results stay up while the next search runs.
            let (library, query, category) = (editor.library, query, category)
            // Browsing everything shows every hand-picked part, a few per
            // category; anything else is capped at one more than shown.
            let limit = query.allSatisfy(\.isWhitespace) && category == nil ? nil : Self.shownLimit + 1
            let found = await Task.detached(priority: .userInitiated) {
                library.search(query, category: category, limit: limit)
            }.value
            if !Task.isCancelled { results = found }
        }
    }

    private var searchField: some View {
        HStack(spacing: Theme.Spacing.small) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search parts", text: $query)
                .textFieldStyle(.plain)
            if !query.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: .capsule)
    }

    private var categoryPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.tight) {
                chip("All", selected: category == nil) { category = nil }
                ForEach(categories, id: \.self) { item in
                    chip(item.title, selected: category == item) { category = item }
                }
            }
            .padding(.horizontal, Theme.Spacing.regular)
            .padding(.vertical, Theme.Spacing.tight)
        }
        .onScrollGeometryChange(for: HiddenEnds.self) { geometry in
            HiddenEnds(
                leading: geometry.contentOffset.x > 1,
                trailing: geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 1
            )
        } action: { _, ends in
            withAnimation(.easeOut(duration: 0.15)) { hiddenCategories = ends }
        }
        // Pills fade out where the row goes on, so it reads as scrollable.
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: hiddenCategories.leading ? Self.fadeWidth : 0)
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: hiddenCategories.trailing ? Self.fadeWidth : 0)
            }
        }
    }

    private static let fadeWidth: CGFloat = 36

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.accentColor : Color.primary.opacity(0.07), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func row(_ part: LibraryPart) -> some View {
        PartRow(part: part, editor: editor)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, Theme.Spacing.small)
            .padding(.top, Theme.Spacing.regular)
            .padding(.bottom, Theme.Spacing.tight)
    }
}

/// Under a search that found nothing: ask for the part to be added, with
/// what was searched for filled in. The request opens as a new issue on
/// GitHub, as Help › Suggest a Part… does.
private struct SuggestPartCard: View {
    @State private var part: String
    @State private var purpose = ""
    @State private var sent = false

    init(searched: String) {
        _part = State(initialValue: searched)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            if sent {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Thanks! Submit the issue on GitHub to finish.")
                            .font(.callout.weight(.semibold))
                        Text("We add the most-asked parts first.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Button("Open It Again") { send() }
                    .linkButtonStyle()
                    .font(.caption)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Can’t find it? Ask us to add it.")
                        .font(.callout.weight(.semibold))
                    Text("We read every request and add the most-asked parts first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TextField("Part", text: $part, prompt: Text("Name, part number or a link"))
                    .textFieldStyle(.roundedBorder)
                TextField("What for", text: $purpose, prompt: Text("What for (optional)"), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
                Button(action: send) {
                    Label("Ask for This Part…", systemImage: "arrow.up.forward.app")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Opens a new issue on GitHub, ready to submit")
            }
        }
        .padding(Theme.Spacing.regular)
        .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: Theme.Radius.panel))
        .animation(.default, value: sent)
    }

    private func send() {
        Feedback.suggestPart(named: part, purpose: purpose)
        sent = true
    }
}

/// One library part. Resting the pointer on it shows the part in 3D.
private struct PartRow: View {
    let part: LibraryPart
    let editor: EditorModel

    @State private var isHovered = false
    @State private var hover: Task<Void, Never>?
    /// Where the row is in the window, for putting the bubble beside it.
    @State private var frame = CGRect.zero

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            PartThumbnail(part: part, library: editor.library)
            VStack(alignment: .leading, spacing: 1) {
                Text(part.name)
                    .lineLimit(1)
                Text(DisplayText.summary(part.summary))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, Theme.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHovered ? Color.primary.opacity(0.06) : .clear, in: .rect(cornerRadius: Theme.Radius.control))
        .contentShape(.rect)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .onHover { inside in
            isHovered = inside
            #if os(macOS)
            hover?.cancel()
            if inside {
                // A short rest first, so sweeping down the list doesn't flash bubbles.
                hover = Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
                    PartPreviewPanel.shared.show(part, library: editor.library, beside: frame, in: window)
                }
            } else {
                PartPreviewPanel.shared.hideSoon()
            }
            #endif
        }
        .onDisappear {
            hover?.cancel()
        }
        .draggable(BoardCanvasView.libraryDragPrefix + part.id) {
            HStack {
                PartThumbnail(part: part, library: editor.library, size: 44)
                Text(part.name)
            }
            .padding(6)
        }
        #if os(macOS)
        .onTapGesture(count: 2) {
            PartPreviewPanel.shared.close()
            editor.place(part)
        }
        #else
        // A tap places it; there's no hover or drag on a phone.
        .onTapGesture { editor.place(part) }
        #endif
        .contextMenu {
            Button("Place on Board") { editor.place(part) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Place on Board") { editor.place(part) }
    }
}

/// The part in 3D, with its name, what it is and its size.
struct PartPreviewBubble: View {
    let part: LibraryPart
    let library: PartLibrary
    /// Told when the pointer comes onto the bubble or leaves it.
    var onHover: (Bool) -> Void = { _ in }

    @State private var image: CGImage?
    @State private var failed = false
    /// Where the user has turned the part to, and where the drag started.
    @State private var angle = (azimuth: PartPreviewRenderer.azimuth, elevation: PartPreviewRenderer.elevation)
    @State private var dragStart: (azimuth: Float, elevation: Float)?
    /// A render in flight, and the angle to render next once it's done, so
    /// turning keeps up without queueing frames.
    @State private var isRendering = false
    @State private var pendingAngle: (azimuth: Float, elevation: Float)?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            ZStack {
                if let image {
                    Image(decorative: image, scale: 2)
                        .transition(.opacity)
                } else if failed {
                    FootprintThumbnail(footprint: part.footprint, size: 120)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: PartPreviewRenderer.size.width / 2, height: PartPreviewRenderer.size.height / 2)
            .animation(.easeOut(duration: 0.15), value: image != nil)
            .contentShape(.rect)
            .gesture(turn)
            .help("Drag to turn the part")

            VStack(alignment: .leading, spacing: 2) {
                Text(part.name).font(.headline)
                Text(DisplayText.summary(part.summary))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
        }
        .padding(Theme.Spacing.regular)
        .frame(width: PartPreviewRenderer.size.width / 2 + 2 * Theme.Spacing.regular)
        .onHover(perform: onHover)
        .task {
            image = await PartPreviewRenderer.shared.image(for: part, library: library)
            failed = image == nil
        }
    }

    /// Dragging across turns the part around; up and down tips it, from
    /// just above the board to straight down on it.
    private var turn: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { drag in
                let start = dragStart ?? angle
                dragStart = start
                angle = (
                    start.azimuth - Float(drag.translation.width) * 0.012,
                    min(max(start.elevation + Float(drag.translation.height) * 0.012, 0.08), 1.5)
                )
                render(angle)
            }
            .onEnded { _ in dragStart = nil }
    }

    private func render(_ next: (azimuth: Float, elevation: Float)) {
        guard !isRendering else {
            pendingAngle = next
            return
        }
        isRendering = true
        Task {
            if let turned = await PartPreviewRenderer.shared.image(for: part, library: library, azimuth: next.azimuth, elevation: next.elevation) {
                image = turned
            }
            isRendering = false
            if let pending = pendingAngle {
                pendingAngle = nil
                render(pending)
            }
        }
    }

    private var details: String {
        let size = part.footprint.outline.bounds
        let pads = part.footprint.pads.filter { !$0.number.isEmpty }.count
        let dimensions = "\(size.width.millimeters.formatted(.number.precision(.fractionLength(0...1)))) × \(size.height.millimeters.formatted(.number.precision(.fractionLength(0...1)))) mm"
        return pads > 0 ? "\(dimensions) · \(pads) pad\(pads == 1 ? "" : "s")" : dimensions
    }
}

private struct SearchRequest: Equatable {
    var query: String
    var category: PartCategory?
}

private struct HiddenEnds: Equatable {
    var leading = false
    var trailing = false
}
